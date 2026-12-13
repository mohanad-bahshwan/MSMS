"""HMMS helper: reports and controls the models of the Mac's mlx_lm.server for the HMMS widgets.

GET  /status                     live state of every installed model
POST /action/load?model=<id>     load a model (switches: the server holds one at a time)
POST /action/offload             offload the loaded model (fast restart that comes back empty)
POST /action/restart             restart the MLX server (comes back on its default model)
POST /action/stop                stop the MLX server (nothing loaded)
POST /action/start               start it again
POST requests must carry the header X-ModelState: 1 (blocks drive-by browser posts).
Models too big for this Mac's memory are refused instead of crashing the server.

Settings (environment, set by the launchd agent server/install.sh creates):
  HMMS_HOST          address to listen on (the same one mlx_lm.server uses)   default 127.0.0.1
  HMMS_PORT          port for this helper                                       default 8090
  HMMS_MLX_URL       the mlx_lm.server address                                  default http://<HMMS_HOST>:8080
  HMMS_MLX_LABEL     launchd label of the MLX server agent                      default io.hmms.mlxserver
  HMMS_MEM_FRACTION  largest model allowed, as a share of this Mac's memory     default 0.70
"""
import json, os, re, subprocess, threading, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
HOST = os.environ.get("HMMS_HOST", "127.0.0.1")
PORT = int(os.environ.get("HMMS_PORT", "8090"))
MLX = os.environ.get("HMMS_MLX_URL", f"http://{HOST}:8080").rstrip("/")
STATE = os.path.join(HERE, "state.json")
DESIRED = os.path.join(HERE, "desired.json")
ACTIVITY = os.path.join(HERE, "activity.json")   # [ACTIVITY]
HF_HUB = os.path.expanduser("~/.cache/huggingface/hub")
LABEL = os.environ.get("HMMS_MLX_LABEL", "io.hmms.mlxserver")
PLIST = os.path.expanduser(f"~/Library/LaunchAgents/{LABEL}.plist")
DOMAIN = f"gui/{os.getuid()}"
MEM = int(subprocess.check_output(["sysctl", "-n", "hw.memsize"]).strip())
# Apple Silicon lets the GPU use roughly 70-75% of memory; weights also need room for the KV cache.
LIMIT = MEM * float(os.environ.get("HMMS_MEM_FRACTION", "0.70"))
GB = 1024 ** 3

# ---------- inspection ----------

