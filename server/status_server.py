"""MSMS helper: reports and controls the models of a local model server for the MSMS widgets.
Backends: MLX (mlx_lm.server, through the MSMS wrapper) and llama.cpp (llama-server, router or single-model mode).
Runs on macOS, Linux and Windows (Python 3.8+, standard library only).

GET  /status                     live state of every installed model
POST /action/load?model=<id>     load a model (switches: the server holds one at a time)
POST /action/offload             offload the loaded model (fast restart that comes back empty)
POST /action/restart             restart the MLX server (comes back on its default model)
POST /action/stop                stop the MLX server (nothing loaded)
POST /action/start               start it again
POST /action/svc?i=<n>&op=load&model=<id>   extra services (A1111 / ComfyUI / SillyTavern): load a model
POST /action/svc?i=<n>&op=unload            ... unload (A1111) or free VRAM (ComfyUI)
POST requests must carry the header X-ModelState: 1 (blocks drive-by browser posts).
Models too big for this machine's model memory are refused instead of crashing the server.

Settings (environment, set by the services server/install.sh creates):
  HMMS_HOST          address to listen on (the same one mlx_lm.server uses)   default 127.0.0.1
  HMMS_PORT          port for this helper                                       default 8090
  HMMS_BACKEND       mlx | llamacpp                                             default mlx
  HMMS_SERVER_URL    the model server address (HMMS_MLX_URL also works)        default http://<HMMS_HOST>:8080
  HMMS_MODELS_DIR    llama.cpp: folder of .gguf files (for model sizes)
  HMMS_MANAGER       what runs the model server: launchd | systemd | supervisor | none
                     (none: you run it yourself; MSMS only watches)          default launchd on macOS, systemd on Linux,
                                                                               supervisor on Windows
  HMMS_MLX_LABEL     launchd label of the MLX server agent                      default io.hmms.mlxserver
  HMMS_MLX_UNIT      systemd user unit of the MLX server                        default hmms-mlx.service
  HMMS_SERVER_CMD_FILE  supervisor mode: JSON list with the server command (HMMS_MLX_CMD_FILE also works)
  HMMS_MEM_FRACTION  largest model allowed, as a share of the model memory      default 0.70
  HMMS_MEMORY_GB     override the model memory (GB) if detection is wrong
  HMMS_SERVICES_FILE extra services to show (A1111 / Forge, ComfyUI, SillyTavern)   default services.json here:
                     [{"kind": "a1111" | "comfyui" | "sillytavern", "name": ..., "url": ..., "models_dir": ...}]
"""
import json, os, re, signal, subprocess, sys, threading, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER_VERSION = "1.11.12"   # the widget's "Update available" also updates the helper when GitHub has a newer VERSION
REPO_RAW = os.environ.get("HMMS_REPO_RAW", "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main")
HOST = os.environ.get("HMMS_HOST", "127.0.0.1")
PORT = int(os.environ.get("HMMS_PORT", "8090"))
MLX = (os.environ.get("HMMS_SERVER_URL") or os.environ.get("HMMS_MLX_URL") or f"http://{HOST}:8080").rstrip("/")
BACKEND = os.environ.get("HMMS_BACKEND", "mlx").lower().replace(".", "").replace("_", "").replace("-", "")
LLAMA = BACKEND in ("llamacpp", "llama")
ENGINE = "llama.cpp" if LLAMA else "MLX"
MODELS_DIR = os.environ.get("HMMS_MODELS_DIR", "")
MODELS_MAX = int(os.environ.get("HMMS_MODELS_MAX", "0") or 0)   # llama.cpp router --models-max, if known
WINDOWS = os.name == "nt"
NOWINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
STATE = os.path.join(HERE, "state.json")
DESIRED = os.path.join(HERE, "desired.json")
ACTIVITY = os.path.join(HERE, "activity.json")   # [ACTIVITY]
HF_HUB = os.path.expanduser("~/.cache/huggingface/hub")
MACHINE = os.path.join(HERE, "machine.json")
GB = 1024 ** 3
FRACTION = float(os.environ.get("HMMS_MEM_FRACTION", "0.70"))

def os_memory():
    try:
        if sys.platform == "darwin":
            return int(subprocess.check_output(["sysctl", "-n", "hw.memsize"]).strip())
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    return int(line.split()[1]) * 1024
    except Exception:
        pass
    return 0

def mem_info():
    """(model memory, limit). The wrapper writes the real figure (unified / GPU / RAM) to machine.json;
    until it has, fall back to RAM. Weights also need room for the KV cache, hence the fraction."""
    if os.environ.get("HMMS_MEMORY_GB"):
        mem = int(float(os.environ["HMMS_MEMORY_GB"]) * GB)
        return mem, mem * FRACTION
    try:
        m = json.load(open(MACHINE))
        if m.get("mem"):
            return int(m["mem"]), float(m.get("limit") or m["mem"] * FRACTION)
    except Exception:
        pass
    mem = os_memory()
    return mem, mem * FRACTION

# ---------- what runs the MLX server ----------

class Launchd:
    """macOS launch agent."""
    def __init__(self):
        self.label = os.environ.get("HMMS_MLX_LABEL", "io.hmms.mlxserver")
        self.plist = os.path.expanduser(f"~/Library/LaunchAgents/{self.label}.plist")
        self.domain = f"gui/{os.getuid()}"
    def _run(self, *cmd):
        return subprocess.run(list(cmd), capture_output=True, timeout=60).returncode
    def running(self):
        return self._run("launchctl", "print", f"{self.domain}/{self.label}") == 0
    def start(self):
        self._run("launchctl", "bootstrap", self.domain, self.plist)
    def stop(self):
        self._run("launchctl", "bootout", f"{self.domain}/{self.label}")
    def restart(self):
        if self.running():
            self._run("launchctl", "kickstart", "-k", f"{self.domain}/{self.label}")
        else:
            self.start()

class Systemd:
    """Linux systemd user service."""
    def __init__(self):
        self.unit = os.environ.get("HMMS_MLX_UNIT", "hmms-mlx.service")
    def _run(self, *args):
        return subprocess.run(["systemctl", "--user", *args], capture_output=True, text=True, timeout=60)
    def running(self):
        st = self._run("show", "-p", "ActiveState", "--value", self.unit).stdout.strip()
        return st in ("active", "activating", "reloading")
    def start(self):
        self._run("start", self.unit)
    def stop(self):
        self._run("stop", self.unit)
    def restart(self):
        self._run("restart", self.unit)

def _proc_text(pid):
    """Command line (or image name on Windows) of a running process, '' if it's gone."""
    try:
        if WINDOWS:
            out = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"], capture_output=True,
                                 text=True, timeout=10, creationflags=NOWINDOW).stdout
            return out if f'"{pid}"' in out else ""
        if os.path.exists(f"/proc/{pid}/cmdline"):
            return open(f"/proc/{pid}/cmdline", "rb").read().replace(b"\0", b" ").decode(errors="replace")
        return subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True).stdout
    except Exception:
        return ""

