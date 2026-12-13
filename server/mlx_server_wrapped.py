"""MSMS: starts mlx_lm.server unchanged (same arguments, same port) and adds, for the MSMS widgets.
Works wherever MLX runs: Apple Silicon (Metal), Linux with NVIDIA (CUDA), Linux CPU.
  - state.json: which model is loading / loaded, with live load progress (bytes in memory)
  - desired.json: the model to bring back on restart ({"model": null} = start empty, i.e. offloaded)
  - a size guard: a model too big for this Mac's memory is refused with an error
    instead of crashing the server with an out-of-memory error.
  - machine.json: this machine's model memory (unified memory / GPU memory / RAM) for the helper.
  - mlxmem.json: live MLX memory, once a second: model weights (measured at load), the KV cache
    (context: chats, thinking, documents), and MLX's reusable buffer cache. Feeds the memory gauge.
"""
import gc, json, os, platform, subprocess, sys, threading, time
from mlx_lm import server as S
import mlx.core as mx

HERE = os.path.dirname(os.path.abspath(__file__))
STATE = os.path.join(HERE, "state.json")
DESIRED = os.path.join(HERE, "desired.json")
MACHINE = os.path.join(HERE, "machine.json")
HF_HUB = os.path.expanduser("~/.cache/huggingface/hub")

def os_memory():
    """Total RAM, for machines where MLX can't tell us (CPU backend)."""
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

def model_memory():
    """Memory models live in: unified memory on Apple Silicon, GPU memory on CUDA, RAM on CPU."""
    if os.environ.get("HMMS_MEMORY_GB"):
        return int(float(os.environ["HMMS_MEMORY_GB"]) * 1024 ** 3), "set by HMMS_MEMORY_GB"
    try:
        info = mx.device_info()
        mem = int(info.get("memory_size") or 0)
        if mem:
            return mem, str(info.get("device_name") or mx.default_device())
    except Exception:
        pass
    return os_memory(), f"{platform.machine()} CPU"

MEM, DEVICE = model_memory()
LIMIT = MEM * float(os.environ.get("HMMS_MEM_FRACTION", "0.70"))
GB = 1024 ** 3

def write(**kw):
    kw.update(pid=os.getpid(), ts=time.time())
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(kw, f)
    os.replace(tmp, STATE)

def read_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return {}

def save_desired(model):
    tmp = DESIRED + ".tmp"
    with open(tmp, "w") as f:
        json.dump({"model": model}, f)
    os.replace(tmp, DESIRED)

def model_bytes(model_id):
    dirs = []
    snaps = os.path.join(HF_HUB, "models--" + str(model_id).replace("/", "--"), "snapshots")
    if os.path.isdir(snaps):
        dirs = [os.path.join(snaps, s) for s in os.listdir(snaps)]
    elif os.path.isdir(str(model_id)):
        dirs = [str(model_id)]
    best = 0
    for d in dirs:
        total = sum(os.path.getsize(os.path.join(d, f)) for f in os.listdir(d) if f.endswith(".safetensors"))
        best = max(best, total)
    return best

WEIGHTS = [0]

def active_memory():
    try:
        return mx.get_active_memory()
    except Exception:
        return 0

# ---------- load: guard + progress ----------
_orig_load = S.ModelProvider._load
def _load(self, model_path, adapter_path=None, draft_model_path=None):
    name = str(model_path)
    size = model_bytes(name)
    if MEM and size > LIMIT:
        raise ValueError(f"{name.split('/')[-1]} needs {size / GB:.1f} GB but this machine has "
                         f"{MEM / GB:.0f} GB (limit {LIMIT / GB:.1f} GB). Refused to avoid a crash.")
    # drop the old model first so the progress figure measures only the new one
    self.reset(); gc.collect(); mx.clear_cache()
    WEIGHTS[0] = 0
    base = active_memory()
    stop = threading.Event()
    def sample():
        while not stop.wait(0.2):
            write(state="loading", model=name, bytes=max(0, active_memory() - base), total=size)
    write(state="loading", model=name, bytes=0, total=size)
    t = threading.Thread(target=sample, daemon=True); t.start()
    try:
        result = _orig_load(self, model_path, adapter_path, draft_model_path)
    except BaseException as e:
        stop.set(); t.join()
        write(state="failed", model=name, error=str(e)[:300])
        raise
    stop.set(); t.join()
    WEIGHTS[0] = max(0, active_memory() - base)    # what this model's weights really take in memory
    write(state="loaded", model=name, bytes=size, total=size, weights=WEIGHTS[0])
    save_desired(name)
    return result
S.ModelProvider._load = _load

