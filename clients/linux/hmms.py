#!/usr/bin/env python3
"""MSMS (Model Server Memory Status) for Linux: an always-on-top LED pill for the models on your MLX or llama.cpp server.
https://github.com/mohanad-bahshwan/MSMS

  Click a model            -> menu: Load / Offload / Hide (full name in the menu header)
  Hover a model            -> its full name slides out under the pill
  Power button / right-click -> Restart / Stop / Start the server, choose which models to show
  Chevron on the right     -> slide the pill away to the right edge; click the arrow tab to bring it back
  Drag the pill to move it (position is remembered)
  Follows Hermes (if chosen at install): appears while Hermes runs, disappears when it stops

Needs Python 3 with PyGObject (GTK 3) and pycairo. Runs through XWayland on Wayland desktops,
so it can stay on top and place itself. `--render-test out.png` draws sample states without GTK.
"""
import html, json, math, os, re, sys, threading, time, urllib.parse, urllib.request

VERSION = "1.12.2"   # this widget's version; the "Update available" item compares it with VERSION on GitHub
REPO_RAW = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main"
# raw.githubusercontent.com caches a branch ~5 min, so updates ask git which commit main is on (never cached, no rate
# limit) and fetch files by that commit (can't be stale)
REPO_REFS = "https://github.com/mohanad-bahshwan/MSMS.git/info/refs?service=git-upload-pack"
REPO_AT = "https://raw.githubusercontent.com/mohanad-bahshwan/MSMS"


def main_sha():
    with urllib.request.urlopen(REPO_REFS, timeout=15) as r:
        m = re.search(rb"([0-9a-f]{40}) refs/heads/main", r.read())
    return m.group(1).decode() if m else None
DEFAULT_BASE = "http://localhost:8090"
BASE = os.environ.get("HMMS_URL") or DEFAULT_BASE   # replaced by the config's "server" at start
POLL = 1.0
ACTIVITY = True   # [ACTIVITY] set to False to turn off the reading/writing indicator
M = 16            # transparent margin around the pill, room for its glow
TAB_W, TAB_H = 26, 46
CFG_DIR = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "hmms")
CFG_PATH = os.path.join(CFG_DIR, "config.json")
# Several model servers: config "servers": [{"url": ..., "name": ...}, ...]. The first runs in this process,
# each other one in its own process (--slot N) with its own pill, stacked below the first.
SLOT = 0
STATE_KEYS = ("hidden", "x", "y", "collapsed", "expanded", "memory")


def servers_of(cfg):
    out = []
    for e in cfg.get("servers") or []:
        if isinstance(e, str):
            e = {"url": e}
        if isinstance(e, dict) and e.get("url"):
            out.append({"url": str(e["url"]).rstrip("/"), "name": str(e.get("name") or "")})
    if not out and cfg.get("server"):
        out.append({"url": str(cfg["server"]).rstrip("/"), "name": ""})
    return out


def slot_path():
    return CFG_PATH if SLOT == 0 else os.path.join(CFG_DIR, "config-slot%d.json" % SLOT)

def hexc(h, a=1.0):
    h = h.lstrip("#")
    if len(h) == 8:
        a, h = int(h[:2], 16) / 255, h[2:]
    return (int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255, a)

PALETTE = {
    "live":    {"hi": "#D8FFE2", "mid": "#2EE36A", "lo": "#0A6A2B", "glow": "#33FF77", "label": "LIVE"},
    "loading": {"hi": "#D6ECFF", "mid": "#2F8CFF", "lo": "#0B3C8F", "glow": "#3FA0FF", "label": "LOADING"},
    "dead":    {"hi": "#D4D6DB", "mid": "#6C7078", "lo": "#2B2D32", "glow": "#000000", "label": "OFFLOADED"},   # off = grey
    "unknown": {"hi": "#E0E0E0", "mid": "#7E7E86", "lo": "#2E2E33", "glow": "#000000", "label": "NO SIGNAL"},
    "idle":    {"hi": "#FFF1C9", "mid": "#FFC23A", "lo": "#7A4D00", "glow": "#FFC94D", "label": "READY"},
}
GLOW_AMT = {"live": 0.95, "loading": 0.95, "dead": 0.0, "unknown": 0.0, "idle": 0.6}
REV_MS = [720, 520, 360, 240, 150]          # rev-up pulse per fifth of the load: idle -> redline
BLUE, MINT, GREEN, BLACK = hexc("#3FA0FF"), hexc("#7FC4FF"), hexc("#33FF77"), hexc("#000000")   # MINT: revving (reading %) is blue
DOT = "  ·  "
# memory gauge: one colour and one word per kind of memory (the word sits inside its piece of the bar)
MEM_COL = {"system": "#8B93A1", "weights": "#FF9F0A", "context": "#0A84FF", "cache": "#BF5AF2", "runtime": "#2DD4BF",
           "a1111": "#FFD60A", "comfyui": "#FF375F", "sillytavern": "#30D158"}
MEM_WORD = {"system": "SYSTEM", "weights": "MODEL", "context": "CONTEXT", "cache": "CACHE", "runtime": "ENGINE",
            "a1111": "IMAGES", "comfyui": "COMFYUI", "sillytavern": "TAVERN", "free": "FREE"}
MEM_ROW = 20
GB_ = 1024 ** 3

# ---------- small math ----------
def lerp(a, b, t): return a + (b - a) * t
def lerp_c(a, b, t): return tuple(lerp(x, y, t) for x, y in zip(a, b))
def approach(cur, target, dt, rate=9.0): return cur + (target - cur) * (1 - math.exp(-dt * rate))
def approach_c(cur, target, dt, rate=9.0):
    k = 1 - math.exp(-dt * rate)
    return tuple(c + (t - c) * k for c, t in zip(cur, target))
def ease_io(t): return 4 * t ** 3 if t < 0.5 else 1 - (-2 * t + 2) ** 3 / 2
def pulse(phase, hi, lo): return lerp(lo, hi, 0.5 + 0.5 * math.cos(2 * math.pi * phase))
def keyframes(pairs, t):
    if t <= pairs[0][0]:
        return pairs[0][1]
    for (t0, v0), (t1, v1) in zip(pairs, pairs[1:]):
        if t <= t1:
            return lerp(v0, v1, (t - t0) / (t1 - t0))
    return pairs[-1][1]

def rounded(cr, x, y, w, h, r, left=True, right=True):
    r = min(r, h / 2, w / 2)
    cr.new_sub_path()
    if right:
        cr.arc(x + w - r, y + r, r, -math.pi / 2, 0); cr.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    else:
        cr.line_to(x + w, y); cr.line_to(x + w, y + h)
    if left:
        cr.arc(x + r, y + h - r, r, math.pi / 2, math.pi); cr.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    else:
        cr.line_to(x, y + h); cr.line_to(x, y)
    cr.close_path()

# ---------- text: Pango when available (nicer), cairo toy text otherwise ----------
class Text:
    def __init__(self):
        self.pango = None
        try:
            import gi
            gi.require_version("Pango", "1.0"); gi.require_version("PangoCairo", "1.0")
            from gi.repository import Pango, PangoCairo
            self.pango = (Pango, PangoCairo)
        except Exception:
            pass

    def _layout(self, cr, text, px, weight):
        Pango, PangoCairo = self.pango
        lay = PangoCairo.create_layout(cr)
        fd = Pango.FontDescription.from_string("Sans")
        fd.set_absolute_size(px * Pango.SCALE)
        fd.set_weight({"bold": Pango.Weight.BOLD, "semibold": Pango.Weight.SEMIBOLD, "black": Pango.Weight.HEAVY}.get(weight, Pango.Weight.NORMAL))
        lay.set_font_description(fd)
        lay.set_text(text, -1)
        return lay

    def _toy(self, cr, px, weight):
        import cairo
        cr.select_font_face("Sans", cairo.FONT_SLANT_NORMAL,
                            cairo.FONT_WEIGHT_BOLD if weight in ("bold", "semibold", "black") else cairo.FONT_WEIGHT_NORMAL)
        cr.set_font_size(px)

    def width(self, cr, text, px, weight="normal"):
        if not text:
            return 0
        if self.pango:
            return self._layout(cr, text, px, weight).get_pixel_size()[0]
        self._toy(cr, px, weight)
        return cr.text_extents(text).x_advance

    def draw(self, cr, text, x, yc, px, weight, rgba):
        cr.set_source_rgba(*rgba)
        self._draw(cr, text, x, yc, px, weight)

    def path(self, cr, text, x, yc, px, weight):
        """Add the text's outline to the current path (vertically centred on yc, like draw)."""
        if self.pango:
            lay = self._layout(cr, text, px, weight)
            w, h = lay.get_pixel_size()
            cr.move_to(x, yc - h / 2)
            self.pango[1].layout_path(cr, lay)
        else:
            self._toy(cr, px, weight)
            fe = cr.font_extents()
            cr.move_to(x, yc + (fe[0] - fe[1]) / 2)
            cr.text_path(text)

    def _draw(self, cr, text, x, yc, px, weight):
        if self.pango:
            lay = self._layout(cr, text, px, weight)
            w, h = lay.get_pixel_size()
            cr.move_to(x, yc - h / 2)
            self.pango[1].show_layout(cr, lay)
        else:
            self._toy(cr, px, weight)
            fe = cr.font_extents()
            cr.move_to(x, yc + (fe[0] - fe[1]) / 2)
            cr.show_text(text)

    def fit(self, cr, text, px, weight, max_w):
        if self.width(cr, text, px, weight) <= max_w:
            return text
        while len(text) > 1 and self.width(cr, text + "…", px, weight) > max_w:
            text = text[:-1]
        return text + "…"

# ---------- one model chip ----------
class Chip:
    def __init__(self, m):
        self.id, self.model, self.state = m["id"], m, None
        p = PALETTE["unknown"]
        self.hi, self.mid, self.lo, self.glow = (hexc(p[k]) for k in ("hi", "mid", "lo", "glow"))
        self.glow_amt, self.led_alpha, self.bright = 0.0, 1.0, 0.55
        self.rev, self.phase, self.lock_t = -1, 0.0, None
        self.bar, self.bar_alpha, self.bar_col = 0.0, 0.0, BLUE
        self.act, self.act_text, self.sweep_alpha, self.sweep_t, self.shimmer = "idle", "", 0.0, 0.0, 0.0
        self.hover, self.hovering, self.appear, self.shake_t = 0.0, False, 0.0, None

    def update(self, m, app, now):
        prev, st = self.state, m["state"]
        self.model = m
        if st == "loading":
            prog = float(m.get("progress") or 0)
            self.rev = min(4, int(prog * 5))
            app.any_loading = True
            app.rev_bucket = max(app.rev_bucket, self.rev)
        elif prev == "loading":
            self.rev = -1
        if prev != st:
            self.state = st
            if st == "live" and prev not in (None, "live", "unknown"):
                pass        # (no green flash when a model finishes loading: the light just turns solid green)

    def set_activity(self, a, app):   # [ACTIVITY]
        phase = a.get("phase", "idle") if (a and self.state == "live") else "idle"
        word = "Reading"
        if phase == "generating":         # A1111 / ComfyUI making an image: shown like reading
            phase, word = "reading", "Generating"
        if phase == "reading":
            p = a.get("progress")
            self.act_text = f"{word} {int(float(p) * 100)}%" if p is not None else f"{word}…"
            app.any_reading = True
        elif phase == "writing":
            self.act_text = f"{round(float(a.get('tps') or 0))} t/s"
        else:
            self.act_text = ""
        self.act = phase
        self.act_prog = a.get("progress") if a else None

    def step(self, dt, now):
        st = self.state or "unknown"
        p = PALETTE[st]
        self.hi = approach_c(self.hi, hexc(p["hi"]), dt, 7)
        self.mid = approach_c(self.mid, hexc(p["mid"]), dt, 7)
        self.lo = approach_c(self.lo, hexc(p["lo"]), dt, 7)
        self.glow = approach_c(self.glow, hexc(p["glow"]) if st != "unknown" else self.glow, dt, 7)
        if self.act == "writing":
            self.shimmer += dt / (2 * 0.26)
            self.glow_amt = pulse(self.shimmer, 1.0, 0.45)
        else:
            self.glow_amt = approach(self.glow_amt, GLOW_AMT[st], dt, 6)
        if st == "loading" and self.rev >= 0:
            self.phase += dt / (2 * REV_MS[self.rev] / 1000)
            self.led_alpha = pulse(self.phase, 1.0, 0.3)
        else:
            self.led_alpha = approach(self.led_alpha, 1.0, dt, 10)
        self.bright = approach(self.bright, 1.0 if st == "live" else 0.55, dt, 8)
        # progress bar: blue while loading, mint while reading the prompt
        if st == "loading":
            target, alpha, col = max(0.04, float(self.model.get("progress") or 0)), 1.0, BLUE
        elif self.act == "reading":
            target, alpha, col = max(0.06, float(self.act_prog or 0)), 1.0, MINT
        else:
            target, alpha, col = (1.0 if self.bar_alpha > 0.05 else 0.0), 0.0, self.bar_col
        self.bar = approach(self.bar, target, dt, 8)
        self.bar_alpha = approach(self.bar_alpha, alpha, dt, 6 if alpha else 3)
        self.bar_col = approach_c(self.bar_col, col, dt, 8)
        if self.act == "reading":
            self.sweep_t += dt / 1.1
        self.sweep_alpha = 0.0      # no light sweeping across the pill while revving
        self.hover = approach(self.hover, 0.08 if self.hovering else 0.0, dt, 14)
        self.appear = approach(self.appear, 1.0, dt, 7)

    def label(self):
        return self.model.get("short") or self.model.get("name") or self.id

    def width(self, w, cr):
        # always the bold width (a pill doesn't grow when it goes live); the activity label sits under the name
        x = 9 + 14 + 8 + w.text.width(cr, self.label(), 12.5, "semibold")
        if not self.model.get("fits", True):
            x += 6 + 9
        return x + 12

def svc_label(v):
    """What a service chip says: the model in memory, the one loading, or the service state."""
    if v.get("kind") == "sillytavern":
        return "running" if v.get("up") else "offline"
    if not v.get("up"):
        return "offline"
    mid = v.get("loading") or v.get("current")
    if not mid:
        return "idle" if v.get("kind") == "comfyui" else "no model"
    hit = next((m for m in v.get("models") or [] if m["id"] == mid), None)
    return hit["short"] if hit else re.split(r"[\\/]", mid)[-1]