def _kill_tree(pid, force=False):
    try:
        if WINDOWS:
            subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True, timeout=30,
                           creationflags=NOWINDOW)
        else:
            os.killpg(pid, signal.SIGKILL if force else signal.SIGTERM)
    except Exception:
        pass

class Supervisor:
    """No service manager (Windows, WSL without systemd, containers): the helper runs the model server
    itself and restarts it if it dies, like launchd's KeepAlive / systemd's Restart=always."""
    def __init__(self):
        path = (os.environ.get("HMMS_SERVER_CMD_FILE") or os.environ.get("HMMS_MLX_CMD_FILE")
                or next((p for p in (os.path.join(HERE, "server-cmd.json"), os.path.join(HERE, "mlx-cmd.json"))
                         if os.path.exists(p)), os.path.join(HERE, "server-cmd.json")))
        with open(path, encoding="utf-8-sig") as f:
            self.cmd = json.load(f)
        self.log = os.path.join(HERE, ("llama" if LLAMA else "mlx") + "-server.log")
        self.pidfile = os.path.join(HERE, "server.pid")
        self.proc, self.want, self.lock = None, True, threading.Lock()
        self.started, self.fails, self.next_try = 0.0, 0, 0.0
        self._reap_stale()
        threading.Thread(target=self._watch, daemon=True).start()
    def _reap_stale(self):
        """A server left behind by an earlier helper (e.g. killed) would hold the port: stop it."""
        try:
            lines = open(self.pidfile).read().split("\n")
            pid, exe = int(lines[0]), (lines[1] if len(lines) > 1 else os.path.basename(self.cmd[0])).strip().lower()
        except Exception:
            return
        if pid != os.getpid() and exe and exe in _proc_text(pid).lower():
            _kill_tree(pid)
            time.sleep(1)
            _kill_tree(pid, force=True)
    def _spawn(self):
        out = open(self.log, "ab")
        kw = {"creationflags": NOWINDOW} if WINDOWS else {"start_new_session": True}
        self.proc = subprocess.Popen(self.cmd, stdout=out, stderr=out, stdin=subprocess.DEVNULL,
                                     cwd=HERE, **kw)
        self.started = time.time()
        try:
            open(self.pidfile, "w").write(f"{self.proc.pid}\n{os.path.basename(self.cmd[0])}")
        except Exception:
            pass
    def _kill(self):
        p, self.proc = self.proc, None
        if p and p.poll() is None:
            _kill_tree(p.pid)
            try:
                p.wait(15)
            except subprocess.TimeoutExpired:
                _kill_tree(p.pid, force=True)
                p.wait()
    def _watch(self):
        while True:
            with self.lock:
                if self.want and (self.proc is None or self.proc.poll() is not None) and time.time() >= self.next_try:
                    if self.proc is not None:       # it died: back off if it keeps dying right away
                        self.fails = self.fails + 1 if time.time() - self.started < 15 else 0
                        self.next_try = time.time() + min(60, 2 ** self.fails) if self.fails else 0
                        self.proc = None
                        if self.fails:
                            continue
                    self._spawn()
            time.sleep(2)
    def shutdown(self, *_):
        """The helper is stopping: take the server down with it."""
        self.want = False
        self._kill()
        os._exit(0)
    def running(self):
        return self.want
    def start(self):
        with self.lock:
            self.want, self.fails, self.next_try = True, 0, 0.0
            if self.proc is None or self.proc.poll() is not None:
                self._spawn()
    def stop(self):
        with self.lock:
            self.want = False
            self._kill()
    def restart(self):
        with self.lock:
            self._kill()
            self.want, self.fails, self.next_try = True, 0, 0.0
            self._spawn()

class NoManager:
    """You start the model server yourself; MSMS only watches it."""
    controls = False
    def running(self):
        return True
    def start(self):
        raise RuntimeError("MSMS doesn't control this server")
    stop = restart = start

def make_manager():
    kind = os.environ.get("HMMS_MANAGER") or ("launchd" if sys.platform == "darwin" else
                                              "supervisor" if WINDOWS else "systemd")
    return {"launchd": Launchd, "systemd": Systemd, "supervisor": Supervisor, "none": NoManager}[kind]()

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

def served_ids():
    """Model ids the server itself lists. Includes models served through a router or proxy in front of
    mlx_lm.server that aren't in the Hugging Face cache; those may be loaded too."""
    code, listing = get("/v1/models")
    return [m.get("id") for m in (listing or {}).get("data", [])] if code == 200 else []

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
    return MANAGER.running()

def short(model_id):
    name = re.split(r"[\\/]", model_id or "")[-1]
    return name[:-5] if name.lower().endswith(".gguf") else name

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

def _run_cmd(kind, fn, done_msg):
    try:
        fn()
        set_action(busy=False, ok=True, message=done_msg)
    except Exception as e:
        set_action(busy=False, ok=False, message=f"{kind} failed: {e}")

def start_action(kind, model_id=None):
    """Returns (http_code, ok, message)."""
    with _lock:
        if ACTION["busy"] and time.time() - ACTION["ts"] < 900:
            return 409, False, f"Busy: {ACTION['message']}"
        loaded = service_loaded()
        if LLAMA and kind in ("load", "offload"):
            return lc_action(kind, model_id)
        if kind == "load":
            if not model_id:
                return 400, False, "No model given"
            if model_id not in cached_models() and not snapshot_dir(model_id) and model_id not in served_ids():
                return 404, False, f"{short(model_id)} isn't installed on the MLX machine"
            size = model_size(model_id)
            mem, limit = mem_info()
            if mem and size > limit:
                return 409, False, (f"Blocked: {short(model_id)} needs {size / GB:.1f} GB, "
                                    f"the MLX machine has {mem / GB:.0f} GB (limit {limit / GB:.1f} GB)")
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
            threading.Thread(target=_run_cmd, args=("Offload", MANAGER.restart, f"{name} offloaded"), daemon=True).start()
            return 202, True, f"Offloading {name}"
        if kind in ("restart", "stop", "start") and not getattr(MANAGER, "controls", True):
            return 409, False, f"MSMS doesn't control this {ENGINE} server (you start it yourself)"
        if kind == "restart":
            fn, msg = MANAGER.restart, f"Restarting {ENGINE}"
        elif kind == "stop":
            if not loaded:
                return 409, False, f"{ENGINE} is already stopped"
            fn, msg = MANAGER.stop, f"Stopping {ENGINE}"
        elif kind == "start":
            if loaded:
                return 409, False, f"{ENGINE} is already running"
            fn, msg = MANAGER.start, f"Starting {ENGINE}"
        else:
            return 404, False, "Unknown action"
        set_action(type=kind, model=None, busy=True, ok=None, message=msg)
        done = {"restart": f"{ENGINE} restarted", "stop": f"{ENGINE} stopped", "start": f"{ENGINE} started"}[kind]
        threading.Thread(target=_run_cmd, args=(kind, fn, done), daemon=True).start()
        return 202, True, msg