# ---------- startup: bring back the last model, or stay empty after an offload ----------
_orig_default = S.ModelProvider.load_default
def load_default(self):
    desired = read_json(DESIRED)
    try:
        if "model" in desired:
            if desired["model"] is None:
                write(state="offloaded", model=None)
                return
            self.load(desired["model"])
            return
        _orig_default(self)
        if self.model_key is None:
            write(state="offloaded", model=None)
    except Exception as e:
        # never let a bad startup load kill the generation thread
        write(state="failed", model=desired.get("model"), error=str(e)[:300])
        self.reset(); gc.collect(); mx.clear_cache()
S.ModelProvider.load_default = load_default

# ---------- generation thread death ----------
_orig_run = S.ResponseGenerator._run_generate
def _run_generate(self):
    _orig_run(self)
    if self._generation_failed:
        write(state="crashed", model=read_json(STATE).get("model"),
              error="generation thread died (see mlx-server.log)")
S.ResponseGenerator._run_generate = _run_generate

# ---------- [ACTIVITY] reading (prompt %) / writing (tokens/s) for the widget ----------
ACTIVITY = os.path.join(HERE, "activity.json")
_act_lock = threading.Lock()
_act = {"phase": "idle", "done": 0, "total": 0, "tokens": 0, "tps": 0.0, "active": 0}
_act_last_write = [0.0]

def set_act(force=False, **kw):
    with _act_lock:
        changed = kw.get("phase") and kw["phase"] != _act["phase"]
        _act.update(kw)
        now = time.time()
        if not (force or changed or now - _act_last_write[0] > 0.2):
            return
        _act_last_write[0] = now
        data = dict(_act, pid=os.getpid(), ts=now)
    tmp = ACTIVITY + ".tmp"
    try:
        with open(tmp, "w") as f:
            json.dump(data, f)
        os.replace(tmp, ACTIVITY)
    except Exception:
        pass

_orig_generate = S.ResponseGenerator.generate
def generate(self, request, generation_args, progress_callback=None):
    with _act_lock:
        _act["active"] += 1
    set_act(force=True, phase="reading", done=0, total=0, tokens=0, tps=0.0)

    def cb(done, total):
        set_act(phase="reading", done=done, total=total)
        if progress_callback is not None:
            progress_callback(done, total)

    def finish():
        with _act_lock:
            _act["active"] = max(0, _act["active"] - 1)
            idle = _act["active"] == 0
        if idle:
            set_act(force=True, phase="idle")

    try:
        ctx, it = _orig_generate(self, request, generation_args, cb)
    except BaseException:
        finish()
        raise

    def wrapped():
        n, t0 = 0, None
        try:
            for r in it:
                n += 1
                if t0 is None:
                    t0 = time.time()
                el = time.time() - t0
                set_act(force=(n == 1), phase="writing", tokens=n, tps=round(n / el, 1) if el > 0.3 else 0.0)
                yield r
        finally:
            finish()
    return ctx, wrapped()
S.ResponseGenerator.generate = generate
# ---------- [/ACTIVITY] ----------

# ---------- live memory for the gauge ----------
MLXMEM = os.path.join(HERE, "mlxmem.json")

def _mem_loop():
    while True:
        try:
            try:
                active, cache, peak = mx.get_active_memory(), mx.get_cache_memory(), mx.get_peak_memory()
            except AttributeError:
                active, cache, peak = mx.metal.get_active_memory(), mx.metal.get_cache_memory(), mx.metal.get_peak_memory()
            with _act_lock:
                tokens = int(_act.get("total") or 0) + int(_act.get("tokens") or 0)
            data = {"pid": os.getpid(), "ts": time.time(), "active": active, "cache": cache, "peak": peak,
                    "weights": WEIGHTS[0], "model": read_json(STATE).get("model"), "tokens": tokens}
            tmp = MLXMEM + ".tmp"
            with open(tmp, "w") as f:
                json.dump(data, f)
            os.replace(tmp, MLXMEM)
        except Exception:
            pass
        time.sleep(1)

# ---------- keep the log readable: drop the helper's once-a-second polls ----------
_orig_log = S.APIHandler.log_message
def log_message(self, fmt, *args):
    if self.command == "GET" and self.path in ("/health", "/v1/models") and \
            self.client_address[0] in ("127.0.0.1", self.server.server_address[0]):
        return
    _orig_log(self, fmt, *args)
S.APIHandler.log_message = log_message

if __name__ == "__main__":
    try:
        with open(MACHINE, "w") as f:
            json.dump({"mem": MEM, "limit": LIMIT, "device": DEVICE, "platform": sys.platform}, f)
    except Exception:
        pass
    write(state="starting", model=None)
    threading.Thread(target=_mem_loop, daemon=True).start()
    sys.argv[0] = "mlx_lm.server"
    sys.exit(S.main())