def svc_model(v, i):
    st = v.get("state") if v.get("state") in PALETTE else "unknown"
    full = v.get("loading") or v.get("current") or svc_label(v)
    return {"id": f"svc:{i}", "name": full, "short": svc_label(v), "state": st, "fits": True, "svc": i}


def vtuple(v):
    try:
        return tuple(int(x) for x in str(v).strip().lstrip("v").split("."))
    except ValueError:
        return (0,)


# ---------- the widget: state + drawing, no GTK here ----------
class Widget:
    def __init__(self):
        self.text = Text()
        self.engine = "MLX"          # set from the server's status: "MLX" or "llama.cpp"
        self.cfg = {"hidden": [], "x": None, "y": None, "collapsed": False,
                    "server": None, "follow_hermes": False, "hermes_gateway": False}
        try:
            with open(CFG_PATH) as f:
                self.cfg.update(json.load(f))
        except Exception:
            pass
        if SLOT:
            self.cfg.update({"hidden": [], "x": None, "y": None, "collapsed": False})
            try:
                with open(slot_path()) as f:
                    self.cfg.update({k: v for k, v in json.load(f).items() if k in STATE_KEYS})
            except Exception:
                pass
        srv = servers_of(self.cfg)
        self.name = srv[SLOT]["name"] if SLOT < len(srv) else ""   # shown next to the engine when there are several servers
        self.last, self.fails, self.chips, self.order = None, 0, {}, None
        self.any_loading = self.any_reading = False
        self.rev_bucket, self.lock_t, self.pill_phase = 0, None, 0.0
        self.pill_col, self.pill_a, self.pill_spread, self.pill_offy = BLACK, 0.55, 22.0, 4.0
        self.border_col = hexc("#40FFFFFF")
        self.toast_text, self.toast_col, self.toast_until, self.toast_h = "", hexc("#D9FFFFFF"), 0, 0.0
        self.hover_id, self.hover_info = None, False
        self.seen_action = None
        self.mode = "collapsed" if self.cfg.get("collapsed") else "pill"
        self.latest = None           # newest version on GitHub, once checked
        self.groups = None           # several servers: one segment each (None = the classic single-server pill)
        self.mem_anim = {}           # memory gauge: animated size of each piece, per pool
        self.mem_h = 0.0             # height of the gauge rows (animated)
        self.mem_hover = None        # (pool id, piece key) under the pointer
        self.gstate = {}             # per segment: open (0..1), hover, LED colour, pulse phase
        self.pill_alpha = 1.0
        self.regions = []
        self.hover_region = None
        self.size = (200, 72)
        self.win_alpha = 1.0

    def save(self):
        try:
            os.makedirs(CFG_DIR, exist_ok=True)
            data = self.cfg if SLOT == 0 else {k: self.cfg[k] for k in STATE_KEYS if k in self.cfg}
            with open(slot_path(), "w") as f:
                json.dump(data, f)
        except Exception:
            pass

    # ----- status from the MLX server -----
    def label(self):
        return f"{self.engine} · {self.name}" if self.name else self.engine

    # ----- several servers: one segment each, like an accordion -----
    def build_groups(self, s):
        svcs = (s or {}).get("services") or []
        if not s or not svcs:
            return None
        groups = []
        mains = [m for m in s["models"] if m["id"] not in self.cfg["hidden"]]
        a = s.get("activity") or {}
        groups.append({"key": "main", "title": self.label(), "kind": "main", "up": s.get("server") == "up",
                       "models": mains, "all": mains, "act": a, "info": "", "svc": None})
        for i, v in enumerate(svcs):
            if v.get("kind") == "sillytavern":
                ms = [{"id": f"svc:{i}:@", "mid": None, "svc": i, "name": v.get("name", ""), "fits": True,
                       "short": "running" if v.get("up") else "offline", "state": "live" if v.get("up") else "dead"}]
            else:
                ms = [dict(m, id=f"svc:{i}:{m['id']}", mid=m["id"], svc=i, fits=True) for m in v.get("models") or []]
            groups.append({"key": f"svc:{i}", "title": v.get("name", ""), "kind": v.get("kind"), "up": bool(v.get("up")),
                           "models": ms, "all": ms, "act": v.get("activity") or {}, "info": v.get("info", ""), "svc": i})
        for g in groups:
            states = [m["state"] for m in g["all"]]
            g["live"] = sum(1 for x in states if x == "live")
            g["total"] = len(states)
            if not g["up"]:
                g["led"] = "dead"
            elif "loading" in states:
                g["led"] = "loading"
            elif g["live"]:
                g["led"] = "live"
            else:
                g["led"] = "idle"
            if g["kind"] == "sillytavern":
                g["count"], g["count_col"] = ("", None)
            elif not g["up"]:
                g["count"], g["count_col"] = "offline", "#FF7A7E"
            elif not g["total"]:
                g["count"], g["count_col"] = "no models", "#FF7A7E"
            else:
                g["count"], g["count_col"] = f"{g['live']}/{g['total']}", "#7CFFA4" if g["live"] else "#FFC94D"
            ph = (g["act"] or {}).get("phase")
            p = (g["act"] or {}).get("progress")
            if ph in ("reading", "generating"):
                g["act_text"] = f"{int(float(p) * 100)}%" if p is not None else "busy"
            elif ph == "writing":
                g["act_text"] = f"{round(float(g['act'].get('tps') or 0))} t/s"
            else:
                g["act_text"] = ""
            # chips shown when the segment is open: what's in memory first; long lists end in "+N more"
            vis = g["models"]
            if g["svc"] is not None and g["kind"] != "sillytavern":
                vis = sorted(vis, key=lambda m: {"live": 0, "loading": 1}.get(m["state"], 2))
                if not vis:
                    vis = [{"id": f"svc:{g['svc']}:+more", "mid": None, "svc": g["svc"], "fits": True,
                            "name": "No models found", "short": "No models", "state": "unknown"}]
            elif not vis:
                vis = [{"id": "<empty>", "name": "No models shown", "state": "unknown", "fits": True}]
            g["visible"] = vis
        return groups

    # ----- memory gauge -----
    def mem_pools(self):
        if not self.cfg.get("memory", True) or not self.last:
            return []
        return [p for p in (self.last.get("memory") or {}).get("pools") or [] if p.get("total")]

    def mem_kind(self, b):
        """The kind that picks a piece's colour and word: a service's own kind (a1111 / comfyui / sillytavern)."""
        kind = b.get("kind")
        if kind == "service":
            try:
                return ((self.last or {}).get("services") or [])[int(b.get("key", "")[2:])]["kind"]
            except Exception:
                return "a1111"
        return kind

    def mem_color(self, b):
        return hexc(MEM_COL.get(self.mem_kind(b), "#8B93A1"))

    def mem_word(self, b):
        return MEM_WORD.get(self.mem_kind(b), "")

    def mem_text(self, pool, b):
        tot = pool.get("total") or 1
        return f"{b['name']}{DOT}{b['bytes'] / GB_:.1f} GB ({100 * b['bytes'] / tot:.0f}%){DOT}{b.get('note', '')}"

    def mem_label(self, pool):
        n = pool.get("name", "")
        if n == "Unified memory":
            return "MEMORY"
        return n.replace("GPU · ", "").upper() if n.startswith("GPU") else n.upper()

    def expanded(self):
        keys = [g["key"] for g in self.groups or []]
        k = self.cfg.get("expanded", "main")
        return k if k in keys or k is None else "main"

    def toggle_group(self, key):
        self.cfg["expanded"] = None if self.expanded() == key else key
        self.save()
        for g in self.groups or []:
            if g["key"] == key:
                for m in g["visible"]:
                    c = self.chips.get(m["id"])
                    if c:
                        c.appear = 0.0

    def on_status(self, s, now):
        if s is None:
            self.fails += 1
            if self.fails >= 3:
                self.last = None
        else:
            self.fails, self.last = 0, s
            self.engine = s.get("engine") or "MLX"
        s = self.last
        self.groups = self.build_groups(s)
        if self.groups is not None:
            return self.on_status_groups(s, now)
        models = [m for m in (s["models"] if s else []) if m["id"] not in self.cfg["hidden"]]
        order = "<offline>" if s is None else ("<empty>" if not models else "|".join(m["id"] for m in models))
        svcs = (s.get("services") or []) if s else []
        order += "".join(f"||svc{i}={v.get('name')}" for i, v in enumerate(svcs))
        if order != self.order:
            self.order, old, self.chips = order, self.chips, {}
            if s is None:
                self.chips["<offline>"] = Chip({"id": "<offline>", "name": f"{self.label()} unreachable", "state": "unknown"})
            elif not models:
                self.chips["<empty>"] = Chip({"id": "<empty>", "name": "No models shown", "state": "unknown"})
            else:
                for m in models:
                    self.chips[m["id"]] = old.get(m["id"]) or Chip(m)
            for i, v in enumerate(svcs):
                self.chips[f"svc:{i}"] = old.get(f"svc:{i}") or Chip(svc_model(v, i))
        self.any_loading = self.any_reading = False
        self.rev_bucket = 0
        for i, v in enumerate(svcs):
            c = self.chips.get(f"svc:{i}")
            if c:
                c.update(svc_model(v, i), self, now)
                if ACTIVITY:
                    c.set_activity(v.get("activity"), self)
        if s is None or not models:
            for c in self.chips.values():
                if not c.id.startswith("svc:"):
                    c.update(dict(c.model, state="unknown"), self, now)
            return
        for m in models:
            self.chips[m["id"]].update(m, self, now)
        if ACTIVITY:   # [ACTIVITY]
            for m in models:
                self.chips[m["id"]].set_activity(s.get("activity") if m["id"] == s.get("current") else None, self)
        if self.hover_info and self.hover_id in self.chips:
            self.toast_text = self.hover_text(self.chips[self.hover_id].model)
        a = s.get("action") or {}
        if a.get("ts") and a["ts"] != self.seen_action and not a.get("busy") and a.get("message"):
            if self.seen_action is not None:
                self.toast(a["message"], "ok" if a.get("ok") else "err")
            self.seen_action = a["ts"]
        elif self.seen_action is None:
            self.seen_action = a.get("ts", 0)

    def on_status_groups(self, s, now):
        allm = [m for g in self.groups for m in g["visible"]]
        order = "G|" + "|".join(m["id"] for m in allm)
        if order != self.order:
            self.order, old, self.chips = order, self.chips, {}
            for m in allm:
                self.chips[m["id"]] = old.get(m["id"]) or Chip(m)
        self.any_loading = self.any_reading = False
        self.rev_bucket = 0
        for g in self.groups:
            for m in g["visible"]:
                c = self.chips[m["id"]]
                c.update(m, self, now)
                if ACTIVITY:
                    cur = m.get("mid") if g["svc"] is not None else m["id"]
                    on = (g["svc"] is None and cur == s.get("current")) or (g["svc"] is not None and m["state"] == "live")
                    c.set_activity(g["act"] if on else None, self)
            if g["act_text"] and g["key"] != self.expanded():
                self.any_reading = self.any_reading or g["act"].get("phase") in ("reading", "generating")
        if self.hover_info and self.hover_id in self.chips:
            self.toast_text = self.hover_text(self.chips[self.hover_id].model)
        a = s.get("action") or {}
        if a.get("ts") and a["ts"] != self.seen_action and not a.get("busy") and a.get("message"):
            if self.seen_action is not None:
                self.toast(a["message"], "ok" if a.get("ok") else "err")
            self.seen_action = a["ts"]
        elif self.seen_action is None:
            self.seen_action = a.get("ts", 0)

    # ----- messages under the pill -----
    def toast(self, text, kind="info", now=None):
        self.toast_text = text
        self.toast_col = hexc({"info": "#D9FFFFFF", "ok": "#7CFFA4", "warn": "#FFC94D", "err": "#FF7A7E"}[kind])
        self.toast_until = (now or time.time()) + 4
        self.hover_info = False

    def hover_text(self, m):
        if "svc" in m:              # A1111 / ComfyUI / SillyTavern chip
            v = ((self.last or {}).get("services") or [{}] * (m["svc"] + 1))[m["svc"]]
            lab = "" if m["id"].endswith(("+more", ":@")) or m["id"].startswith("svc:") and m["id"].count(":") == 1 \
                else DOT + PALETTE.get(m["state"], PALETTE["unknown"])["label"]
            return f"{v.get('name', '')}{DOT}{m['name']}{lab}" + (f"{DOT}{v['info']}" if v.get("info") else "")
        t = f"{m.get('name', m['id'])}{DOT}{PALETTE[m['state']]['label']}{DOT}{m.get('size_gb', '?')} GB"
        return t + (DOT + "too big" if not m.get("fits", True) else "")

    def set_hover(self, chip_id, now):
        mem = chip_id if isinstance(chip_id, tuple) else None
        self.mem_hover = mem
        if mem:
            pool = next((p for p in self.mem_pools() if p["id"] == mem[0]), None)
            b = next((x for x in (pool or {}).get("buckets", []) if x["key"] == mem[1]), None)
            if mem[1] == "<free>" and pool:
                b = {"name": "Free", "bytes": max(0, pool["total"] - pool["used"]),
                     "note": "room left for models and context"}
            if b and self.toast_until <= now:
                self.hover_id, self.hover_info = None, True
                self.toast_text, self.toast_col = self.mem_text(pool, b), hexc("#CCFFFFFF")
            return
        for c in self.chips.values():
            c.hovering = (c.id == chip_id)
        if chip_id and not chip_id.startswith("<") and chip_id in self.chips:
            if self.toast_until > now:
                return
            self.hover_id, self.hover_info = chip_id, True
            self.toast_text, self.toast_col = self.hover_text(self.chips[chip_id].model), hexc("#CCFFFFFF")
        elif self.hover_info:
            self.hover_info, self.hover_id = False, None

    # ----- animation -----
    def step(self, dt, now):
        for c in self.chips.values():
            c.step(dt, now)
        self.drawer_h = approach(getattr(self, "drawer_h", 0.0), getattr(self, "drawer_target", 0.0)
                                 if (self.groups and self.expanded() is not None) else 0.0, dt, 11)
        self.body_h = approach(getattr(self, "body_h", 40.0), getattr(self, "body_target", 40.0), dt, 11)
        pools = self.mem_pools()
        self.mem_h = approach(self.mem_h, (MEM_ROW * len(pools) + 4) if pools else 0.0, dt, 10)
        for p in pools:
            a = self.mem_anim.setdefault(p["id"], {})
            keys = {b["key"] for b in p["buckets"]}
            for b in p["buckets"]:
                a[b["key"]] = approach(a.get(b["key"], 0.0), float(b["bytes"]), dt, 6)
            for k in list(a):
                if k not in keys:
                    a[k] = approach(a[k], 0.0, dt, 6)
                    if a[k] < 1e6:
                        del a[k]
        exp = self.expanded() if self.groups else None
        for g in self.groups or []:
            gs = self.gstate.setdefault(g["key"], {"open": 0.0, "hover": 0.0, "col": hexc(PALETTE[g["led"]]["mid"]), "ph": 0.0})
            gs["open"] = approach(gs["open"], 1.0 if g["key"] == exp else 0.0, dt, 10)
            hov = self.hover_region and self.hover_region[0] == "ghead" and self.hover_region[1] == g["key"]
            gs["hover"] = approach(gs["hover"], 0.06 if hov else 0.0, dt, 14)
            gs["col"] = approach_c(gs["col"], hexc(PALETTE[g["led"]]["mid"]), dt, 7)
            gs["ph"] += dt / 0.5
        lock_age = now - self.lock_t if self.lock_t and now >= self.lock_t else 99
        if self.any_loading:
            b = self.rev_bucket
            self.pill_phase += dt / (2 * REV_MS[b] / 1000)
            col, self.pill_a = BLUE, pulse(self.pill_phase, 0.95, 0.2)
            spread, offy, border = 20 + 4 * b, 0, hexc("#AA6FB8FF")
        elif lock_age < 1.7:
            self.pill_a = keyframes([(0, 1), (.17, .25), (.34, 1), (.51, .25), (.68, 1), (1.7, .55)], lock_age)
            col = GREEN if lock_age < 1.1 else lerp_c(GREEN, BLACK, (lock_age - 1.1) / 0.6)
            spread, offy = keyframes([(0, 30), (1.1, 30), (1.7, 22)], lock_age), keyframes([(0, 0), (1.1, 0), (1.7, 4)], lock_age)
            border = hexc("#CC7CFFA4") if lock_age < 1.1 else lerp_c(hexc("#CC7CFFA4"), hexc("#40FFFFFF"), (lock_age - 1.1) / 0.6)
        elif self.any_reading:   # [ACTIVITY]
            self.pill_phase += dt / (2 * 0.9)
            col, self.pill_a, spread, offy, border = MINT, pulse(self.pill_phase, 0.75, 0.2), 22, 0, hexc("#993FA0FF")
        else:
            col, spread, offy, border = BLACK, 22, 4, hexc("#40FFFFFF")
            self.pill_a = approach(self.pill_a, 0.55, dt, 5)
        self.pill_col = approach_c(self.pill_col, col, dt, 10)
        self.pill_spread = approach(self.pill_spread, spread, dt, 8)
        self.pill_offy = approach(self.pill_offy, offy, dt, 8)
        self.border_col = approach_c(self.border_col, border, dt, 8)
        showing = self.hover_info or self.toast_until > now
        self.toast_h = approach(self.toast_h, 22.0 if showing and self.toast_text else 0.0, dt, 14)

    # ----- layout + drawing -----
    def brand(self):
        s = self.last
        if s is None:
            return "", hexc("#59FFFFFF"), None
        return {"up": ("", hexc("#73FFFFFF"), None), "stopped": ("OFF", hexc("#FF7A7E"), hexc("#FF7A7E")),
                "unhealthy": ("CRASHED", hexc("#FF7A7E"), hexc("#FF7A7E"))}.get(
            s["server"], ("…", hexc("#FFC94D"), hexc("#FFC94D")))

    def ghead_width(self, cr, g, opened):
        w = 10 + 9 + 7 + self.text.width(cr, g["title"], 11, "bold")
        if g["count"]:
            w += 7 + self.text.width(cr, g["count"], 10, "semibold")
        if not opened:
            n = min(8, len(g["all"])) if g["kind"] != "sillytavern" else 0
            if n:
                w += 8 + n * 7 - 2
        return w + 11          # the activity label sits under the name: it never widens the head

    # ----- layout: rows that never leave the screen -----
    ROW, ROW_GAP, RIGHT_W, DRAWER_ROWS, CLASSIC_ROWS = 30, 4, 69, 5, 4

    def flow(self, cr, chips, x0, x1, y0, max_rows, more_id):
        """Lay chips left to right between x0 and x1, wrapping onto new rows; past max_rows the last
        place becomes a "+N more" chip. Returns (items, rows used)."""
        items, x, row = [], x0, 0
        ws = [c.width(self, cr) for c in chips]
        for i, c in enumerate(chips):
            w = ws[i]
            if x > x0 and x + w > x1:
                row += 1; x = x0
            if row >= max_rows:
                # back up until "+N more" fits on the last row
                left = len(chips) - i
                while True:
                    mw = self.more_width(cr, left)
                    last = [k for k, it in enumerate(items) if it[0] == "chip" and it[4] == y0 + (max_rows - 1) * (self.ROW + self.ROW_GAP)]
                    end = (items[last[-1]][2] + items[last[-1]][3] + 2) if last else x0
                    if end + mw <= x1 or not last:
                        break
                    items.pop(last[-1]); left += 1
                ry = y0 + (max_rows - 1) * (self.ROW + self.ROW_GAP)
                c = self.more_chip(more_id, left)
                items.append(("chip", c.id, end + 1, mw, ry))
                return items, max_rows
            items.append(("chip", c.id, x + 1, w, y0 + row * (self.ROW + self.ROW_GAP)))
            x += w + 2
        return items, (row + 1 if chips else 0)

    def more_width(self, cr, n):
        return 9 + 14 + 8 + self.text.width(cr, f"+{n} more", 12.5, "normal") + 12

    def more_chip(self, more_id, n):
        """A chip that stands for the models that don't fit; clicking it opens the full list."""
        cid = more_id
        m = {"id": cid, "name": f"{n} more models", "short": f"+{n} more", "state": "unknown", "fits": True}
        if more_id.startswith("svc:"):
            m.update(svc=int(more_id.split(":")[1]), mid=None)
        c = self.chips.get(cid)
        if c is None:
            c = self.chips[cid] = Chip(m)
            c.appear = 1.0
        c.model = m
        return c

    def screen_w(self):
        return max(320, getattr(self, "max_w", 0) or 1600)

    def layout(self, cr):
        """Positions inside the pill (origin = pill top-left): (pill width, items, body height).
        Items are (kind, id, x, w, y). Never wider than the screen: models wrap onto new rows."""
        maxw, R = self.screen_w(), self.RIGHT_W
        minw = 380 if self.mem_pools() else 0
        top = 5
        if self.groups is not None:
            exp = self.expanded()
            heads = [(g, self.ghead_width(cr, g, False)) for g in self.groups]
            natural = 6 + sum(w for _, w in heads) + 5 * (len(heads) - 1) + R
            # the drawer: the open server's models
            dkey = exp if exp is not None else getattr(self, "drawer_last", None)
            dg = next((g for g in self.groups if g["key"] == dkey), None)
            dchips = [self.chips[m["id"]] for m in (dg["visible"] if dg else []) if m["id"] in self.chips and not m["id"].endswith("+more")]
            dnat = 12 + 16 + sum(c.width(self, cr) + 2 for c in dchips)
            pw = min(maxw, max(natural, minw, dnat if exp is not None else 0))
            items, x, row = [], 6, 0
            for gi, (g, w) in enumerate(heads):
                if x > 6 and x + w > pw - R:
                    row += 1; x = 6
                items.append(("ghead", g["key"], x, w, top + row * (self.ROW + self.ROW_GAP)))
                x += w + 5
            heads_bottom = top + (row + 1) * self.ROW + row * self.ROW_GAP
            body = heads_bottom + 5
            if dg is not None and dchips:
                self.drawer_last = dg["key"]
                dy = heads_bottom + 6
                chips, rows = self.flow(cr, dchips, 6 + 8, pw - 6 - 8, dy + 4, self.DRAWER_ROWS, f"svc:{dg['svc']}:+more" if dg["svc"] is not None else "<more>")
                full_h = rows * self.ROW + (rows - 1) * self.ROW_GAP + 8
                self.drawer_target = full_h
                dh = getattr(self, "drawer_h", 0.0)
                if dh > 0.5:
                    head = next(it for it in items if it[1] == dg["key"])
                    items.append(("drawer", dg["key"], 6, pw - 12, dy, dh, head[2] + head[3] / 2))
                    items.append(("clip", None, 6, pw - 12, dy, dh))
                    items.extend(chips)
                    items.append(("unclip", None, 0, 0, 0))
                    body = dy + dh + 5
            else:
                self.drawer_target = 0.0
            items.append(("div", None, pw - R + 4, 1, top))
            items.append(("power", None, pw - R + 9, 30, top))
            items.append(("collapse", None, pw - R + 40, 24, top))
            return pw, items, body
        # one server: brand, then its models (wrapping when there are many)
        items, x = [], 6
        badge, bcol, badge_col = self.brand()
        bw = 10 + self.text.width(cr, self.label(), 10.5, "bold") + (5 + self.text.width(cr, badge, 10, "semibold") if badge else 0) + 8
        items.append(("brand", None, x, bw, top)); x += bw
        items.append(("div", None, x + 2, 1, top)); x += 9
        chips = [c for c in self.chips.values() if c.id != "<more>"]
        natural = x + sum(c.width(self, cr) + 2 for c in chips) + R
        pw = min(maxw, max(natural, minw))
        placed, rows = self.flow(cr, chips, x, pw - R, top, self.CLASSIC_ROWS, "<more>")
        items.extend(placed)
        items.append(("div", None, pw - R + 4, 1, top))
        items.append(("power", None, pw - R + 9, 30, top))
        items.append(("collapse", None, pw - R + 40, 24, top))
        rows = max(1, rows)
        return pw, items, top + rows * self.ROW + (rows - 1) * self.ROW_GAP + 5

    def measure(self):
        import cairo
        cr = cairo.Context(cairo.ImageSurface(cairo.FORMAT_ARGB32, 4, 4))
        if self.mode == "collapsed":
            return TAB_W + M, TAB_H + 2 * M, None
        pw, items, body = self.layout(cr)
        self.body_target = body
        bh = max(body, getattr(self, "body_h", body))
        return int(pw + 2 * M), int(bh + self.mem_h + self.toast_h + 2 * M), (pw, items)

    def draw(self, cr, now):
        import cairo
        cr.set_operator(cairo.OPERATOR_SOURCE); cr.set_source_rgba(0, 0, 0, 0); cr.paint()
        cr.set_operator(cairo.OPERATOR_OVER)
        self.regions = []
        cr.push_group()
        if self.mode == "collapsed":
            self.draw_tab(cr, M, M)
        else:
            self.draw_pill(cr, now)
        cr.pop_group_to_source()
        cr.paint_with_alpha(self.win_alpha)

    def draw_pill(self, cr, now):
        import cairo
        pw, items, body = self.layout(cr)
        body = getattr(self, "body_h", body)
        ph = body + self.mem_h + self.toast_h
        x0, y0 = M, M
        cr.push_group()
        # glow / shadow
        n = 12
        for i in range(n):
            g = 1 + i * self.pill_spread / n
            a = self.pill_a * 0.17 * (1 - i / n) ** 1.6
            cr.set_source_rgba(self.pill_col[0], self.pill_col[1], self.pill_col[2], a)
            rounded(cr, x0 - g, y0 - g + self.pill_offy, pw + 2 * g, ph + 2 * g, 20 + g)
            cr.fill()
        # body
        grad = cairo.LinearGradient(0, y0, 0, y0 + ph)
        grad.add_color_stop_rgba(0, *hexc("#F2232429")); grad.add_color_stop_rgba(1, *hexc("#F2121316"))
        rounded(cr, x0, y0, pw, ph, 20); cr.set_source(grad); cr.fill()
        bg = cairo.LinearGradient(0, y0, 0, y0 + ph)
        bg.add_color_stop_rgba(0, *self.border_col); bg.add_color_stop_rgba(1, *hexc("#10FFFFFF"))
        rounded(cr, x0 + 0.5, y0 + 0.5, pw - 1, ph - 1, 19.5); cr.set_source(bg); cr.set_line_width(1); cr.stroke()
        cr.save(); cr.rectangle(x0, y0, pw, body); cr.clip()      # rows grow / shrink smoothly
        clip = None
        for it in items:
            kind, cid, ix, iw, iy = it[:5]
            x, y = x0 + ix, y0 + iy
            cy = y + 15
            if kind == "brand":
                badge, bcol, badge_col = self.brand()
                self.text.draw(cr, self.label(), x + 10, cy, 10.5, "bold", bcol)
                if badge:
                    self.text.draw(cr, badge, x + 15 + self.text.width(cr, self.label(), 10.5, "bold"), cy, 10, "semibold", badge_col)
                self.regions.append(("brand", None, x, y0, iw, 40))
            elif kind == "div":
                cr.set_source_rgba(1, 1, 1, 0.12); cr.rectangle(x, y + 3, 1, 24); cr.fill()
            elif kind == "drawer":
                self.draw_drawer(cr, cid, x, y, iw, it[5], x0 + it[6])
            elif kind == "clip":
                cr.save(); cr.rectangle(x, y, iw, it[5]); cr.clip(); clip = (y, y + it[5])
            elif kind == "unclip":
                cr.restore(); clip = None
            elif kind == "ghead":
                self.draw_ghead(cr, cid, x, y, iw, now)
                self.regions.append(("ghead", cid, x, y, iw, 30))
            elif kind == "chip":
                self.draw_chip(cr, self.chips[cid], x, y, iw, now)
                if (clip is None or y + 15 < clip[1]) and y + 15 < y0 + body:
                    self.regions.append(("chip", cid, x, y, iw, 30))
            elif kind == "power":
                self.draw_power(cr, x, y)
                self.regions.append(("power", None, x, y, 30, 30))
            elif kind == "collapse":
                self.draw_chevron(cr, x, y, 24, 30, right=True)
                self.regions.append(("collapse", None, x, y, 24, 30))
        cr.restore()
        if self.mem_h > 1:
            self.draw_memory(cr, x0, y0 + body - 3, pw, now)
        ty = y0 + body - 2 + self.mem_h
        if self.toast_h > 1:
            cr.save(); cr.rectangle(x0, ty, pw, self.toast_h + 2); cr.clip()
            col = self.toast_col
            alpha = min(1, self.toast_h / 22)
            t = self.text.fit(cr, self.toast_text, 11.5, "normal", pw - 24)
            tw = self.text.width(cr, t, 11.5, "normal")
            self.text.draw(cr, t, x0 + (pw - tw) / 2, ty + self.toast_h / 2, 11.5, "normal", (col[0], col[1], col[2], col[3] * alpha))
            cr.restore()
        cr.pop_group_to_source()
        cr.paint_with_alpha(self.pill_alpha)

    def draw_drawer(self, cr, key, x, y, w, h, notch_x):
        """The open server's drawer: a panel edged in that server's colour, with a notch pointing at it."""
        import cairo
        gs = self.gstate.get(key) or {"open": 1.0, "col": (1, 1, 1, 1)}
        col, k = gs["col"], max(0.0, min(1.0, h / max(1.0, getattr(self, "drawer_target", h) or h)))
        cr.save()
        rounded(cr, x, y, w, h, 14)
        g = cairo.LinearGradient(0, y, 0, y + h)
        g.add_color_stop_rgba(0, 1, 1, 1, 0.045 * k); g.add_color_stop_rgba(1, 1, 1, 1, 0.015 * k)
        cr.set_source(g); cr.fill()
        # edge: brightest near the notch, fading away from it
        rounded(cr, x + 0.5, y + 0.5, w - 1, h - 1, 13.5)
        lg = cairo.LinearGradient(x, 0, x + w, 0)
        f = max(0.0, min(1.0, (notch_x - x) / max(1.0, w)))
        lg.add_color_stop_rgba(0, col[0], col[1], col[2], 0.16 * k)
        lg.add_color_stop_rgba(f, col[0], col[1], col[2], 0.55 * k)
        lg.add_color_stop_rgba(1, col[0], col[1], col[2], 0.12 * k)
        cr.set_source(lg); cr.set_line_width(1); cr.stroke()
        # notch
        cr.move_to(notch_x - 6, y + 0.5); cr.line_to(notch_x, y - 5); cr.line_to(notch_x + 6, y + 0.5)
        cr.set_source_rgba(0.16, 0.165, 0.185, 0.98 * k); cr.fill_preserve()
        cr.set_source_rgba(col[0], col[1], col[2], 0.55 * k); cr.set_line_width(1); cr.stroke()
        cr.restore()

    def draw_memory(self, cr, x0, y0, pw, now):
        """The memory gauge: one bar per memory pool, every piece of it, out of the machine's real total."""
        import cairo
        pools = self.mem_pools()
        if not pools:
            return
        cr.save(); cr.rectangle(x0, y0, pw, self.mem_h + 2); cr.clip()
        fade = min(1.0, self.mem_h / (MEM_ROW * len(pools) + 4))
        cr.set_source_rgba(1, 1, 1, 0.06 * fade); cr.rectangle(x0 + 14, y0, pw - 28, 1); cr.fill()
        # the MSMS logo: letters as little memory gauges, pulled tight so they interlock. The first "MS" is full of
        # the ready green, the second "MS" half full of the revving blue; each letter cuts a thin gap (the pill's
        # colour) into the one it overlaps
        LOGO = (("M", "#5BE584", "#1E9E4A", 1.0), ("S", "#5BE584", "#1E9E4A", 1.0),
                ("M", "#6CB8FF", "#0A6CDB", 0.55), ("S", "#6CB8FF", "#0A6CDB", 0.55))
        LPX, LTRACK = 13, -0.10 * 13
        logow = sum(self.text.width(cr, l[0], LPX, "black") for l in LOGO) + LTRACK * (len(LOGO) - 1)
        labw = max([logow] + [self.text.width(cr, self.mem_label(p), 9, "bold") for p in pools[1:]])
        rtexts = [f"{p['used'] / GB_:.1f} / {p['total'] / GB_:.0f} GB" for p in pools]
        rw = max(self.text.width(cr, t, 10, "semibold") for t in rtexts)
        for pi, p in enumerate(pools):
            cy = y0 + 4 + MEM_ROW * pi + MEM_ROW / 2
            if pi == 0:
                lx_ = x0 + 16
                for ch, c1, c2, lvl in LOGO:
                    cr.new_path(); self.text.path(cr, ch, lx_, cy, LPX, "black")
                    x1, y1, x2, y2 = cr.path_extents()
                    cr.set_source_rgba(0.09, 0.094, 0.106, fade); cr.set_line_width(0.06 * LPX * 2)
                    cr.set_line_join(cairo.LINE_JOIN_ROUND); cr.stroke_preserve()          # the gap into the letter before
                    a1, a2 = hexc(c1), hexc(c2)
                    g = cairo.LinearGradient(0, y1, 0, y2)
                    if lvl < 1:
                        cut = 1 - lvl
                        g.add_color_stop_rgba(0, 1, 1, 1, 0.18 * fade); g.add_color_stop_rgba(cut, 1, 1, 1, 0.18 * fade)
                        g.add_color_stop_rgba(cut, 1, 1, 1, 0.85 * fade); g.add_color_stop_rgba(cut + 0.07, 1, 1, 1, 0.85 * fade)
                        g.add_color_stop_rgba(cut + 0.07, a1[0], a1[1], a1[2], fade)
                    else:
                        g.add_color_stop_rgba(0, a1[0], a1[1], a1[2], fade)
                    g.add_color_stop_rgba(1, a2[0], a2[1], a2[2], fade)
                    cr.set_source(g); cr.fill_preserve()
                    cr.set_line_width(0.75); cr.stroke()     # a touch heavier: Linux fonts rarely have a Black weight
                    lx_ += self.text.width(cr, ch, LPX, "black") + LTRACK
            else:
                self.text.draw(cr, self.mem_label(p), x0 + 16, cy, 9, "bold", (1, 1, 1, 0.42 * fade))
            bx, bw, bh = x0 + 16 + labw + 10, pw - 32 - labw - 10 - rw - 10, 14
            by = cy - bh / 2
            frac = p["used"] / p["total"]
            pc = (1, 1, 1, 0.42)      # same colour as the MEMORY label at any fill: no red/amber
            self.text.draw(cr, rtexts[pi], x0 + pw - 16 - rw, cy, 10, "semibold", (pc[0], pc[1], pc[2], pc[3] * fade))
            rounded(cr, bx, by, bw, bh, bh / 2); cr.set_source_rgba(1, 1, 1, 0.07 * fade); cr.fill()
            self.regions.append(("membar", p["id"], bx, cy - MEM_ROW / 2, bw, MEM_ROW))
            cr.save(); rounded(cr, bx, by, bw, bh, bh / 2); cr.clip()
            anim = self.mem_anim.get(p["id"], {})
            x = bx
            hov = self.mem_hover if self.mem_hover and self.mem_hover[0] == p["id"] else None
            for b in p["buckets"]:
                w = bw * anim.get(b["key"], 0.0) / p["total"]
                if w < 0.6:
                    continue
                col = self.mem_color(b)
                lit = 1.0 if not hov or hov[1] == b["key"] else 0.45
                g = cairo.LinearGradient(0, by, 0, by + bh)
                g.add_color_stop_rgba(0, min(1, col[0] * 1.15 + 0.08), min(1, col[1] * 1.15 + 0.08), min(1, col[2] * 1.15 + 0.08), 0.95 * lit * fade)
                g.add_color_stop_rgba(1, col[0] * 0.78, col[1] * 0.78, col[2] * 0.78, 0.95 * lit * fade)
                cr.rectangle(x, by, max(0.6, w - 1), bh); cr.set_source(g); cr.fill()
                if b["kind"] in ("context", "cache"):    # stripes: memory that grows and shrinks
                    cr.save(); cr.rectangle(x, by, max(0.6, w - 1), bh); cr.clip()
                    cr.set_source_rgba(1, 1, 1, (0.28 if b["kind"] == "context" else 0.18) * lit * fade); cr.set_line_width(1.6)
                    off = (now * 6) % 6 if b["kind"] == "context" else 0
                    sx = x - bh + off - 6
                    while sx < x + w:
                        cr.move_to(sx, by + bh); cr.line_to(sx + bh, by); sx += 6
                    cr.stroke(); cr.restore()
                word = self.mem_word(b)       # one word inside the piece, cut short with "…" when narrow
                if word and w - 1 >= 14:            # full size, cut short ("CONTE…") to fit the piece
                    px = 8.5
                    word = self.text.fit(cr, word, px, "bold", w - 7)
                    tw = self.text.width(cr, word, px, "bold")
                    tc = (0, 0, 0, lit * fade)            # every word inside the bar is black
                    self.text.draw(cr, word, x + (w - 1) / 2 - tw / 2, cy, px, "bold", tc)
                self.regions.append(("memseg", (p["id"], b["key"]), x, cy - MEM_ROW / 2, w, MEM_ROW))
                x += w
            free_w = bx + bw - x
            if free_w > 2:
                self.regions.append(("memseg", (p["id"], "<free>"), x, cy - MEM_ROW / 2, free_w, MEM_ROW))
                if free_w >= 14:
                    fw_ = self.text.fit(cr, self.mem_label(p) if pi == 0 else MEM_WORD["free"], 8.5, "bold", free_w - 7)
                    tw = self.text.width(cr, fw_, 8.5, "bold")
                    self.text.draw(cr, fw_, x + free_w / 2 - tw / 2, cy, 8.5, "bold", (1, 1, 1, 0.35 * fade))
            cr.restore()
            rounded(cr, bx + 0.5, by + 0.5, bw - 1, bh - 1, bh / 2 - 0.5); cr.set_source_rgba(1, 1, 1, 0.08 * fade)
            cr.set_line_width(1); cr.stroke()
            if False:          # (no red pulse when nearly full)
                k = 0.5 + 0.5 * math.sin(now * 5)
                rg = cairo.RadialGradient(x, cy, 0, x, cy, 12)
                rg.add_color_stop_rgba(0, 1, 0.3, 0.32, 0.55 * k * fade); rg.add_color_stop_rgba(1, 1, 0.3, 0.32, 0)
                cr.set_source(rg); cr.arc(x, cy, 12, 0, 2 * math.pi); cr.fill()
        cr.restore()

    def draw_ghead(self, cr, key, x, y, w, now):
        """One server's segment: status orb, name, in-memory/installed count, a dot per model (when folded)."""
        import cairo
        g = next(x_ for x_ in self.groups if x_["key"] == key)
        gs = self.gstate.get(key) or {"open": 0.0, "hover": 0.0, "col": hexc(PALETTE[g["led"]]["mid"]), "ph": 0.0}
        h, op, col = 30, gs["open"], gs["col"]
        # capsule: quiet when folded; the open one lifts and takes the server's colour
        rounded(cr, x, y, w, h, 15)
        bgc = cairo.LinearGradient(0, y, 0, y + h)
        bgc.add_color_stop_rgba(0, 1, 1, 1, 0.045 + 0.04 * op + gs["hover"]); bgc.add_color_stop_rgba(1, 1, 1, 1, 0.02 + 0.02 * op + gs["hover"])
        cr.set_source(bgc); cr.fill()
        if op > 0.02:
            rounded(cr, x + 0.5, y + 0.5, w - 1, h - 1, 14.5)
            cr.set_source_rgba(col[0], col[1], col[2], 0.6 * op); cr.set_line_width(1); cr.stroke()
        cr.save(); cr.rectangle(x, y, w, h); cr.clip()
        # status orb with halo (pulses while loading)
        ox, oy = x + 10 + 4.5, y + h / 2
        p = PALETTE[g["led"]]
        k = 0.5 + 0.5 * math.sin(gs["ph"] * math.pi) if g["led"] == "loading" else 1.0
        glow = {"live": 0.55, "loading": 0.6, "idle": 0.35, "dead": 0.0}.get(g["led"], 0.0) * k
        if glow > 0.01:
            rg = cairo.RadialGradient(ox, oy, 0, ox, oy, 11)
            rg.add_color_stop_rgba(0, col[0], col[1], col[2], glow)
            rg.add_color_stop_rgba(1, col[0], col[1], col[2], 0)
            cr.set_source(rg); cr.arc(ox, oy, 11, 0, 2 * math.pi); cr.fill()
        orb = cairo.RadialGradient(ox - 1.4, oy - 1.6, 0.3, ox, oy, 4.6)
        hi, lo = hexc(p["hi"]), hexc(p["lo"])
        orb.add_color_stop_rgba(0, hi[0], hi[1], hi[2], 0.4 + 0.6 * k)
        orb.add_color_stop_rgba(0.55, col[0], col[1], col[2], 0.4 + 0.6 * k)
        orb.add_color_stop_rgba(1, lo[0], lo[1], lo[2], 1)
        cr.set_source(orb); cr.arc(ox, oy, 4.5, 0, 2 * math.pi); cr.fill()
        # name + count
        tx = x + 10 + 9 + 7
        name_x = tx
        ny = oy - 4.5 if g["act_text"] else oy
        self.text.draw(cr, g["title"], tx, ny, 11, "bold", (1, 1, 1, 0.92 if g["up"] else 0.5))
        tx += self.text.width(cr, g["title"], 11, "bold")
        if g["count"]:
            tx += 7
            cc = hexc(g["count_col"])
            self.text.draw(cr, g["count"], tx, oy, 10, "semibold", (cc[0], cc[1], cc[2], 0.9))
            tx += self.text.width(cr, g["count"], 10, "semibold")
        # folded: one dot per model, then what it's doing
        if True:
            fa = 1.0
            n = min(8, len(g["all"])) if g["kind"] != "sillytavern" else 0
            if n:
                tx += 8
                for m in g["all"][:n]:
                    dc = hexc(PALETTE.get(m["state"], PALETTE["unknown"])["mid"])
                    a = 0.95 if m["state"] in ("live", "loading") else 0.55
                    cr.set_source_rgba(dc[0], dc[1], dc[2], a * fa); cr.arc(tx + 2.5, oy, 2.5, 0, 2 * math.pi); cr.fill()
                    tx += 7
                tx -= 2
            if g["act_text"]:      # right below the name, never wider than it
                ac = MINT if g["act_text"].endswith("%") or g["act_text"] == "busy" else hexc("#9DFFB8")
                at = self.text.fit(cr, g["act_text"], 8.5, "bold", self.text.width(cr, g["title"], 11, "bold"))
                self.text.draw(cr, at, name_x, oy + 7, 8.5, "bold", (ac[0], ac[1], ac[2], 0.95 * fa))
        cr.restore()

    def draw_chip(self, cr, c, x, y, w, now):
        import cairo
        h = 30
        if c.shake_t is not None:
            age = now - c.shake_t
            if age < 0.33:
                x += keyframes([(0, 0), (.055, -6), (.11, 6), (.165, -4), (.22, 4), (.275, -2), (.33, 0)], age)
            else:
                c.shake_t = None
        cr.save()
        cr.push_group()
        if c.hover > 0.002:
            rounded(cr, x, y, w, h, 15); cr.set_source_rgba(1, 1, 1, c.hover); cr.fill()
        if c.sweep_alpha > 0.01:   # [ACTIVITY] light sweeping across while the prompt is read
            cr.save(); rounded(cr, x, y, w, h, 15); cr.clip()
            pos = x - w + (c.sweep_t % 1.0) * 2 * w
            lg = cairo.LinearGradient(pos, 0, pos + w, 0)
            lg.add_color_stop_rgba(0.3, MINT[0], MINT[1], MINT[2], 0)
            lg.add_color_stop_rgba(0.5, MINT[0], MINT[1], MINT[2], 0.22 * c.sweep_alpha)
            lg.add_color_stop_rgba(0.7, MINT[0], MINT[1], MINT[2], 0)
            cr.set_source(lg); cr.paint(); cr.restore()
        lx, ly = x + 9 + 7, y + h / 2
        # glow halo (with a burst on lock-in)
        burst = keyframes([(0, 0), (.15, 1), (.7, 0)], now - c.lock_t) if c.lock_t and now - c.lock_t < 0.7 else 0
        gr = 7 + 9 * (1 + 0.9 * burst)
        revving = c.state == "loading" or c.act == "reading"
        if c.glow_amt > 0.01:
            gcol = BLUE if revving else c.glow      # revving glows blue, never green
            rg = cairo.RadialGradient(lx, ly, 2, lx, ly, gr)
            ga = min(1, c.glow_amt * (1 + burst)) * 0.75
            rg.add_color_stop_rgba(0, gcol[0], gcol[1], gcol[2], ga)
            rg.add_color_stop_rgba(1, gcol[0], gcol[1], gcol[2], 0)
            cr.set_source(rg); cr.arc(lx, ly, gr, 0, 2 * math.pi); cr.fill()
        # fill gauge: loading / reading the prompt -> an empty circle filling with blue from the bottom (0%) to the top (100%)
        fill = None
        if c.state == "loading":
            fill = float(c.model.get("progress") or 0)
        elif c.act == "reading":
            fill = max(0.06, float(c.act_prog or 0))
        if fill is not None:
            fill = max(0.0, min(1.0, fill))
            cr.arc(lx, ly, 7, 0, 2 * math.pi); cr.set_source_rgba(0.08, 0.11, 0.16, 1); cr.fill()
            cr.save(); cr.rectangle(lx - 7, ly + 7 - 14 * fill, 14, 14 * fill); cr.clip()
            fg = cairo.LinearGradient(0, ly - 7, 0, ly + 7)
            fg.add_color_stop_rgba(0, 0.55, 0.8, 1, 1); fg.add_color_stop_rgba(1, 0.12, 0.44, 0.88, 1)
            cr.arc(lx, ly, 7, 0, 2 * math.pi); cr.set_source(fg); cr.fill(); cr.restore()
            cr.arc(lx, ly, 6.6, 0, 2 * math.pi); cr.set_source_rgba(0.25, 0.63, 1, 0.8); cr.set_line_width(1); cr.stroke()
        # glass bulb
        rg = cairo.RadialGradient(lx - 1.7, ly - 2.5, 0, lx - 0.7, ly - 1.1, 8.7)
        a = c.led_alpha
        rg.add_color_stop_rgba(0, c.hi[0], c.hi[1], c.hi[2], a)
        rg.add_color_stop_rgba(0.5, c.mid[0], c.mid[1], c.mid[2], a)
        rg.add_color_stop_rgba(1, c.lo[0], c.lo[1], c.lo[2], a)
        if fill is None:
            cr.set_source(rg); cr.arc(lx, ly, 7, 0, 2 * math.pi); cr.fill_preserve()
            cr.set_source_rgba(0, 0, 0, 0.4 * a); cr.set_line_width(0.8); cr.stroke()
        cr.save(); cr.translate(lx - 0.8, ly - 3.6); cr.scale(2.5, 1.5)
        cr.arc(0, 0, 1, 0, 2 * math.pi); cr.restore()
        cr.set_source_rgba(1, 1, 1, 0.65 * a); cr.fill()
        # name, lock, activity label
        tx = x + 9 + 14 + 8
        weight = "semibold" if c.state == "live" else "normal"
        if c.state == "loading":
            col = (0.75, 0.88, 1, 1)
        else:
            col = (1, 1, 1, c.bright)
        ny = ly - 5 if c.act_text else ly      # with a status line, the name moves up and the status sits right below it
        self.text.draw(cr, c.label(), tx, ny, 12.5, weight, col)
        tx += self.text.width(cr, c.label(), 12.5, weight)
        if not c.model.get("fits", True):
            tx += 6
            cr.set_source_rgba(1, 1, 1, 0.45); cr.set_line_width(1.2)
            cr.new_path(); cr.arc(tx + 4.5, ly - 1.2, 2.4, math.pi, 0); cr.stroke()
            cr.new_path(); rounded(cr, tx + 1, ly - 1.2, 7, 5.6, 1.2); cr.fill()
            tx += 9
        if c.act_text:            # right below the name, never wider than it
            acol = MINT if c.act == "reading" else hexc("#9DFFB8")
            nw = self.text.width(cr, c.label(), 12.5, "semibold")
            at = c.act_text
            if self.text.width(cr, at, 9, "bold") > nw and at.endswith("%"):
                at = at.split()[-1]                 # "Reading 64%" doesn't fit: just "64%"
            self.text.draw(cr, self.text.fit(cr, at, 9, "bold", nw), x + 9 + 14 + 8, ly + 7, 9, "bold", acol)
        # progress bar (blue: loading, mint: reading)
        if c.bar_alpha > 0.01:
            bx, bw = x + 22, (w - 22 - 12) * max(0.0, min(1.0, c.bar))
            col = c.bar_col
            cr.set_source_rgba(col[0], col[1], col[2], 0.25 * c.bar_alpha)
            rounded(cr, bx - 1, y + h - 1, bw + 2, 4, 2); cr.fill()
            cr.set_source_rgba(col[0], col[1], col[2], c.bar_alpha)
            rounded(cr, bx, y + h, bw, 2, 1); cr.fill()
        cr.pop_group_to_source()
        cr.paint_with_alpha(c.appear)
        cr.restore()

    def draw_power(self, cr, x, y):
        hov = self.hover_region and self.hover_region[0] == "power"
        if hov:
            cr.set_source_rgba(1, 1, 1, 0.12); cr.arc(x + 15, y + 15, 15, 0, 2 * math.pi); cr.fill()
        cr.set_source_rgba(1, 1, 1, 0.72); cr.set_line_width(1.6)
        cr.arc(x + 15, y + 15.8, 5.6, -math.pi / 2 + 0.75, 1.5 * math.pi - 0.75); cr.stroke()
        cr.move_to(x + 15, y + 8.6); cr.line_to(x + 15, y + 14.6); cr.stroke()
        if self.update_available():     # small green dot: an update is waiting in the power menu
            cr.set_source_rgba(0.49, 1.0, 0.64, 1.0); cr.arc(x + 23, y + 7.5, 3.5, 0, 2 * math.pi); cr.fill()

    def server_behind(self):
        """The helper on the model machine is older than GitHub (helpers before 1.11.0 can't self-update)."""
        hv = (self.last or {}).get("helper_version")
        return bool(self.latest and hv) and vtuple(self.latest) > vtuple(hv)

    def update_available(self):
        return bool(self.latest) and (vtuple(self.latest) > vtuple(VERSION) or self.server_behind())

    def draw_chevron(self, cr, x, y, w, h, right=True, alpha=0.55):
        hov = self.hover_region and self.hover_region[0] in ("collapse", "tab")
        if hov and right:
            rounded(cr, x, y, w, h, 12); cr.set_source_rgba(1, 1, 1, 0.12); cr.fill()
        cx, cy, d = x + w / 2 + (0 if right else (-3 if hov else 0)), y + h / 2, 3.2
        cr.set_source_rgba(1, 1, 1, 1.0 if hov else (alpha if right else 0.8)); cr.set_line_width(1.6)
        cr.set_line_cap(1); cr.set_line_join(1)
        if right:
            cr.move_to(cx - d / 2, cy - d); cr.line_to(cx + d / 2, cy); cr.line_to(cx - d / 2, cy + d)
        else:
            cr.move_to(cx + d / 2, cy - d); cr.line_to(cx - d / 2, cy); cr.line_to(cx + d / 2, cy + d)
        cr.stroke()

    def draw_tab(self, cr, x, y):
        import cairo
        for i in range(8):
            g = 1 + i * 1.8
            cr.set_source_rgba(0, 0, 0, 0.12 * (1 - i / 8) ** 1.6)
            rounded(cr, x - g, y - g + 2, TAB_W + 2 * g + 20, TAB_H + 2 * g, 14 + g, right=False); cr.fill()
        grad = cairo.LinearGradient(0, y, 0, y + TAB_H)
        grad.add_color_stop_rgba(0, *hexc("#F2232429")); grad.add_color_stop_rgba(1, *hexc("#F2121316"))
        rounded(cr, x, y, TAB_W, TAB_H, 14, right=False); cr.set_source(grad); cr.fill()
        rounded(cr, x + 0.5, y + 0.5, TAB_W, TAB_H - 1, 13.5, right=False)
        cr.set_source_rgba(1, 1, 1, 0.18); cr.set_line_width(1); cr.stroke()
        self.draw_chevron(cr, x, y, TAB_W, TAB_H, right=False)
        self.regions.append(("tab", None, x, y, TAB_W, TAB_H))

    def hit(self, x, y):
        for r in reversed(self.regions):
            if r[2] <= x <= r[2] + r[4] and r[3] <= y <= r[3] + r[5]:
                return r
        return None