# ---------- memory gauge ----------
# What the widget's memory bar shows: the host's real memory (RAM, or unified memory on Apple Silicon, plus
# NVIDIA GPU memory if there is a card), split into System (the OS, browser, everything not AI), each model's
# weights, its context (the KV cache: chats, thinking, documents), MLX's reusable cache, and A1111 / ComfyUI /
# SillyTavern. Refreshed in the background every couple of seconds.
MLXMEM = os.path.join(HERE, "mlxmem.json")
MEMSNAP = {"pools": [], "ts": 0}
MEM_HINT = {"ids": [], "sizes": {}}     # the engine's model ids and file sizes, from the last status()

def host_ram():
    """(total, used) bytes, counted like the OS's own monitor: cached files don't count as used."""
    try:
        if sys.platform == "darwin":
            total = int(subprocess.check_output(["sysctl", "-n", "hw.memsize"]).strip())
            out = subprocess.check_output(["vm_stat"], text=True)
            page = int(re.search(r"page size of (\d+)", out).group(1))
            v = {}
            for line in out.splitlines()[1:]:
                k, _, n = line.partition(":")
                n = n.strip().rstrip(".")
                if n.isdigit():
                    v[k.strip()] = int(n)
            if "Anonymous pages" in v:      # Activity Monitor's "Memory Used": app memory + wired + compressed
                used = v["Anonymous pages"] - v.get("Pages purgeable", 0)
            else:
                used = v.get("Pages active", 0)
            used += v.get("Pages wired down", 0) + v.get("Pages occupied by compressor", 0)
            global FILE_BACKED
            FILE_BACKED = v.get("File-backed pages", 0) * page
            return total, used * page
        if WINDOWS:
            import ctypes
            class MS(ctypes.Structure):
                _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong),
                            ("ullTotalPhys", ctypes.c_ulonglong), ("ullAvailPhys", ctypes.c_ulonglong),
                            ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong),
                            ("ullTotalVirtual", ctypes.c_ulonglong), ("ullAvailVirtual", ctypes.c_ulonglong),
                            ("ullAvailExtendedVirtual", ctypes.c_ulonglong)]
            m = MS(); m.dwLength = ctypes.sizeof(MS)
            ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(m))
            return m.ullTotalPhys, m.ullTotalPhys - m.ullAvailPhys
        v = {}
        with open("/proc/meminfo") as f:
            for line in f:
                k, _, n = line.partition(":")
                v[k] = int(n.split()[0]) * 1024
        return v["MemTotal"], v["MemTotal"] - v.get("MemAvailable", v.get("MemFree", 0))
    except Exception:
        return 0, 0

def mac_footprint(pid):
    """A process's real memory on macOS (what Activity Monitor shows). RSS misses GPU (Metal) memory,
    which is where MLX and llama.cpp keep the model."""
    try:
        out = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True, timeout=5).stdout
        m = re.search(r"phys_footprint:\s*([\d.]+)\s*([KMG]?B)", out)
        if m:
            return int(float(m.group(1)) * {"B": 1, "KB": 1024, "MB": 1024 ** 2, "GB": 1024 ** 3}[m.group(2)])
    except Exception:
        pass
    return 0

FILE_BACKED = 0   # macOS: bytes in file-backed pages (where an idle llama-server's mapped weights sit)
MAPPED = {}   # pid -> bytes of memory-mapped model file a llama-server holds in memory (macOS)

def mac_mapped_file(pid):
    """llama.cpp maps the .gguf file and pins it for the GPU (Metal). Those pages are real, wired memory,
    but phys_footprint leaves them out: without this, a llama.cpp model looks tiny and its weights
    land in "System & apps"."""
    try:
        out = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True, timeout=5).stdout
        m = re.search(r"^\s*([\d.]+)\s*([KMG]?B)\s+([\d.]+)\s*([KMG]?B)\s+[\d.]+\s*[KMG]?B\s+\d+\s+mapped file\s*$", out, re.M)
        if m:
            u = {"B": 1, "KB": 1024, "MB": 1024 ** 2, "GB": 1024 ** 3}
            return int(float(m.group(1)) * u[m.group(2)] + float(m.group(3)) * u[m.group(4)])
    except Exception:
        pass
    return 0

def ai_kind(cmd):
    c = cmd.lower().replace("\\", "/")
    if "status_server.py" in c or "hmms.py" in c or "hmms.ps1" in c:
        return None
    if "llama-server" in c:
        return "llama"
    if "mlx_server_wrapped" in c or "mlx_lm.server" in c or "mlx_lm/server" in c:
        return "mlx"
    if "comfyui" in c or ("comfy" in c and "main.py" in c):
        return "comfyui"
    if "stable-diffusion-webui" in c or "webui.py" in c or "launch.py" in c or "forge" in c or "webui-user" in c:
        return "a1111"
    if "sillytavern" in c or ("node" in c and "server.js" in c):
        return "sillytavern"
    return None

def scan_procs():
    """({pid: (ram_bytes, cmdline)} of AI processes, {pid: gpu_bytes} where the OS reports it)."""
    procs, gpu = {}, {}
    try:
        if WINDOWS:
            ps = ("$p = Get-CimInstance Win32_Process -Filter \"Name like 'llama%' or Name like 'python%' or Name like 'node%' or Name like 'mlx%'\" | "
                  "Select-Object ProcessId,WorkingSetSize,CommandLine; $g = @(); "
                  "try { $g = (Get-Counter '\\GPU Process Memory(*)\\Dedicated Usage' -ErrorAction Stop).CounterSamples | "
                  "Where-Object { $_.CookedValue -gt 0 } | ForEach-Object { @{ i = $_.InstanceName; v = [int64]$_.CookedValue } } } catch {}; "
                  "@{ p = @($p); g = @($g) } | ConvertTo-Json -Depth 3 -Compress")
            out = subprocess.run(["powershell", "-NoProfile", "-Command", ps], capture_output=True, text=True,
                                 timeout=20, creationflags=NOWINDOW).stdout
            j = json.loads(out or "{}")
            for e in j.get("p") or []:
                cmd = e.get("CommandLine") or ""
                if ai_kind(cmd):
                    procs[int(e["ProcessId"])] = (int(e.get("WorkingSetSize") or 0), cmd)
            for e in j.get("g") or []:
                m = re.search(r"pid_(\d+)_", e.get("i") or "")
                if m:
                    gpu[int(m.group(1))] = gpu.get(int(m.group(1)), 0) + int(e.get("v") or 0)
        elif sys.platform == "darwin":
            out = subprocess.check_output(["ps", "-axww", "-o", "pid=,rss=,command="], text=True)
            for line in out.splitlines():
                parts = line.split(None, 2)
                if len(parts) == 3 and ai_kind(parts[2]):
                    pid = int(parts[0])
                    fp = mac_footprint(pid) or int(parts[1]) * 1024
                    if ai_kind(parts[2]) == "llama":       # + the mapped model file (not in phys_footprint)
                        MAPPED[pid] = mac_mapped_file(pid)
                        fp += MAPPED[pid]
                    procs[pid] = (fp, parts[2])
        else:
            for d in os.listdir("/proc"):
                if not d.isdigit():
                    continue
                try:
                    with open(f"/proc/{d}/cmdline", "rb") as f:
                        cmd = f.read().replace(b"\0", b" ").decode(errors="replace").strip()
                    if not cmd or not ai_kind(cmd):
                        continue
                    rss = 0
                    with open(f"/proc/{d}/status") as f:
                        for line in f:
                            if line.startswith("VmRSS:"):
                                rss = int(line.split()[1]) * 1024
                    procs[int(d)] = (rss, cmd)
                except Exception:
                    pass
    except Exception:
        pass
    if not WINDOWS:     # NVIDIA reports memory per process on Linux (on Windows it says N/A: counters above)
        try:
            out = subprocess.run(["nvidia-smi", "--query-compute-apps=pid,used_memory", "--format=csv,noheader,nounits"],
                                 capture_output=True, text=True, timeout=5).stdout
            for line in out.splitlines():
                a = [x.strip() for x in line.split(",")]
                if len(a) == 2 and a[0].isdigit() and a[1].isdigit():
                    gpu[int(a[0])] = gpu.get(int(a[0]), 0) + int(a[1]) * 1024 ** 2
        except Exception:
            pass
    return procs, gpu