def get(path, timeout=2):
    try:
        with urllib.request.urlopen(MLX + path, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, None
    except Exception:
        return None, None

def snapshot_dir(model_id):
    snaps = os.path.join(HF_HUB, "models--" + model_id.replace("/", "--"), "snapshots")
    if os.path.isdir(snaps):
        for s in os.listdir(snaps):
            p = os.path.join(snaps, s)
            if os.path.isfile(os.path.join(p, "config.json")):
                return p
    if os.path.isdir(model_id):
        return model_id
    return None

_sizes = {}
def model_size(model_id):
    if model_id not in _sizes:
        p, total = snapshot_dir(model_id), 0
        if p:
            for f in os.listdir(p):
                if f.endswith(".safetensors"):
                    try:
                        total += os.path.getsize(os.path.join(p, f))
                    except OSError:
                        pass
        _sizes[model_id] = total
    return _sizes[model_id]

def cached_models():
    out = []
    try:
        for d in sorted(os.listdir(HF_HUB)):
            if d.startswith("models--"):
                mid = d[len("models--"):].replace("--", "/")
                p = snapshot_dir(mid)
                if p and any(f.endswith(".safetensors") for f in os.listdir(p)):
                    out.append(mid)
    except Exception:
        pass
    return out

def alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except Exception:
        return False

def service_loaded():
    return subprocess.run(["launchctl", "print", f"{DOMAIN}/{LABEL}"],
                          capture_output=True).returncode == 0

def short(model_id):
    return (model_id or "").split("/")[-1]

# ---------- short display names: "Qwen2.5-7B-Instruct-4bit" -> "Qwen2.5" ----------
_SIZE = re.compile(r"^(\d+(\.\d+)?[bmk]|a\d+(\.\d+)?b|\d+x\d+b|e\d+b)$", re.I)
_VERSION = re.compile(r"^(v?\d+(\.\d+)*[a-z]?|r\d+)$", re.I)
_VENDORS = {"meta", "mlx", "community", "hf"}

def _base_tokens(model_id):
    toks = [t for t in re.split(r"[-_]", short(model_id)) if t]
    if len(toks) > 1 and toks[0].lower() in _VENDORS:
        toks = toks[1:]
    return toks

def base_name(model_id):
    toks = _base_tokens(model_id)
    if not toks:
        return short(model_id)
    out = [toks[0]]
    if len(toks) > 1 and _VERSION.match(toks[1]) and not _SIZE.match(toks[1]):
        out.append(toks[1])
    return "-".join(out)

def short_names(ids):
    """Base names, made unique: when two models share one, add the first word that tells them apart."""
    names = {i: base_name(i) for i in ids}
    groups = {}
    for i, n in names.items():
        groups.setdefault(n, []).append(i)
    for n, members in groups.items():
        if len(members) < 2:
            continue
        rest = {i: _base_tokens(i)[len(n.split("-")):] for i in members}
        for i in members:
            others = [rest[j] for j in members if j != i]
            pick = next((t for k, t in enumerate(rest[i])
                         if all(k >= len(o) or o[k].lower() != t.lower() for o in others)), None)
            if pick:
                names[i] = f"{n} {pick}"
    return names

# ---------- actions (one at a time) ----------

_lock = threading.Lock()
ACTION = {"type": None, "model": None, "busy": False, "ok": None, "message": None, "ts": 0}

def set_action(**kw):
    ACTION.update(kw, ts=time.time())

def _run_load(model_id):
    try:
        body = json.dumps({"model": model_id, "max_tokens": 1,
                           "messages": [{"role": "user", "content": "hi"}]}).encode()
        req = urllib.request.Request(MLX + "/v1/chat/completions", data=body,
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=900) as r:
            r.read()
        set_action(busy=False, ok=True, message=f"{short(model_id)} is live")
    except Exception as e:
        set_action(busy=False, ok=False, message=f"Load failed: {short(model_id)} ({e})")

def _run_cmd(kind, cmds, done_msg):
    try:
        for c in cmds:
            subprocess.run(c, capture_output=True, timeout=60)
        set_action(busy=False, ok=True, message=done_msg)
    except Exception as e:
        set_action(busy=False, ok=False, message=f"{kind} failed: {e}")

def start_action(kind, model_id=None):
    """Returns (http_code, ok, message)."""
    with _lock:
        if ACTION["busy"] and time.time() - ACTION["ts"] < 900:
            return 409, False, f"Busy: {ACTION['message']}"
        loaded = service_loaded()
        if kind == "load":
            if not model_id:
                return 400, False, "No model given"
            if model_id not in cached_models() and not snapshot_dir(model_id):
                return 404, False, f"{short(model_id)} isn't installed on the Mac"
            size = model_size(model_id)
            if size > LIMIT:
                return 409, False, (f"Blocked: {short(model_id)} needs {size / GB:.1f} GB, "
                                    f"the Mac has {MEM / GB:.0f} GB (limit {LIMIT / GB:.1f} GB)")
            if not loaded:
                return 409, False, "MLX is stopped. Start it first"
            if get("/health")[0] != 200:
                return 409, False, "MLX isn't healthy. Restart it first"
            set_action(type="load", model=model_id, busy=True, ok=None, message=f"Loading {short(model_id)}")
            threading.Thread(target=_run_load, args=(model_id,), daemon=True).start()
            return 202, True, f"Loading {short(model_id)}"
        if kind == "offload":
            if not loaded:
                return 409, False, "MLX is stopped. Nothing is loaded"
            try:
                cur = json.load(open(STATE)).get("model")
            except Exception:
                cur = None
            tmp = DESIRED + ".tmp"
            with open(tmp, "w") as f:
                json.dump({"model": None}, f)
            os.replace(tmp, DESIRED)
            name = short(model_id or cur) or "model"
            set_action(type="offload", model=model_id or cur, busy=True, ok=None, message=f"Offloading {name}")
            threading.Thread(target=_run_cmd, args=("Offload", [["launchctl", "kickstart", "-k", f"{DOMAIN}/{LABEL}"]],
                                                    f"{name} offloaded"), daemon=True).start()
            return 202, True, f"Offloading {name}"
        if kind == "restart":
            cmds = ([["launchctl", "kickstart", "-k", f"{DOMAIN}/{LABEL}"]] if loaded
                    else [["launchctl", "bootstrap", DOMAIN, PLIST]])
            msg = "Restarting MLX"
        elif kind == "stop":
            if not loaded:
                return 409, False, "MLX is already stopped"
            cmds, msg = [["launchctl", "bootout", f"{DOMAIN}/{LABEL}"]], "Stopping MLX"
        elif kind == "start":
            if loaded:
                return 409, False, "MLX is already running"
            cmds, msg = [["launchctl", "bootstrap", DOMAIN, PLIST]], "Starting MLX"
        else:
            return 404, False, "Unknown action"
        set_action(type=kind, model=None, busy=True, ok=None, message=msg)
        done = {"restart": "MLX restarted", "stop": "MLX stopped", "start": "MLX started"}[kind]
        threading.Thread(target=_run_cmd, args=(kind, cmds, done), daemon=True).start()
        return 202, True, msg

# ---------- status ----------

def status():
    loaded = service_loaded()
    health, _ = get("/health")
    code, listing = get("/v1/models")
    ids = [m["id"] for m in (listing or {}).get("data", [])] if code == 200 else cached_models()
    try:
        st = json.load(open(STATE))
    except Exception:
        st = {}
    running = loaded and bool(st.get("pid")) and alive(st["pid"]) and code is not None
    if not loaded:
        server = "stopped"
    elif running:
        server = "up" if health == 200 else "unhealthy"
    else:
        server = "starting" if st.get("pid") and alive(st["pid"]) else "down"
    model, phase = st.get("model"), st.get("state")
    if model and model not in ids:
        ids.append(model)
    models = []
    shorts = short_names(ids)
    for i in ids:
        s = "dead"
        if i == model and st.get("pid") and alive(st["pid"]) and loaded:
            if phase == "loaded" and health == 200:
                s = "live"
            elif phase in ("loading", "starting"):
                s = "loading"
        if ACTION["busy"] and ACTION["type"] == "load" and ACTION["model"] == i and s == "dead":
            s = "loading"
        size = model_size(i)
        progress = None
        if s == "loading":
            progress = 0.0
            if i == model and st.get("total"):
                progress = round(min(0.99, st.get("bytes", 0) / st["total"]), 3)
        elif s == "live":
            progress = 1.0
        models.append({"id": i, "name": short(i), "short": shorts.get(i, short(i)), "state": s, "progress": progress,
                       "size_gb": round(size / GB, 1), "fits": size <= LIMIT})
    # [ACTIVITY] what the live model is doing: idle / reading the prompt / writing the reply
    activity = {"phase": "idle"}
    try:
        a = json.load(open(ACTIVITY))
        if a.get("pid") == st.get("pid") and alive(a.get("pid", 0)) and a.get("phase") in ("reading", "writing") \
                and time.time() - a.get("ts", 0) < 600:
            activity = {"phase": a["phase"], "tokens": a.get("tokens", 0), "tps": a.get("tps", 0),
                        "progress": round(a["done"] / a["total"], 3) if a.get("total") else None}
    except Exception:
        pass
    return {"server": server, "models": models, "activity": activity, "phase": phase, "current": model,
            "error": st.get("error") if server == "unhealthy" or phase in ("failed", "crashed") else None,
            "mem_gb": round(MEM / GB), "limit_gb": round(LIMIT / GB, 1),
            "action": ACTION, "since": st.get("ts"), "time": time.time()}

# ---------- http ----------

class H(BaseHTTPRequestHandler):
    def send_json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        name = self.path.split("?")[0].lstrip("/")
        if name in ("status", ""):
            self.send_json(200, status())
        else:
            self.send_json(404, {"ok": False, "message": "Not found"})

    def do_POST(self):
        if self.headers.get("X-ModelState") != "1":
            return self.send_json(403, {"ok": False, "message": "Missing X-ModelState header"})
        url = urllib.parse.urlparse(self.path)
        if not url.path.startswith("/action/"):
            return self.send_json(404, {"ok": False, "message": "Not found"})
        kind = url.path[len("/action/"):]
        model = urllib.parse.parse_qs(url.query).get("model", [None])[0]
        code, ok, msg = start_action(kind, model)
        self.send_json(code, {"ok": ok, "message": msg})

    def log_message(self, *a):
        pass

if __name__ == "__main__":
    ThreadingHTTPServer((HOST, PORT), H).serve_forever()