# ---------- is Hermes running? ----------
def hermes_running(include_gateway=False, root="/proc"):
    """True while a Hermes CLI / app process runs. The always-on `gateway run` and its children
    count only when include_gateway is set."""
    procs = {}
    for pid in os.listdir(root):
        if not pid.isdigit():
            continue
        try:
            with open(f"{root}/{pid}/cmdline", "rb") as f:
                argv = [a.decode(errors="ignore") for a in f.read().split(b"\0") if a]
            with open(f"{root}/{pid}/stat") as f:
                ppid = int(f.read().rsplit(")", 1)[1].split()[1])
        except Exception:
            continue
        if argv:
            procs[int(pid)] = (ppid, argv)
    skip = {os.getpid()}
    if not include_gateway:
        skip |= {p for p, (pp, a) in procs.items() if re.search(r"gateway\s+run", " ".join(a))}
        grew = True
        while grew:
            grew = False
            for p, (pp, a) in procs.items():
                if p not in skip and pp in skip:
                    skip.add(p); grew = True
    for p, (pp, argv) in procs.items():
        if p in skip:
            continue
        cmd, b0 = " ".join(argv), os.path.basename(argv[0]).lower()
        if "hmms.py" in cmd:
            continue
        if b0.startswith("hermes"):
            return True
        if b0.startswith("python") and ("hermes_cli" in cmd or any(os.path.basename(a).lower() == "hermes" for a in argv[1:3])):
            return True
    return False