def gpu_totals():
    """(name, total, used) of the NVIDIA card(s), or None."""
    try:
        out = subprocess.run(["nvidia-smi", "--query-gpu=name,memory.total,memory.used", "--format=csv,noheader,nounits"],
                             capture_output=True, text=True, timeout=5, creationflags=NOWINDOW).stdout
        rows = [[x.strip() for x in line.split(",")] for line in out.splitlines() if line.count(",") == 2]
        rows = [r for r in rows if r[1].isdigit() and r[2].isdigit()]
        if not rows:
            return None
        name = rows[0][0].replace("NVIDIA ", "").replace("GeForce ", "")
        if len(rows) > 1:
            name = f"{len(rows)}× {name}" if len({r[0] for r in rows}) == 1 else f"{len(rows)} GPUs"
        return name, sum(int(r[1]) for r in rows) * 1024 ** 2, sum(int(r[2]) for r in rows) * 1024 ** 2
    except Exception:
        return None

def _arg(cmd, *names):
    toks = cmd.replace("=", " ").split()
    for i, t in enumerate(toks[:-1]):
        if t in names:
            return toks[i + 1].strip('"\'')
    return ""

def _llama_model(cmd):
    """Which model a llama-server process holds: (id, file size) or (None, 0) for the router itself."""
    alias = _arg(cmd, "-a", "--alias")
    if alias and alias in MEM_HINT["ids"]:          # started with --alias <model id>: that's its name
        return alias, MEM_HINT["sizes"].get(alias, 0)
    path = _arg(cmd, "-m", "--model")
    if not path:
        if not alias:
            return None, 0
        path = alias
    stem = os.path.splitext(os.path.basename(path.replace("\\", "/")))[0].lower()
    ids, sizes = MEM_HINT["ids"], MEM_HINT["sizes"]
    best = None
    for i in ids:
        il = i.lower()
        st = os.path.splitext(os.path.basename(il.replace("\\", "/")))[0]
        if il == path.lower() or st == stem or (st and st in stem) or (stem and stem in il):
            best = i
            break
    if best is None and len(ids) == 1 and not LC_ROUTER_HINT[0]:
        best = ids[0]
    size = sizes.get(best, 0) if best else 0
    if not size:
        try:
            size = os.path.getsize(path)
        except Exception:
            size = 0
    return best or os.path.basename(path), size

LC_ROUTER_HINT = [False]

def _svc_for(kind, cmd):
    """The services.json entry a process belongs to (several of a kind: matched by port)."""
    of = [(i, v) for i, v in enumerate(SERVICES) if v["kind"] == kind]
    if not of:
        return None, None
    if len(of) > 1:
        port = _arg(cmd, "--port", "--listen-port")
        for i, v in of:
            if port and v["url"].rstrip("/").endswith(":" + port):
                return i, v
        for i, v in of:      # no --port: the default one
            if v["url"].rstrip("/").endswith((":7860", ":8188", ":8000")):
                return i, v
    return of[0]

def memory_snapshot():
    total, used = host_ram()
    procs, gpu = scan_procs()
    if sys.platform == "darwin":
        # llama.cpp maps its weights from the .gguf file. While it generates, Metal wires them (already in `used`);
        # once idle they drop back to file-backed pages, which the OS's "Memory Used" leaves out. Add those back,
        # or the model is subtracted from a total that never held it and System & apps reads 0.
        mapped = sum(b for pid, b in MAPPED.items() if alive(pid))
        used += min(mapped, FILE_BACKED)
    g = gpu_totals()
    ram = {"id": "ram", "name": "Unified memory" if sys.platform == "darwin" else "RAM", "total": total, "buckets": []}
    vram = {"id": "gpu", "name": f"GPU · {g[0]}", "total": g[1], "buckets": []} if g else None
    def add(pool, key, kind, name, b, note):
        if pool is not None and b > 16 * 1024 ** 2:
            for x in pool["buckets"]:
                if x["key"] == key:
                    x["bytes"] += int(b)
                    return
            pool["buckets"].append({"key": key, "kind": kind, "name": name, "bytes": int(b), "note": note})
    names = short_names(MEM_HINT["ids"]) if MEM_HINT["ids"] else {}
    nm = lambda i: names.get(i) or short(i)
    ctx_note = "context (KV cache): chats, documents"
    # MLX: exact figures from the wrapper
    try:
        mm = json.load(open(MLXMEM))
        if time.time() - mm.get("ts", 0) < 10 and alive(mm.get("pid", 0)):
            pool = ram if sys.platform == "darwin" or vram is None else vram
            w, a, c = int(mm.get("weights") or 0), int(mm.get("active") or 0), int(mm.get("cache") or 0)
            model = mm.get("model")
            if model and w:
                add(pool, f"w:{model}", "weights", nm(model), w, "model weights")
            tok = mm.get("tokens") or 0
            add(pool, f"c:{model or 'mlx'}", "context", f"{nm(model)} context" if model else "Context", max(0, a - w),
                "context (KV cache)" + (f" · last chat ≈ {tok:,} tokens" if tok else ": chats, documents"))
            add(pool, "cache:mlx", "cache", "MLX cache", c, "reusable MLX memory, freed when needed")
            rss = procs.get(int(mm["pid"]), (0, ""))[0]
            add(ram, "rt:mlx", "runtime", "MLX runtime", rss - a - c if rss > a + c else (0 if sys.platform == "darwin" else rss),
                "the MLX server process")
            procs.pop(int(mm["pid"]), None)
    except Exception:
        pass
    for pid, (rss, cmd) in procs.items():
        kind = ai_kind(cmd)
        v_b = gpu.get(pid, 0)
        if kind == "llama":
            mid, size = _llama_model(cmd)
            if mid is None:
                add(ram, "rt:llama", "runtime", "llama.cpp router", rss, "the llama-server router process")
                add(vram, "rt:llama", "runtime", "llama.cpp router", v_b, "the llama-server router process")
                continue
            label = nm(mid) if mid in MEM_HINT["ids"] else mid
            wv = min(size, v_b) if size else 0           # weights go to the GPU first, the rest stays in RAM
            add(vram, f"w:{mid}", "weights", label, wv, "model weights on the GPU")
            add(vram, f"c:{mid}", "context", f"{label} context", v_b - wv, "context (KV cache) + buffers")
            if vram is not None and v_b:
                add(ram, f"r:{mid}", "runtime", f"{label} (in RAM)", rss,
                    "llama-server memory in RAM")
            elif sys.platform == "darwin" and MAPPED.get(pid):
                wr = MAPPED[pid]
                add(ram, f"w:{mid}", "weights", label, wr, "model weights (pinned for the GPU)")
                add(ram, f"c:{mid}", "context", f"{label} context", rss - wr, "context (KV cache) + buffers")
            else:
                wr = min(size, rss) if size else 0
                add(ram, f"w:{mid}", "weights", label, wr, "model weights")
                add(ram, f"c:{mid}", "context", f"{label} context", rss - wr, "context (KV cache) + buffers")
        elif kind == "mlx":
            add(ram, "rt:mlx", "runtime", "MLX server", rss, "the MLX server process")
        else:
            i, v = _svc_for(kind, cmd)
            if v is None:
                continue
            note = {"a1111": "Stable Diffusion: checkpoint, VAE, buffers", "comfyui": "ComfyUI: loaded models and buffers",
                    "sillytavern": "the SillyTavern app"}.get(kind, "")
            add(ram, f"s:{i}", "service", v["name"], rss, note)
            add(vram, f"s:{i}", "service", v["name"], v_b, note)
    pools = []
    for pool, pused in ((ram, used), (vram, g[2] if g else 0)):
        if pool is None or not pool["total"]:
            continue
        ai = sum(b["bytes"] for b in pool["buckets"])
        system = max(0, pused - ai)
        pool["buckets"].insert(0, {"key": "system", "kind": "system",
                                   "name": "System & apps" if pool is ram else "Other GPU use",
                                   "bytes": system, "note": ("the OS, browser and other apps" if pool is ram
                                                             else "the desktop, games, anything else using the GPU")})
        pool["used"] = min(pool["total"], system + ai)
        pools.append(pool)
    return {"pools": pools, "ts": time.time()}

def memory_loop():
    global MEMSNAP
    while True:
        try:
            MEMSNAP = memory_snapshot()
        except Exception as e:
            MEMSNAP = {"pools": [], "ts": time.time(), "error": str(e)[:200]}
        time.sleep(5 if WINDOWS else 2)

# ---------- status ----------

def status():
    if LLAMA:
        return lc_status()
    loaded = service_loaded()
    mem, limit = mem_info()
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
                       "size_gb": round(size / GB, 1), "fits": not mem or size <= limit})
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
            "mem_gb": round(mem / GB), "limit_gb": round(limit / GB, 1),
            "action": ACTION, "since": st.get("ts"), "time": time.time(),
            "engine": ENGINE, "single": True, "controls": True}

# ---------- llama.cpp backend (HMMS_BACKEND=llamacpp) ----------
# Router mode: llama-server started without -m (with --models-dir / --models-preset or its cache). It lists
#   every model with a status at GET /models, and loads / unloads them with POST /models/load, /models/unload.
#   Several models can be loaded at once (--models-max).
# Single-model mode: llama-server -m model.gguf. One model, live once /health says ok (503 while loading).

LC_LAST = os.path.join(HERE, "llamacpp-last.json")
_lc_act = {}

def post(path, obj, timeout=30):
    req = urllib.request.Request(MLX + path, data=json.dumps(obj).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except Exception:
            return e.code, None
    except Exception as e:
        return None, {"error": str(e)}

def _lc_state(v):
    v = str((v.get("value") if isinstance(v, dict) else v) or "").lower()
    if v in ("loaded", "ready", "running"):
        return "live"
    if v in ("loading", "starting"):
        return "loading"
    if v in ("failed", "error"):
        return "failed"
    return "dead"

def _gguf_size(mid, meta=None):
    if isinstance(meta, dict) and meta.get("size"):
        return int(meta["size"])
    if not mid:
        return 0
    if mid not in _sizes:
        total, cands = 0, [mid] + ([os.path.join(MODELS_DIR, mid)] if MODELS_DIR else [])
        for base in cands:
            try:
                if os.path.isfile(base):
                    total = os.path.getsize(base)
                elif os.path.isfile(base + ".gguf"):
                    total = os.path.getsize(base + ".gguf")
                elif os.path.isdir(base):
                    total = sum(os.path.getsize(os.path.join(base, f)) for f in os.listdir(base)
                                if f.lower().endswith(".gguf") and "mmproj" not in f.lower())
            except OSError:
                pass
            if total:
                break
        _sizes[mid] = total
    return _sizes[mid]

def _lc_remember(router, ids):
    try:
        if ids:
            with open(LC_LAST, "w") as f:
                json.dump({"router": router, "ids": ids}, f)
    except Exception:
        pass

def lc_models():
    """(router mode?, [{id, state, size}], /health code)"""
    health, _ = get("/health")
    code, data = get("/models")
    items = [m for m in ((data or {}).get("data") or []) if isinstance(m, dict) and m.get("id")]
    if code == 200 and any("status" in m for m in items):
        out = [{"id": m["id"], "state": _lc_state(m.get("status")), "size": _gguf_size(m["id"], m.get("meta"))}
               for m in items]
        _lc_remember(True, [m["id"] for m in out])
        return True, out, health
    if code != 200 or not items:
        code, data = get("/v1/models")
        items = [m for m in ((data or {}).get("data") or []) if isinstance(m, dict) and m.get("id")]
    if items:
        m = items[0]
        _lc_remember(False, [m["id"]])
        state = "live" if health == 200 else "loading" if health == 503 else "dead"
        return False, [{"id": m["id"], "state": state, "size": _gguf_size(m["id"], m.get("meta"))}], health
    try:                                    # server down or still loading: show what it had
        last = json.load(open(LC_LAST))
    except Exception:
        last = {}
    state = "loading" if health == 503 else "dead"
    return bool(last.get("router")), [{"id": i, "state": state, "size": _gguf_size(i)} for i in last.get("ids", [])], health

def lc_activity(live_ids, router):
    """[ACTIVITY] from GET /slots: a busy slot that hasn't written yet is reading, else writing."""
    for mid in (live_ids if router else live_ids[:1]):
        code, slots = get("/slots" + ("?model=" + urllib.parse.quote(mid) if router else ""), timeout=1)
        if code != 200 or not isinstance(slots, list):
            continue
        for sl in slots:
            if not isinstance(sl, dict) or not sl.get("is_processing"):
                continue
            nt = sl.get("next_token")
            nt = (nt[0] if nt else {}) if isinstance(nt, list) else (nt or {})
            n, now, key = int(nt.get("n_decoded") or 0), time.time(), (mid, sl.get("id"))
            if n == 0:
                _lc_act.pop(key, None)
                return {"phase": "reading", "tokens": 0, "tps": 0, "progress": None}
            prev = _lc_act.get(key)
            tps = prev[2] if prev else 0
            if prev and n > prev[0] and now > prev[1]:
                inst = (n - prev[0]) / (now - prev[1])
                tps = inst if not tps else tps * 0.6 + inst * 0.4
            if not prev or n != prev[0]:
                _lc_act[key] = (n, now, tps)
            return {"phase": "writing", "tokens": n, "tps": round(tps, 1), "progress": None}
    return {"phase": "idle"}

def lc_status():
    router, items, health = lc_models()
    loaded = service_loaded()
    controls = getattr(MANAGER, "controls", True)
    if health == 200:
        server = "up"
    elif not loaded:
        server = "stopped"
    elif health == 503:
        server = "starting"
    elif health is None:
        server = "starting" if controls else "down"
    else:
        server = "unhealthy"
    ids = [m["id"] for m in items]
    shorts = short_names(ids)
    models = []
    for m in items:
        st = m["state"] if server in ("up", "starting") else "dead"
        if st == "failed":
            st = "dead"
        if ACTION["busy"] and ACTION["type"] == "load" and ACTION["model"] == m["id"] and st == "dead":
            st = "loading"
        models.append({"id": m["id"], "name": short(m["id"]), "short": shorts.get(m["id"], short(m["id"])),
                       "state": st, "progress": 1.0 if st == "live" else 0.0 if st == "loading" else None,
                       "size_gb": round(m["size"] / GB, 1), "fits": True})
    live = [m["id"] for m in models if m["state"] == "live"]
    activity = lc_activity(live, router) if server == "up" and live else {"phase": "idle"}
    mem, limit = mem_info()
    failed = [short(m["id"]) for m in items if m["state"] == "failed"]
    return {"server": server, "models": models, "activity": activity,
            "phase": "loaded" if live else None, "current": live[0] if live else None,
            "error": (f"{', '.join(failed)} failed to load" if failed else
                      f"{ENGINE} answered HTTP {health}" if server == "unhealthy" else None),
            "mem_gb": round(mem / GB), "limit_gb": round(limit / GB, 1),
            "action": ACTION, "since": None, "time": time.time(),
            "engine": ENGINE, "single": (not router) or MODELS_MAX == 1, "controls": controls, "router": router}

def _lc_wait(model_id, want, timeout=900):
    t0 = time.time()
    while time.time() - t0 < timeout:
        time.sleep(1)
        _, items, _ = lc_models()
        st = next((m["state"] for m in items if m["id"] == model_id), None)
        if st == want:
            return True, None
        if st == "failed":
            return False, "failed to load (see the llama-server log)"
    return False, "timed out"

def _lc_run(kind, model_id):
    name = short(model_id)
    code, body = post("/models/" + kind, {"model": model_id}, timeout=60)
    if code != 200:
        err = (body or {}).get("error") if isinstance(body, dict) else None
        err = err.get("message") if isinstance(err, dict) else err
        return set_action(busy=False, ok=False, message=f"{kind.capitalize()} failed: {name} ({err or code})")
    ok, why = _lc_wait(model_id, "live" if kind == "load" else "dead")
    if ok:
        set_action(busy=False, ok=True, message=f"{name} is live" if kind == "load" else f"{name} offloaded")
    else:
        set_action(busy=False, ok=False, message=f"{name} {why}")

def lc_action(kind, model_id):
    """Called with _lock held. Returns (http_code, ok, message)."""
    router, items, health = lc_models()
    controls = getattr(MANAGER, "controls", True)
    if not model_id and kind == "offload":
        model_id = next((m["id"] for m in items if m["state"] == "live"), None)
    if not model_id:
        return 400, False, "No model given"
    name = short(model_id)
    if router:
        if health != 200:
            return 409, False, f"{ENGINE} isn't running. Start it first"
        if model_id not in [m["id"] for m in items]:
            return 404, False, f"{name} isn't one of {ENGINE}'s models"
        verb = "Loading" if kind == "load" else "Offloading"
        set_action(type=kind, model=model_id, busy=True, ok=None, message=f"{verb} {name}")
        threading.Thread(target=_lc_run, args=(kind, model_id), daemon=True).start()
        return 202, True, f"{verb} {name}"
    # single-model mode: the only way to change what's loaded is to stop / start the server
    if not controls:
        return 409, False, ("This llama-server runs one model and MSMS doesn't control it. "
                            "Run llama-server in router mode (no -m, use --models-dir) to switch models")
    if kind == "offload":
        if not service_loaded():
            return 409, False, f"{ENGINE} is stopped. Nothing is loaded"
        set_action(type="offload", model=model_id, busy=True, ok=None, message=f"Offloading {name}")
        threading.Thread(target=_run_cmd, args=("Offload", MANAGER.stop, f"{name} offloaded"), daemon=True).start()
        return 202, True, f"Offloading {name}"
    if service_loaded() and health == 200:
        return 409, False, f"{name} is already live (this llama-server runs one model)"
    set_action(type="load", model=model_id, busy=True, ok=None, message=f"Loading {name}")
    threading.Thread(target=_run_cmd, args=("Load", MANAGER.start, f"{name} is starting"), daemon=True).start()
    return 202, True, f"Loading {name}"

# ---------- http ----------

# ---------- extra services: A1111 / Forge, ComfyUI, SillyTavern ----------
SERVICES_FILE = os.environ.get("HMMS_SERVICES_FILE") or os.path.join(HERE, "services.json")
SD_EXT = (".safetensors", ".ckpt", ".gguf", ".sft")
SVC_TITLES = {"a1111": "A1111", "comfyui": "ComfyUI", "sillytavern": "SillyTavern"}


def load_services():
    try:
        with open(SERVICES_FILE, encoding="utf-8-sig") as f:
            raw = json.load(f)
    except Exception:
        return []
    out = []
    for e in raw if isinstance(raw, list) else []:
        kind = str(e.get("kind", "")).lower().replace(" ", "").replace("-", "")
        if kind in ("forge", "sdwebui", "automatic1111", "stablediffusion"):
            kind = "a1111"
        if kind not in SVC_TITLES or not e.get("url"):
            continue
        out.append({"kind": kind, "name": e.get("name") or SVC_TITLES[kind], "url": str(e["url"]).rstrip("/"),
                    "models_dir": e.get("models_dir") or "", "lock": threading.Lock(),
                    "unloaded": False, "loading": None, "last_run": None, "freed_run": None,
                    "snap": {"kind": kind, "name": e.get("name") or SVC_TITLES[kind], "up": False, "models": [],
                             "current": None, "state": "unknown", "activity": {"phase": "idle"},
                             "can_load": False, "can_unload": False, "info": "", "message": ""}})
    return out


def svc_get(svc, path, timeout=3):
    try:
        with urllib.request.urlopen(svc["url"] + path, timeout=timeout) as r:
            body = r.read()
            try:
                return r.status, json.loads(body or b"null")
            except ValueError:
                return r.status, None
    except urllib.error.HTTPError as e:
        return e.code, None
    except Exception:
        return None, None


def svc_post(svc, path, obj, timeout=30):
    req = urllib.request.Request(svc["url"] + path, data=json.dumps(obj).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
    except Exception:
        return None


def folder_models(d):
    """Model files in a folder (and its subfolders), as names relative to it."""
    out = []
    if not d or not os.path.isdir(d):
        return out
    for root, dirs, files in os.walk(d):
        if root[len(d):].count(os.sep) >= 3:
            dirs[:] = []
        for f in files:
            if f.lower().endswith(SD_EXT):
                out.append(os.path.relpath(os.path.join(root, f), d).replace("\\", "/"))
    return sorted(out, key=str.lower)


def _stem(name):
    n = re.split(r"[\\/]", name or "")[-1]
    n = re.sub(r"\s*\[[0-9a-f]+\]$", "", n)            # A1111 titles end in " [hash]"
    for ext in SD_EXT:
        if n.lower().endswith(ext):
            n = n[: -len(ext)]
    return n


def _same(a, b):
    return bool(a) and bool(b) and _stem(a).lower() == _stem(b).lower()


def a1111_poll(svc):
    snap = {"can_load": False, "can_unload": False, "info": "", "activity": {"phase": "idle"}}
    code, models = svc_get(svc, "/sdapi/v1/sd-models")
    up = code is not None
    api = code == 200 and isinstance(models, list)
    names = [m.get("title") or m.get("model_name") for m in models] if api else []
    if not names:
        names = folder_models(svc["models_dir"])
    current = None
    if api:
        c2, opts = svc_get(svc, "/sdapi/v1/options", timeout=4)
        if c2 == 200 and isinstance(opts, dict):
            cur = opts.get("sd_model_checkpoint")
            current = next((n for n in names if _same(n, cur) or n == cur), cur)
        c3, prog = svc_get(svc, "/sdapi/v1/progress?skip_current_image=true")
        if c3 == 200 and isinstance(prog, dict):
            st = prog.get("state") or {}
            if st.get("job_count", 0) > 0 or (prog.get("progress") or 0) > 0:
                snap["activity"] = {"phase": "generating", "progress": prog.get("progress") or 0}
                svc["unloaded"] = False          # generating means a model is in memory
        snap.update(can_load=True, can_unload=True)
    elif up:
        snap["message"] = "Start A1111 with --api so MSMS can see and switch its models"
    snap.update(up=up, names=names, current=current)
    return snap


def comfy_last_ckpt(svc):
    code, hist = svc_get(svc, "/history?max_items=1")
    if code != 200 or not isinstance(hist, dict) or not hist:
        return None, None
    pid, item = list(hist.items())[-1]
    graph = (item.get("prompt") or [None, None, {}])[2] or {}
    for node in graph.values():
        inputs = node.get("inputs") or {}
        for key in ("ckpt_name", "unet_name", "model_name"):
            if isinstance(inputs.get(key), str):
                return pid, inputs[key]
    return pid, None


def comfy_poll(svc):
    snap = {"can_load": False, "can_unload": False, "info": "", "activity": {"phase": "idle"}}
    code, ckpts = svc_get(svc, "/models/checkpoints")
    up = code is not None
    names = list(ckpts) if code == 200 and isinstance(ckpts, list) else []
    if not up:
        code2, _ = svc_get(svc, "/system_stats")
        up = code2 is not None
    for n in folder_models(svc["models_dir"]):
        if not any(_same(n, x) for x in names):
            names.append(n)
    current = None
    if up:
        c, st = svc_get(svc, "/system_stats")
        if c == 200 and isinstance(st, dict) and st.get("devices"):
            d = st["devices"][0]
            tot, free = d.get("vram_total") or 0, d.get("vram_free") or 0
            if tot:
                snap["info"] = f"VRAM {round((tot - free) / GB, 1)} / {round(tot / GB, 1)} GB used"
        c, q = svc_get(svc, "/queue")
        if c == 200 and isinstance(q, dict) and q.get("queue_running"):
            n = len(q.get("queue_pending") or [])
            snap["activity"] = {"phase": "generating", "progress": None, "queued": n}
        pid, ck = comfy_last_ckpt(svc)
        if pid and pid != svc["freed_run"]:      # a model used since our last "free VRAM"
            current = next((n for n in names if _same(n, ck)), ck)
        snap.update(can_unload=True)
    snap.update(up=up, names=names, current=current)
    return snap


def tavern_poll(svc):
    code, _ = svc_get(svc, "/", timeout=3)
    return {"up": code is not None and code < 500, "names": [], "current": None, "can_load": False,
            "can_unload": False, "info": "", "activity": {"phase": "idle"}}


def svc_refresh(svc):
    poll = {"a1111": a1111_poll, "comfyui": comfy_poll, "sillytavern": tavern_poll}[svc["kind"]]
    try:
        snap = poll(svc)
    except Exception as e:
        snap = {"up": False, "names": [], "current": None, "info": "", "activity": {"phase": "idle"},
                "can_load": False, "can_unload": False, "message": str(e)}
    names, current, loading = snap.pop("names"), snap["current"], svc["loading"]
    if svc["kind"] == "a1111" and svc["unloaded"]:
        current = None
    snap["current"] = current
    snap["loading"] = loading
    models = []
    for n in names:
        st = "loading" if loading and _same(n, loading) else ("live" if current and _same(n, current) else "dead")
        models.append({"id": n, "name": _stem(n), "short": short(_stem(n)), "state": st})
    if svc["kind"] == "sillytavern":
        state = "live" if snap["up"] else "dead"
    elif not snap["up"]:
        state = "unknown"
    else:
        state = "loading" if loading else ("live" if current else "dead")
    snap.update(kind=svc["kind"], name=svc["name"], models=models, state=state)
    snap.setdefault("message", "")
    svc["snap"] = snap


def services_loop():
    while True:
        for svc in SERVICES:
            svc_refresh(svc)
        time.sleep(1.5)


def svc_action(i, op, model):
    if not (0 <= i < len(SERVICES)):
        return 404, False, "No such service"
    svc = SERVICES[i]
    snap, title = svc["snap"], svc["name"]
    if not snap.get("up"):
        return 409, False, f"{title} isn't running"
    if svc["loading"]:
        return 409, False, f"{title} is busy loading {_stem(svc['loading'])}"
    if op == "load":
        if not snap.get("can_load"):
            if svc["kind"] == "comfyui":
                return 400, False, "ComfyUI loads a model when you run a workflow that uses it"
            return 400, False, snap.get("message") or f"{title} can't load models from here"
        if not model:
            return 400, False, "Which model?"

        def run():
            if svc["unloaded"] and _same(model, svc.get("last_current")):
                svc_post(svc, "/sdapi/v1/reload-checkpoint", {}, timeout=900)   # same model back in memory
            else:
                svc_post(svc, "/sdapi/v1/options", {"sd_model_checkpoint": model}, timeout=900)   # switches + loads
            svc["unloaded"] = False
            svc["loading"] = None
            svc_refresh(svc)
        svc["loading"] = model
        svc_refresh(svc)
        threading.Thread(target=run, daemon=True).start()
        return 200, True, f"Loading {_stem(model)} in {title}"
    if op == "unload":
        if not snap.get("can_unload"):
            return 400, False, snap.get("message") or f"{title} can't unload from here"

        def run():
            if svc["kind"] == "a1111":
                svc["last_current"] = snap.get("current")
                if svc_post(svc, "/sdapi/v1/unload-checkpoint", {}, timeout=300) == 200:
                    svc["unloaded"] = True
            elif svc_post(svc, "/free", {"unload_models": True, "free_memory": True}, timeout=120) == 200:
                svc["freed_run"], _ = comfy_last_ckpt(svc)
            svc_refresh(svc)
        threading.Thread(target=run, daemon=True).start()
        return 200, True, f"Freeing {title}'s VRAM" if svc["kind"] == "comfyui" else f"Unloading {title}'s model"
    return 400, False, "Unknown action"


SERVICES = load_services()


def with_services(st):
    if SERVICES:
        st["services"] = [svc["snap"] for svc in SERVICES]
    MEM_HINT["ids"] = [m["id"] for m in st.get("models") or []]
    MEM_HINT["sizes"] = {m["id"]: int((m.get("size_gb") or 0) * GB) for m in st.get("models") or []}
    LC_ROUTER_HINT[0] = bool(st.get("router"))
    st["memory"] = MEMSNAP
    st["helper_version"] = HELPER_VERSION
    return st

UPDATING = threading.Lock()

def self_update():
    """The widget's Update button: fetch this helper (and the MLX wrapper, if this machine uses it) from GitHub,
    swap them in only if they are complete, valid Python, restart the model server only if its wrapper changed,
    then restart the helper on the new code. Returns (http code, ok, message)."""
    if not UPDATING.acquire(blocking=False):
        return 409, False, "An update is already running"
    try:
        files = {"status_server.py": os.path.abspath(__file__)}
        wrapper = os.path.join(HERE, "mlx_server_wrapped.py")
        if os.path.exists(wrapper):
            files["mlx_server_wrapped.py"] = wrapper
        new = {}
        base = REPO_RAW                                  # file:... lets you test from a clone
        if not REPO_RAW.startswith("file:"):
            # raw.githubusercontent.com caches a branch ~5 min: ask git which commit main is on, fetch files at it
            with urllib.request.urlopen("https://github.com/mohanad-bahshwan/MSMS.git/info/refs?service=git-upload-pack", timeout=15) as r:
                m = re.search(rb"([0-9a-f]{40}) refs/heads/main", r.read())
            if m:
                base = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/" + m.group(1).decode()
        for name, path in files.items():
            with urllib.request.urlopen(f"{base}/server/{name}", timeout=30) as r:
                code = r.read()
            compile(code, path, "exec")
            if name == "status_server.py" and b'HELPER_VERSION = "' not in code:
                raise ValueError("the downloaded helper looks incomplete")
            new[name] = code
        wrapper_changed = False
        for name, code in new.items():
            path = files[name]
            try:
                same = open(path, "rb").read() == code
            except OSError:
                same = False
            if same:
                continue
            if name == "mlx_server_wrapped.py":
                wrapper_changed = True
            with open(path + ".new", "wb") as f:
                f.write(code)
            os.replace(path + ".new", path)
        v = re.search(rb'HELPER_VERSION = "([^"]+)"', new["status_server.py"]).group(1).decode()
    except Exception as e:
        UPDATING.release()
        return 502, False, f"Server update failed: {e}"
    def restart():
        time.sleep(1)                              # let the reply reach the widget first
        if isinstance(MANAGER, Supervisor):
            if wrapper_changed:                     # the new helper starts the model server again on the new wrapper
                MANAGER.want = False
                MANAGER._kill()
        elif wrapper_changed and MANAGER is not None and getattr(MANAGER, "controls", True):
            try:
                MANAGER.restart()                   # launchd / systemd: pick up the new wrapper
            except Exception:
                pass
        if WINDOWS:
            subprocess.Popen([sys.executable] + sys.argv, cwd=HERE, creationflags=NOWINDOW | 0x00000008)
            os._exit(0)
        os.execv(sys.executable, [sys.executable] + sys.argv)
    threading.Thread(target=restart, daemon=True).start()
    return 200, True, f"Server updated to v{v}, restarting"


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
            self.send_json(200, with_services(status()))
        else:
            self.send_json(404, {"ok": False, "message": "Not found"})

    def do_POST(self):
        if self.headers.get("X-ModelState") != "1":
            return self.send_json(403, {"ok": False, "message": "Missing X-ModelState header"})
        url = urllib.parse.urlparse(self.path)
        if not url.path.startswith("/action/"):
            return self.send_json(404, {"ok": False, "message": "Not found"})
        kind = url.path[len("/action/"):]
        q = urllib.parse.parse_qs(url.query)
        model = q.get("model", [None])[0]
        if kind == "update":
            code, ok, msg = self_update()
        elif kind == "svc":
            try:
                i = int(q.get("i", ["-1"])[0])
            except ValueError:
                i = -1
            code, ok, msg = svc_action(i, q.get("op", [""])[0], model)
        else:
            code, ok, msg = start_action(kind, model)
        self.send_json(code, {"ok": ok, "message": msg})

    def log_message(self, *a):
        pass

MANAGER = None

if __name__ == "__main__":
    if sys.stderr is None:                  # pythonw on Windows: no console, keep errors in a log
        sys.stdout = sys.stderr = open(os.path.join(HERE, "helper.log"), "a", buffering=1)
    MANAGER = make_manager()
    if isinstance(MANAGER, Supervisor):
        for sig in ("SIGTERM", "SIGINT", "SIGHUP", "SIGBREAK"):
            if hasattr(signal, sig):
                try:
                    signal.signal(getattr(signal, sig), MANAGER.shutdown)
                except Exception:
                    pass
    if SERVICES:
        threading.Thread(target=services_loop, daemon=True).start()
    threading.Thread(target=memory_loop, daemon=True).start()
    for attempt in range(120):              # at boot the address (e.g. Tailscale) may not exist yet
        try:
            httpd = ThreadingHTTPServer((HOST, PORT), H)
            break
        except OSError as e:
            if attempt == 119:
                raise
            print(f"Can't listen on {HOST}:{PORT} yet ({e}); retrying", file=sys.stderr, flush=True)
            time.sleep(5)
    httpd.serve_forever()