# ---------- GTK shell: window, input, menus, networking ----------
CSS = b"""
menu.ms, .ms menu { background-color: rgba(30,31,36,0.97); border: 1px solid rgba(255,255,255,0.12);
                    border-radius: 12px; padding: 6px; }
menu.ms menuitem { padding: 6px 14px; border-radius: 8px; color: rgba(255,255,255,0.9); min-height: 0; }
menu.ms menuitem:hover { background-color: rgba(255,255,255,0.10); }
menu.ms menuitem.header:hover { background-color: transparent; }
menu.ms menuitem:disabled label { color: rgba(255,255,255,0.45); }
menu.ms separator { background-color: rgba(255,255,255,0.10); margin: 4px 6px; min-height: 1px; }
menu.ms check { margin-right: 8px; }
"""

class Shell:
    def __init__(self):
        os.environ.setdefault("GDK_BACKEND", "x11")    # XWayland: lets the pill stay on top and place itself
        import gi
        gi.require_version("Gtk", "3.0"); gi.require_version("Gdk", "3.0")
        from gi.repository import Gtk, Gdk, GLib
        self.Gtk, self.Gdk, self.GLib = Gtk, Gdk, GLib
        self.w = Widget()
        global BASE
        srv = servers_of(self.w.cfg)
        BASE = (os.environ.get("HMMS_URL") if SLOT == 0 else None) or (srv[SLOT]["url"] if SLOT < len(srv) else DEFAULT_BASE)
        BASE = BASE.rstrip("/")
        # the helper is on your LAN / Tailscale: never send it through an internet proxy set in http_proxy
        h = urllib.parse.urlsplit(BASE).hostname
        if h:
            np = ",".join(x for x in (os.environ.get("no_proxy") or os.environ.get("NO_PROXY") or "", h) if x)
            os.environ["no_proxy"] = os.environ["NO_PROXY"] = np
        self.follow = bool(self.w.cfg.get("follow_hermes"))
        self.visible = not self.follow
        self.fade = None
        prov = Gtk.CssProvider(); prov.load_from_data(CSS)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

        win = self.win = Gtk.Window(type=Gtk.WindowType.TOPLEVEL)
        win.set_title("MSMS"); win.set_decorated(False); win.set_app_paintable(True)
        win.set_keep_above(True); win.set_skip_taskbar_hint(True); win.set_skip_pager_hint(True)
        # DOCK keeps it above everything and lets it slide past the screen edge; HMMS_HINT=utility if your desktop misbehaves
        hint = Gdk.WindowTypeHint.UTILITY if os.environ.get("HMMS_HINT") == "utility" else Gdk.WindowTypeHint.DOCK
        win.set_type_hint(hint); win.set_resizable(False); win.stick()
        screen = win.get_screen()
        visual = screen.get_rgba_visual()
        if visual is not None and screen.is_composited():
            win.set_visual(visual)
        area = self.area = Gtk.DrawingArea()
        area.add_events(Gdk.EventMask.POINTER_MOTION_MASK | Gdk.EventMask.BUTTON_PRESS_MASK |
                        Gdk.EventMask.BUTTON_RELEASE_MASK | Gdk.EventMask.LEAVE_NOTIFY_MASK)
        area.connect("draw", self.on_draw)
        area.connect("motion-notify-event", self.on_motion)
        area.connect("leave-notify-event", self.on_leave)
        area.connect("button-press-event", self.on_press)
        area.connect("button-release-event", self.on_release)
        win.connect("configure-event", self.on_configure)
        win.connect("destroy", self.quit)
        win.add(area)

        self.pos = None
        self.slide = None
        self.dragging = False
        self.drag = None        # (pointer x, pointer y, window x, window y) at the press; we move the window ourselves
        self.last_t = time.time()
        W, H, _ = self.w.measure()
        win.set_default_size(W, H); win.resize(W, H)
        self.place(initial=True)
        self.running = True
        if self.visible:
            win.show_all()
        else:
            self.w.win_alpha = 0.0
            threading.Thread(target=self.hermes_loop, daemon=True).start()
        threading.Thread(target=self.poll_loop, daemon=True).start()
        self.upd_next, self.upd_checked = 0, 0
        threading.Thread(target=self.update_loop, daemon=True).start()
        GLib.timeout_add(16, self.tick)

    # ----- geometry -----
    def workarea(self):
        d = self.Gdk.Display.get_default()
        mon = d.get_primary_monitor() or d.get_monitor(0)
        r = mon.get_workarea()
        return r.x, r.y, r.width, r.height

    def dock_x(self):
        x, y, w, h = self.workarea()
        return x + w - (TAB_W + M)

    def home(self, W):
        x, y, w, h = self.workarea()
        hx = self.w.cfg["x"] if self.w.cfg.get("x") is not None else x + (w - W) / 2
        hy = self.w.cfg["y"] if self.w.cfg.get("y") is not None else y - M + 4 + self.stack_offset()   # stacked, one per server
        return hx, hy

    # several pills stack below each other: each one says how tall it is, the ones below make room
    def stack_offset(self):
        now = time.time()
        if SLOT == 0:
            return 0
        if now - getattr(self, "_stack_t", 0) > 1.0:
            self._stack_t, off = now, 0
            for i in range(SLOT):
                try:
                    with open(os.path.join(CFG_DIR, f"height-{i}")) as f:
                        off += int(f.read().strip() or 40) + 14
                except Exception:
                    off += 54
            self._stack = off
        return self._stack

    def tell_height(self, H):
        h = int(H - 2 * M)
        if abs(h - getattr(self, "_told_h", -99)) >= 2:
            self._told_h = h
            try:
                os.makedirs(CFG_DIR, exist_ok=True)
                with open(os.path.join(CFG_DIR, f"height-{SLOT}"), "w") as f:
                    f.write(str(h))
            except Exception:
                pass

    def place(self, initial=False):
        W, H, _ = self.w.measure()
        if self.w.mode == "collapsed":
            _, hy = self.home(W)
            self.move(self.dock_x(), hy)
        else:
            self.move(*self.home(W))

    def move(self, x, y):
        p = (int(round(x)), int(round(y)))
        if p != self.pos:
            self.pos = p
            self.win.move(*p)

    # ----- frame loop -----
    def tick(self):
        now = time.time()
        dt = min(0.05, now - self.last_t); self.last_t = now
        if now - getattr(self, "_wa_t", 0) > 2:          # the screen's width limits the pill's
            self._wa_t = now
            wx, wy, ww, wh = self.workarea()
            self.w.max_w = ww - 2 * M - 16
        self.w.step(dt, now)
        W, H, _ = self.w.measure()
        if self.w.mode == "pill":
            self.tell_height(H)
        cur = self.win.get_size()
        if (cur[0], cur[1]) != (W, H):
            self.win.resize(W, H)
        if self.fade:
            f = self.fade
            t = min(1.0, (now - f["t0"]) / f["dur"])
            self.w.win_alpha = lerp(f["a0"], f["a1"], ease_io(t))
            if t >= 1.0:
                self.fade = None
                if f.get("after"):
                    f["after"]()
        if self.slide:
            s = self.slide
            t = min(1.0, (now - s["t0"]) / s["dur"])
            e = ease_io(t)
            self.move(lerp(s["x0"], s["x1"], e), self.pos[1])
            if "fade" in s:
                self.w.pill_alpha = lerp(s["fade"][0], s["fade"][1], e)
            if t >= 1.0:
                self.slide = None
                if s.get("after"):
                    s["after"]()
        elif self.w.mode == "pill" and self.w.cfg.get("x") is None and not self.dragging:
            hx, hy = self.home(W)       # stay centred while the width changes
            self.move(hx, hy if self.w.cfg.get("y") is None else (self.pos[1] if self.pos else hy))
        elif self.w.mode == "pill" and not self.dragging and self.pos:
            # moved by hand: if it grew past the screen's edge, slide it back inside
            wx, wy, ww, wh = self.workarea()
            nx = min(self.pos[0], wx + ww - W + M)
            nx = max(nx, wx - M)
            if nx != self.pos[0]:
                self.move(nx, self.pos[1])
        self.area.queue_draw()
        return True

    def on_draw(self, widget, cr):
        self.w.draw(cr, time.time())
        return False

    # ----- follow Hermes -----
    def hermes_loop(self):
        gw = bool(self.w.cfg.get("hermes_gateway"))
        while self.running:
            try:
                up = hermes_running(gw)
            except Exception:
                up = self.visible
            if up != self.visible:
                self.GLib.idle_add(self.reveal if up else self.vanish)
            time.sleep(1.5)

    def reveal(self):
        if self.visible:
            return False
        self.visible = True
        self.w.win_alpha = 0.0
        self.win.show_all(); self.place()
        self.fade = {"a0": 0.0, "a1": 1.0, "t0": time.time(), "dur": 0.35}
        return False

    def vanish(self):
        if not self.visible:
            return False
        self.visible = False
        def done():
            if not self.visible:
                self.win.hide()
        self.fade = {"a0": self.w.win_alpha, "a1": 0.0, "t0": time.time(), "dur": 0.3, "after": done}
        return False

    # ----- collapse / expand -----
    def start_slide(self, x1, dur, fade=None, after=None):
        self.slide = {"x0": self.pos[0], "x1": x1, "t0": time.time(), "dur": dur, "after": after}
        if fade:
            self.slide["fade"] = fade

    def collapse(self):
        if self.slide:
            return
        self.w.cfg["collapsed"] = True; self.w.save()
        x, y, w, h = self.workarea()
        def then():
            self.w.mode = "collapsed"; self.w.pill_alpha = 1.0
            self.move(x + w + 10, self.pos[1])
            self.start_slide(self.dock_x(), 0.26)
        self.start_slide(x + w + 10, 0.32, fade=(1.0, 0.0), after=then)

    def expand(self):
        if self.slide:
            return
        self.w.cfg["collapsed"] = False; self.w.save()
        x, y, w, h = self.workarea()
        def then():
            self.w.mode = "pill"; self.w.pill_alpha = 0.0
            W, H, _ = self.w.measure()
            self.win.resize(W, H)
            self.move(x + w + 10, self.pos[1])
            self.start_slide(self.home(W)[0], 0.38, fade=(0.0, 1.0))
        self.start_slide(x + w + 10, 0.2, after=then)

    # ----- input -----
    def on_motion(self, widget, ev):
        if self.drag:
            px, py, wx, wy = self.drag
            dx, dy = ev.x_root - px, ev.y_root - py
            if self.dragging or abs(dx) + abs(dy) > 3:
                self.dragging = True
                self.move(wx + dx, wy + dy)
            return True
        r = self.w.hit(ev.x, ev.y)
        self.w.hover_region = r
        self.w.set_hover(r[1] if r and r[0] in ("chip", "memseg") else None, time.time())
        cursor = "pointer" if r and r[0] in ("chip", "power", "collapse", "tab", "ghead", "memseg", "membar") else "default"
        gw = self.win.get_window()
        if gw is not None:
            gw.set_cursor(self.Gdk.Cursor.new_from_name(self.win.get_display(), cursor))
        return False

    def on_leave(self, widget, ev):
        self.w.hover_region = None
        self.w.set_hover(None, time.time())
        return False

    def on_press(self, widget, ev):
        if ev.type != self.Gdk.EventType.BUTTON_PRESS:
            return True
        r = self.w.hit(ev.x, ev.y)
        if ev.button == 3 and self.w.mode == "pill":
            self.power_menu(ev)
            return True
        if ev.button != 1:
            return False
        kind = r[0] if r else None
        if kind == "tab":
            self.expand()
        elif kind == "collapse":
            self.collapse()
        elif kind == "power":
            self.power_menu(ev, r)
        elif kind == "chip":
            self.chip_click(r, ev)
        elif kind in ("memseg", "membar"):
            self.mem_menu(r[1][0] if kind == "memseg" else r[1], ev, r)
        elif self.w.mode == "pill" and not self.slide:
            # a server's name: a click opens / folds it, a drag moves the pill
            self.press_group = r[1] if kind == "ghead" else None
            # drag by moving the window ourselves: window managers often refuse begin_move_drag for DOCK windows
            if self.pos is None:
                self.pos = tuple(self.win.get_position())
            self.drag = (ev.x_root, ev.y_root, self.pos[0], self.pos[1])
        return True

    def on_release(self, widget, ev):
        if ev.button == 1 and self.drag:
            if self.dragging and self.pos is not None:
                self.w.cfg["x"], self.w.cfg["y"] = self.pos
                self.w.save()
            elif getattr(self, "press_group", None):
                self.w.toggle_group(self.press_group)
            self.press_group = None
            self.drag = None
            self.dragging = False
            return True
        return False

    def on_configure(self, win, ev):
        return False

    # ----- menus -----
    def _menu(self):
        m = self.Gtk.Menu()
        m.get_style_context().add_class("ms")
        return m

    def _item(self, menu, markup, cb=None, sensitive=True, header=False):
        it = self.Gtk.MenuItem()
        lab = self.Gtk.Label(); lab.set_markup(markup); lab.set_xalign(0)
        it.add(lab)
        if header:
            it.get_style_context().add_class("header")
        it.set_sensitive(sensitive)
        if cb:
            it.connect("activate", lambda *_: cb())
        menu.append(it)
        return it

    def _sep(self, menu):
        menu.append(self.Gtk.SeparatorMenuItem())

    def _popup(self, menu, ev, r=None):
        menu.show_all()
        menu.attach_to_widget(self.area, None)
        if r is not None:
            rect = self.Gdk.Rectangle()
            rect.x, rect.y, rect.width, rect.height = int(r[2]), int(r[3]), int(r[4]), int(r[5])
            menu.popup_at_rect(self.win.get_window(), rect, self.Gdk.Gravity.SOUTH_WEST, self.Gdk.Gravity.NORTH_WEST, ev)
        else:
            menu.popup_at_pointer(ev)

    def chip_click(self, r, ev):
        w, cid = self.w, r[1]
        if cid.startswith("<"):
            return self.power_menu(ev, r)
        if cid.startswith("svc:"):
            parts = cid.split(":", 2)
            if len(parts) < 3 or parts[2] in ("@", "+more"):
                return self.svc_menu(int(parts[1]), ev, r)
            return self.svc_model_menu(int(parts[1]), parts[2], ev, r)
        c = w.chips.get(cid)
        if not c or w.last is None:
            if c:
                c.shake_t = time.time()
            return
        m, s = c.model, w.last
        p = PALETTE[m["state"]]
        state = p["label"]
        if m["state"] == "loading" and m.get("progress") is not None:
            state = f"LOADING  {int(float(m['progress']) * 100)}%"
        menu = self._menu()
        esc = html.escape
        self._item(menu, f"<b>{esc(m.get('name', cid))}</b>\n<span size='small' weight='bold' foreground='{p['mid']}'>"
                         f"{state}   ·   {m.get('size_gb', '?')} GB</span>", header=True)
        self._sep(menu)
        if s["server"] == "stopped":
            self._item(menu, f"{self.w.engine} is stopped", sensitive=False)
            self._item(menu, f"<span foreground='#7CFFA4'>Start {self.w.engine}</span>", lambda: self.action("start"))
        elif s["server"] == "unhealthy":
            self._item(menu, f"<span foreground='#FF8A8E'>{self.w.engine} crashed</span>", sensitive=False)
            self._item(menu, f"Restart {self.w.engine}", lambda: self.action("restart"))
        elif not m.get("fits", True):
            self._item(menu, f"<span foreground='#FF8A8E'>Too big: {m.get('size_gb')} GB, only {s.get('mem_gb')} GB available</span>", sensitive=False)
        elif m["state"] == "live":
            self._item(menu, "<span foreground='#FF8A8E'>Offload</span>", lambda: self.action("offload", cid))
        elif m["state"] == "loading":
            self._item(menu, "<span foreground='#6FB8FF'>Revving up…</span>", sensitive=False)
        elif s["server"] != "up":
            self._item(menu, f"<span foreground='#FFC94D'>{self.w.engine} is starting…</span>", sensitive=False)
        else:
            cur = [x for x in s["models"] if x["state"] == "live" and x["id"] != cid]
            if s.get("single") is False:
                cur = []
            sub = f"\n<span size='small' foreground='#888888'>Unloads {esc(cur[0].get('short') or cur[0]['name'])}</span>" if cur else ""
            self._item(menu, f"<span foreground='#6FB8FF'>Load</span>{sub}", lambda: self.action("load", cid))
        self._sep(menu)
        def hide():
            w.cfg["hidden"] = list(w.cfg["hidden"]) + [cid]; w.save(); w.order = None; w.on_status(w.last, time.time())
        self._item(menu, "Hide from pill", hide)
        self._popup(menu, ev, r)

    def svc_menu(self, i, ev, r):
        svcs = (self.w.last or {}).get("services") or []
        if i >= len(svcs):
            return
        v, esc = svcs[i], html.escape
        line = "RUNNING" if v.get("up") else "OFFLINE"
        col = "#7CFFA4" if v.get("up") else "#999999"
        if v.get("info"):
            line += f"   ·   {v['info']}"
        head = f"<b>{esc(v.get('name', ''))}</b>\n<span size='small' weight='bold' foreground='{col}'>{esc(line)}</span>"
        if v.get("message"):
            head += f"\n<span size='small' foreground='#FFC94D'>{esc(v['message'])}</span>"
        menu = self._menu()
        self._item(menu, head, header=True)
        if v.get("kind") != "sillytavern":
            self._sep(menu)
            if v.get("can_unload") and (v.get("current") or v.get("kind") == "comfyui"):
                txt = "Free VRAM (unload models)" if v.get("kind") == "comfyui" else "Unload model"
                self._item(menu, f"<span foreground='#FF8A8E'>{txt}</span>", lambda: self.svc_action(i, "unload"))
                self._sep(menu)
            if v.get("kind") == "comfyui":
                self._item(menu, "<span foreground='#999999'>ComfyUI loads a model when a workflow runs</span>", sensitive=False)
            models = v.get("models") or []
            for m in models[:400]:
                nm = esc(m.get("short") or m["id"])
                if m["state"] == "live":
                    self._item(menu, f"<span foreground='#7CFFA4'>● {nm}   (in memory)</span>", sensitive=False)
                elif m["state"] == "loading":
                    self._item(menu, f"<span foreground='#6FB8FF'>{nm}   loading…</span>", sensitive=False)
                elif v.get("can_load") and not v.get("loading"):
                    self._item(menu, f"Load {nm}", lambda mid=m["id"]: self.svc_action(i, "load", mid))
                else:
                    self._item(menu, f"<span foreground='#999999'>{nm}</span>", sensitive=False)
            if len(models) > 400:
                self._item(menu, f"<span foreground='#999999'>…and {len(models) - 400} more</span>", sensitive=False)
            if not models:
                self._item(menu, "<span foreground='#999999'>No models found</span>", sensitive=False)
        self._popup(menu, ev, r)

    def mem_menu(self, pool_id, ev, r):
        """Every piece of the memory bar, with its size and share of the machine's memory."""
        w, esc = self.w, html.escape
        pool = next((p for p in w.mem_pools() if p["id"] == pool_id), None)
        if not pool:
            return
        tot, used = pool["total"], pool["used"]
        menu = self._menu()
        pct = 100 * used / tot
        pc = "#FF5A5F" if pct > 90 else "#FFC94D" if pct > 80 else "#7CFFA4"
        self._item(menu, f"<b>{esc(pool['name'])}</b>\n<span size='small' weight='bold' foreground='{pc}'>"
                         f"{used / GB_:.1f} of {tot / GB_:.0f} GB used  ·  {pct:.0f}%</span>", header=True)
        self._sep(menu)
        def row(color, name, b, note, striped=False):
            sw = "▨" if striped else "■"
            if len(note) > 44:           # one line: info text never resizes the widget
                note = note[:43].rstrip() + "…"
            self._item(menu, f"<span foreground='{color}'>{sw}</span>  <b>{esc(name)}</b>   "
                             f"<span foreground='#DDDDDD'>{b / GB_:.1f} GB</span>  <span foreground='#888888'>{100 * b / tot:.0f}%</span>"
                             + (f"\n<span size='small' foreground='#8A8A8A'>     {esc(note)}</span>" if note else ""), sensitive=False)
        for b in sorted(pool["buckets"], key=lambda x: -x["bytes"]):
            c = w.mem_color(b)
            row("#%02X%02X%02X" % tuple(int(v * 255) for v in c[:3]), b["name"], b["bytes"], b.get("note", ""),
                b["kind"] in ("context", "cache"))
        self._sep(menu)
        row("#3A3A3A", "Free", max(0, tot - used), "room left for models and context")
        self._popup(menu, ev, r)

    def svc_model_menu(self, i, mid, ev, r):
        svcs = (self.w.last or {}).get("services") or []
        if i >= len(svcs):
            return
        v, esc = svcs[i], html.escape
        m = next((x for x in v.get("models") or [] if x["id"] == mid), None)
        if not m:
            return self.svc_menu(i, ev, r)
        p = PALETTE.get(m["state"], PALETTE["unknown"])
        menu = self._menu()
        self._item(menu, f"<b>{esc(m.get('name') or mid)}</b>\n<span size='small' weight='bold' foreground='{p['mid']}'>"
                         f"{esc(v.get('name', ''))}   ·   {p['label']}</span>", header=True)
        self._sep(menu)
        if not v.get("up"):
            self._item(menu, f"<span foreground='#999999'>{esc(v.get('name', ''))} isn't running</span>", sensitive=False)
        elif m["state"] == "live":
            txt = "Free VRAM (unload models)" if v.get("kind") == "comfyui" else "Unload"
            if v.get("can_unload"):
                self._item(menu, f"<span foreground='#FF8A8E'>{txt}</span>", lambda: self.svc_action(i, "unload"))
        elif m["state"] == "loading":
            self._item(menu, "<span foreground='#6FB8FF'>Loading…</span>", sensitive=False)
        elif v.get("kind") == "comfyui":
            self._item(menu, "<span foreground='#999999'>ComfyUI loads it when a workflow uses it</span>", sensitive=False)
        elif v.get("can_load") and not v.get("loading"):
            cur = next((x for x in v.get("models") or [] if x["state"] == "live"), None)
            sub = f"\n<span size='small' foreground='#888888'>Unloads {esc(cur.get('short') or cur['id'])}</span>" if cur else ""
            self._item(menu, f"<span foreground='#6FB8FF'>Load</span>{sub}", lambda: self.svc_action(i, "load", mid))
        elif v.get("message"):
            self._item(menu, f"<span foreground='#FFC94D'>{esc(v['message'])}</span>", sensitive=False)
        self._sep(menu)
        self._item(menu, "All models…", lambda: self.svc_menu(i, ev, r))
        self._popup(menu, ev, r)

    def svc_action(self, i, op, model=None):
        def run():
            url = f"{BASE}/action/svc?i={i}&op={op}" + (f"&model={urllib.parse.quote(model)}" if model else "")
            req = urllib.request.Request(url, data=b"", method="POST", headers={"X-ModelState": "1"})
            try:
                with urllib.request.urlopen(req, timeout=10) as resp:
                    body = json.loads(resp.read())
            except urllib.error.HTTPError as e:
                try:
                    body = json.loads(e.read())
                except Exception:
                    body = {"ok": False, "message": f"Error {e.code}"}
            except Exception:
                body = {"ok": False, "message": "Couldn't reach the MSMS helper"}
            msg = body.get("message", "")
            self.GLib.idle_add(lambda: (self.w.toast(msg + ("…" if body.get("ok") else ""), "warn" if body.get("ok") else "err"), False)[1])
        threading.Thread(target=run, daemon=True).start()

    def power_menu(self, ev, r=None):
        w = self.w
        s = w.last
        server = s["server"] if s else "unreachable"
        label = {"up": "Running", "unhealthy": "Crashed: restart it", "stopped": "Stopped", "down": "Starting",
                 "starting": "Starting", "unreachable": f"{self.w.engine} unreachable"}.get(server, server)
        menu = self._menu()
        self._item(menu, f"<span size='small' weight='bold' foreground='#888888'>{self.w.engine.upper()} SERVER  ·  {label.upper()}</span>", header=True)
        online = s is not None
        def confirm(text, color, kind):
            it = self._item(menu, f"<span foreground='{color}'>{text}</span>", sensitive=online)
            sub = self._menu()
            self._item(sub, f"<span foreground='{color}'>Yes, {text.split()[0].lower()} {self.w.engine}</span>", lambda: self.action(kind))
            it.set_submenu(sub)
        confirm(f"Restart {self.w.engine}", "#E6E6E6", "restart")
        if server == "stopped":
            confirm(f"Start {self.w.engine}", "#7CFFA4", "start")
        else:
            confirm(f"Stop {self.w.engine}", "#FF8A8E", "stop")
        self._sep(menu)
        self._item(menu, "<span size='small' weight='bold' foreground='#888888'>SHOW IN PILL</span>", header=True)
        ids = [m["id"] for m in s["models"]] if s else []
        ids += [i for i in w.cfg["hidden"] if i not in ids]
        names = {m["id"]: m.get("short") or m["name"] for m in (s["models"] if s else [])}
        for i in ids:
            ci = self.Gtk.CheckMenuItem(label=names.get(i, i.split("/")[-1]))
            ci.set_active(i not in w.cfg["hidden"])
            def toggle(item, i=i):
                hidden = [x for x in w.cfg["hidden"] if x != i]
                if not item.get_active():
                    hidden.append(i)
                w.cfg["hidden"] = hidden; w.save(); w.order = None; w.on_status(w.last, time.time())
            ci.connect("toggled", toggle)
            menu.append(ci)
        self._sep(menu)
        def toggle_mem():
            w.cfg["memory"] = not w.cfg.get("memory", True); w.save()
        if ((w.last or {}).get("memory") or {}).get("pools"):
            self._item(menu, "Hide memory gauge" if w.cfg.get("memory", True) else "Show memory gauge", toggle_mem)
        def reset():
            w.cfg["x"] = w.cfg["y"] = None; w.save(); self.place()
        self._item(menu, "Reset position", reset)
        self._item(menu, "Close widget", self.quit)
        self._sep(menu)
        # opening the menu checks GitHub again (unless it just did); the row updates itself when the answer arrives
        checking = time.time() - self.upd_checked > 30
        if checking:
            self.upd_next = 0
        it = self._item(menu, "", None, sensitive=False)
        it.connect("activate", lambda *_: self.do_update() if self.w.update_available() else None)
        self.upd_item = it
        self.show_upd_item(checking and not w.update_available())
        self._popup(menu, ev, r)

    def show_upd_item(self, checking=False):
        it = getattr(self, "upd_item", None)
        if it is None:
            return False
        lab = it.get_child()
        if self.w.update_available():
            lab.set_markup(f"<span foreground='#7CFFA4' weight='bold'>Update available (v{self.w.latest})</span>")
            it.set_sensitive(True)
        elif checking:
            lab.set_markup("<span foreground='#999999'>Checking for updates…</span>"); it.set_sensitive(False)
        else:
            lab.set_markup(f"<span foreground='#999999'>Up to date (v{VERSION})</span>"); it.set_sensitive(False)
        return False

    # ----- update from GitHub (only when the user clicks "Update available") -----
    def update_loop(self):
        time.sleep(5)
        while self.running:
            if time.time() >= self.upd_next:
                self.upd_next = time.time() + 10       # DEVELOPMENT: every 10 s (set back to 3600 when done)
                try:
                    sha = main_sha()
                    if sha and sha == getattr(self, "main_sha", None):
                        self.upd_checked = time.time()
                        self.GLib.idle_add(self.show_upd_item)
                        time.sleep(2)
                        continue
                    with urllib.request.urlopen(f"{REPO_AT}/{sha}/VERSION" if sha else f"{REPO_RAW}/VERSION", timeout=15) as resp:
                        v = resp.read().decode().strip()
                    self.main_sha = sha
                    if v and v.replace(".", "").isdigit():
                        self.w.latest = v
                    self.upd_checked = time.time()
                except Exception:
                    self.upd_checked = time.time()
                self.GLib.idle_add(self.show_upd_item)   # refresh the menu row if the menu is open
            time.sleep(2)

    def do_update(self):
        self.w.toast(f"Updating to v{self.w.latest}…", "warn")
        def work():
            if self.w.server_behind():              # one click updates both: the helper first, then this widget
                try:
                    req = urllib.request.Request(f"{BASE}/action/update", data=b"", method="POST", headers={"X-ModelState": "1"})
                    with urllib.request.urlopen(req, timeout=60) as resp:
                        j = json.loads(resp.read().decode() or "{}")
                    if not j.get("ok"):
                        raise RuntimeError(j.get("message") or "no answer")
                except Exception as e:
                    msg = f"Server update failed: {e}"
                    self.GLib.idle_add(lambda: (self.w.toast(msg, "err"), False)[1])
                    return
                if vtuple(self.w.latest) <= vtuple(VERSION):
                    self.GLib.idle_add(lambda: (self.w.toast(f"Server updated to v{self.w.latest}", "ok"), False)[1])
                    return
            path = os.path.abspath(__file__)
            tmp = path + ".new"
            try:
                sha = getattr(self, "main_sha", None) or main_sha()
                src = f"{REPO_AT}/{sha}/clients/linux/hmms.py" if sha else f"{REPO_RAW}/clients/linux/hmms.py"
                with urllib.request.urlopen(src, timeout=30) as resp:
                    code = resp.read()
                compile(code, path, "exec")                   # only swap in a complete, valid file
                if b'VERSION = "' not in code:
                    raise ValueError("the downloaded file looks incomplete")
                with open(tmp, "wb") as f:
                    f.write(code)
                os.chmod(tmp, 0o755)
                os.replace(tmp, path)
            except Exception as e:
                msg = f"Update failed: {e}"
                try:
                    os.remove(tmp)
                except OSError:
                    pass
                self.GLib.idle_add(lambda: (self.w.toast(msg, "err"), False)[1])
                return
            self.GLib.idle_add(self.restart_all)
        threading.Thread(target=work, daemon=True).start()

    def restart_all(self):
        # stop the other pills (one process per server), then become a fresh first pill on the new version
        me = os.getpid()
        for d in os.listdir("/proc"):
            if not d.isdigit() or int(d) == me:
                continue
            try:
                with open(f"/proc/{d}/cmdline", "rb") as f:
                    args = [a.decode(errors="ignore") for a in f.read().split(b"\0") if a]
            except OSError:
                continue
            if any(a.endswith("hmms/hmms.py") or a == os.path.abspath(__file__) for a in args[1:3]):
                try:
                    os.kill(int(d), 15)
                except OSError:
                    pass
        os.execv(sys.executable, [sys.executable, os.path.abspath(__file__)])
        return False

    # ----- networking (threads; results come back on the GTK thread) -----
    def poll_loop(self):
        while self.running:
            if not self.visible:          # Hermes is off: don't poll the server
                time.sleep(POLL)
                continue
            try:
                with urllib.request.urlopen(BASE + "/status", timeout=3) as resp:
                    data = json.loads(resp.read())
            except Exception:
                data = None
            self.GLib.idle_add(self._status, data)
            time.sleep(POLL)

    def _status(self, data):
        self.w.on_status(data, time.time())
        return False

    def action(self, kind, model=None):
        verb = {"load": "Loading", "offload": "Offloading", "restart": f"Restarting {self.w.engine}", "stop": f"Stopping {self.w.engine}", "start": f"Starting {self.w.engine}"}[kind]
        self.w.toast(f"{verb} {model.replace(chr(92), '/').split('/')[-1]}…" if model else f"{verb}…", "warn")
        def run():
            url = f"{BASE}/action/{kind}" + (f"?model={urllib.parse.quote(model)}" if model else "")
            req = urllib.request.Request(url, data=b"", method="POST", headers={"X-ModelState": "1"})
            try:
                with urllib.request.urlopen(req, timeout=10) as resp:
                    body = json.loads(resp.read())
            except urllib.error.HTTPError as e:
                try:
                    body = json.loads(e.read())
                except Exception:
                    body = {"ok": False, "message": f"Error {e.code}"}
            except Exception:
                body = {"ok": False, "message": f"Couldn't reach the {self.w.engine} server"}
            msg = body.get("message", "")
            self.GLib.idle_add(lambda: (self.w.toast(msg + ("…" if body.get("ok") else ""), "warn" if body.get("ok") else "err"), False)[1])
        threading.Thread(target=run, daemon=True).start()

    def quit(self, *a):
        self.running = False
        self.Gtk.main_quit()

    def run(self):
        self.Gtk.main()


# ---------- offscreen render test (no GTK needed) ----------
def render_test(path):
    import cairo
    w = Widget()
    w.cfg = {"hidden": [], "x": None, "y": None, "collapsed": False}
    w.mode = "pill"
    base = [{"id": "mlx-community/Qwen2.5-7B-Instruct-4bit", "name": "Qwen2.5-7B-Instruct-4bit", "short": "Qwen2.5",
             "state": "live", "progress": 1.0, "size_gb": 4.0, "fits": True},
            {"id": "mlx-community/Qwen3.6-35B-A3B-4bit-DWQ", "name": "Qwen3.6-35B-A3B-4bit-DWQ", "short": "Qwen3.6",
             "state": "dead", "progress": None, "size_gb": 19.2, "fits": False}]
    def status(models, server="up", activity=None, current="mlx-community/Qwen2.5-7B-Instruct-4bit"):
        return {"server": server, "models": models, "current": current, "mem_gb": 16,
                "activity": activity or {"phase": "idle"}, "action": {"ts": 0}}
    def frame(label, s, t_extra=0.0, hover=None, prep=None, mode="pill", steps=90):
        w.mode = mode
        w.lock_t = None
        for c in w.chips.values():
            c.lock_t = None
        t = 1000.0
        w.on_status(s, t)
        if prep:
            prep(t)
        w.set_hover(hover, t)
        for i in range(steps + max(0, int(t_extra * 60))):
            t += 1 / 60
            w.step(1 / 60, t)
            w.measure()          # like the real frame loop: layout targets follow every step
        W, H, _ = w.measure()
        surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
        w.draw(cairo.Context(surf), t)
        return label, surf
    import copy
    frames = []
    frames.append(frame("live + offloaded (too big)", status(base)))
    ld = copy.deepcopy(base); ld[0]["state"] = "loading"; ld[0]["progress"] = 0.55
    frames.append(frame("revving up: loading 55% (blue)", status(ld)))
    def locked(t):
        w.chips[base[0]["id"]].state = "loading"
        w.on_status(status(base), t)
    w.order = None
    frames.append(frame("locked and loaded: green flash", status(ld), prep=locked, steps=20))
    frames.append(frame("[ACTIVITY] reading the prompt 64%", status(base, activity={"phase": "reading", "progress": 0.64}), t_extra=0.4))
    frames.append(frame("[ACTIVITY] writing the reply", status(base, activity={"phase": "writing", "tps": 23.1})))
    frames.append(frame("hovering Qwen3.6: full name below", status(base), hover=base[1]["id"]))
    lc = [{"id": "Qwen3-8B-Q4_K_M", "name": "Qwen3-8B-Q4_K_M", "short": "Qwen3", "state": "live", "progress": 1.0,
           "size_gb": 5.0, "fits": True},
          {"id": "gemma-3-12b-it-Q4_K_M", "name": "gemma-3-12b-it-Q4_K_M", "short": "gemma-3", "state": "live",
           "progress": 1.0, "size_gb": 7.3, "fits": True},
          {"id": "Llama-3.2-3B-Instruct-Q8_0", "name": "Llama-3.2-3B-Instruct-Q8_0", "short": "Llama-3.2",
           "state": "dead", "progress": None, "size_gb": 3.4, "fits": True}]
    frames.append(frame("llama.cpp (router mode: several models live at once)",
                        dict(status(lc, current="Qwen3-8B-Q4_K_M"), engine="llama.cpp", single=False)))
    sd = [{"id": f"{n}.safetensors", "name": n, "short": n.split("_")[0], "state": st} for n, st in
          (("sdxl-base", "live"), ("dreamshaper_8", "dead"), ("juggernautXL", "dead"), ("realvis_v5", "dead"))]
    svcs = [{"kind": "a1111", "name": "A1111", "up": True, "state": "live", "current": sd[0]["id"], "loading": None,
             "models": sd, "activity": {"phase": "generating", "progress": 0.45}, "info": ""},
            {"kind": "comfyui", "name": "ComfyUI", "up": True, "state": "dead", "current": None, "loading": None,
             "models": [{"id": "flux-dev.safetensors", "name": "flux-dev", "short": "flux-dev", "state": "dead"},
                        {"id": "sd3.5-large.safetensors", "name": "sd3.5-large", "short": "sd3.5-large", "state": "dead"}],
             "activity": {"phase": "idle"}, "info": "VRAM 1.2 / 24 GB used"},
            {"kind": "sillytavern", "name": "SillyTavern", "up": True, "state": "live", "current": None, "loading": None,
             "models": [], "activity": {"phase": "idle"}, "info": ""},
            {"kind": "a1111", "name": "Forge", "up": False, "state": "unknown", "current": None, "loading": None,
             "models": [], "activity": {"phase": "idle"}, "info": ""}]
    multi = dict(status(lc, current="Qwen3-8B-Q4_K_M", activity={"phase": "writing", "tps": 31}), engine="llama.cpp", single=False, services=svcs)
    for exp, lab in (("main", "several servers: one row of servers (light, in memory / installed, a dot per model); the open one's models below"),
                     ("svc:0", "A1111 open: its checkpoints in the drawer; llama.cpp still says it's writing"),
                     (None, "everything folded: the whole setup at a glance")):
        w.cfg["expanded"] = exp; w.order = None; w.gstate = {}
        frames.append(frame(lab, multi, t_extra=0.6))
    w.cfg["expanded"] = "main"; w.groups = None
    # memory gauge
    G = 1024 ** 3
    mac = {"pools": [{"id": "ram", "name": "Unified memory", "total": 16 * G, "used": int(12.1 * G), "buckets": [
        {"key": "system", "kind": "system", "name": "System & apps", "bytes": int(5.6 * G), "note": "the OS, browser and other apps"},
        {"key": "w:mlx-community/Qwen2.5-7B-Instruct-4bit", "kind": "weights", "name": "Qwen2.5", "bytes": int(4.0 * G), "note": "model weights"},
        {"key": "c:mlx-community/Qwen2.5-7B-Instruct-4bit", "kind": "context", "name": "Qwen2.5 context", "bytes": int(1.7 * G),
         "note": "context (KV cache) · last chat ≈ 3,120 tokens"},
        {"key": "cache:mlx", "kind": "cache", "name": "MLX cache", "bytes": int(0.5 * G), "note": "reusable MLX memory, freed when needed"},
        {"key": "rt:mlx", "kind": "runtime", "name": "MLX runtime", "bytes": int(0.3 * G), "note": "the MLX server process"}]}]}
    sm = status(base); sm["memory"] = mac
    w.cfg["memory"] = True; w.order = None; w.mem_anim = {}; w.mem_h = 0
    frames.append(frame("memory gauge (Mac, unified memory): system, model weights, context, MLX cache", sm, t_extra=1.5))
    frames.append(frame("hovering the context: what it is, how big, and its share", sm, t_extra=0.3,
                        hover=("ram", "c:mlx-community/Qwen2.5-7B-Instruct-4bit")))
    full = copy.deepcopy(mac); full["pools"][0]["used"] = int(15.1 * G); full["pools"][0]["buckets"][0]["bytes"] = int(8.6 * G)
    sf = status(base); sf["memory"] = full
    frames.append(frame("nearly full (> 90%): the figure turns red and the end of the bar pulses", sf, t_extra=1.5))
    rtx = {"pools": [
        {"id": "ram", "name": "RAM", "total": 64 * G, "used": 30 * G, "buckets": [
            {"key": "system", "kind": "system", "name": "System & apps", "bytes": int(18.8 * G)},
            {"key": "rt:llama", "kind": "runtime", "name": "llama.cpp router", "bytes": int(0.3 * G)},
            {"key": "r:Qwen3-8B-Q4_K_M", "kind": "runtime", "name": "Qwen3 (in RAM)", "bytes": int(1.2 * G)},
            {"key": "s:0", "kind": "service", "name": "A1111", "bytes": int(5.5 * G)},
            {"key": "s:1", "kind": "service", "name": "ComfyUI", "bytes": int(3.1 * G)},
            {"key": "s:2", "kind": "service", "name": "SillyTavern", "bytes": int(0.2 * G)}]},
        {"id": "gpu", "name": "GPU · RTX 4090", "total": 24 * G, "used": 21 * G, "buckets": [
            {"key": "system", "kind": "system", "name": "Other GPU use", "bytes": int(1.0 * G)},
            {"key": "w:Qwen3-8B-Q4_K_M", "kind": "weights", "name": "Qwen3", "bytes": int(8.4 * G)},
            {"key": "c:Qwen3-8B-Q4_K_M", "kind": "context", "name": "Qwen3 context", "bytes": int(1.8 * G)},
            {"key": "w:gemma-3-12b-Q4_K_M", "kind": "weights", "name": "gemma-3", "bytes": int(7.3 * G)},
            {"key": "c:gemma-3-12b-Q4_K_M", "kind": "context", "name": "gemma-3 context", "bytes": int(0.8 * G)},
            {"key": "s:0", "kind": "service", "name": "A1111", "bytes": int(0.6 * G)},
            {"key": "s:1", "kind": "service", "name": "ComfyUI", "bytes": int(1.1 * G)}]}]}
    multi2 = dict(multi, memory=rtx)
    w.cfg["expanded"] = "main"; w.order = None; w.gstate = {}; w.mem_anim = {}; w.mem_h = 0
    frames.append(frame("Windows + RTX: RAM and GPU, each model's weights + context, A1111 / ComfyUI", multi2, t_extra=1.5))
    w.cfg["memory"] = False; w.groups = None
    # lots of models on a 1150 px wide screen: the drawer wraps, the pill never gets wider than the screen
    w.max_w = 1150
    names = ["flux1-dev", "flux1-schnell", "sd3.5-large", "sd3.5-medium", "sdxl-base-1.0", "sdxl-refiner", "juggernautXL_v9",
             "realvisXL_v4", "dreamshaperXL", "ponyDiffusionV6", "animagineXL3.1", "epicrealism", "majicmix", "absolutereality",
             "revAnimated", "deliberate_v3", "cyberrealistic", "photon_v1", "ghostmix", "counterfeit-v3", "anything-v5",
             "meinamix", "chilloutmix", "protogenX", "openjourney", "analog-diffusion", "redshift", "inkpunk", "arcane",
             "modern-disney", "nitro", "elden-ring", "classic-anim", "spider-verse", "ghibli", "van-gogh", "papercut",
             "voxel-art", "pixel-art", "wavy"]
    big = [{"id": f"{n}.safetensors", "name": n, "short": n, "state": "live" if i == 3 else "dead"} for i, n in enumerate(names)]
    svb = copy.deepcopy(svcs); svb[1]["models"] = big; svb[1]["state"] = "live"
    sb = dict(multi, services=svb)
    w.cfg["expanded"] = "svc:1"; w.order = None; w.gstate = {}; w.drawer_h = 0; w.body_h = 40
    frames.append(frame("ComfyUI open with 40 models on a 1150 px screen: wraps into rows, '+N more' past 5 rows", sb, t_extra=1.2))
    many = [{"id": f"model-{i}", "name": f"Model-{i}-Q4_K_M", "short": f"Model-{i}", "state": "live" if i in (0, 4) else "dead",
             "progress": None, "size_gb": 4.0, "fits": True} for i in range(22)]
    w.cfg["expanded"] = "main"; w.order = None; w.groups = None; w.body_h = 40
    frames.append(frame("one server, 22 models: wraps under itself instead of running off the screen",
                        dict(status(many, current="model-0"), engine="llama.cpp", single=False), t_extra=1.2))
    w.max_w = 0
    w.name = "RTX"; w.order = None
    frames.append(frame("several servers (1,2): each gets its own pill, named", dict(status(lc, current="Qwen3-8B-Q4_K_M"), engine="llama.cpp", single=False)))
    w.name = ""; w.order = None
    st = copy.deepcopy(base); st[0]["state"] = "dead"
    frames.append(frame("MLX stopped", dict(status(st, server="stopped"), engine="MLX")))
    w.order = None
    w.fails = 3
    frames.append(frame("MLX unreachable", None))
    frames.append(frame("hidden: arrow tab at the right edge", status(base), mode="collapsed"))
    width = max(f[1].get_width() for f in frames) + 40
    height = sum(f[1].get_height() + 26 for f in frames) + 20
    out = cairo.ImageSurface(cairo.FORMAT_ARGB32, width, height)
    cr = cairo.Context(out)
    bg = cairo.LinearGradient(0, 0, width, height)
    bg.add_color_stop_rgb(0, 0.36, 0.42, 0.55); bg.add_color_stop_rgb(1, 0.62, 0.55, 0.62)
    cr.set_source(bg); cr.paint()
    y = 10
    for label, s in frames:
        cr.set_source_rgba(1, 1, 1, 0.85); cr.select_font_face("Sans"); cr.set_font_size(11)
        cr.move_to(20, y + 14); cr.show_text(label)
        cr.set_source_surface(s, 20, y + 20); cr.paint()
        y += s.get_height() + 26
    out.write_to_png(path)
    print("wrote", path)


if __name__ == "__main__":
    if len(sys.argv) > 2 and sys.argv[1] == "--render-test":
        render_test(sys.argv[2])
    else:
        if "--slot" in sys.argv:
            SLOT = int(sys.argv[sys.argv.index("--slot") + 1])
        else:
            try:
                with open(CFG_PATH) as f:
                    n = len(servers_of(json.load(f)))
            except Exception:
                n = 1
            import subprocess
            for i in range(1, n):
                subprocess.Popen([sys.executable, os.path.abspath(__file__), "--slot", str(i)],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 start_new_session=True)
        Shell().run()
