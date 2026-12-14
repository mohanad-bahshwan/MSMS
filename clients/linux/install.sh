#!/usr/bin/env bash
# MSMS (Model Server Memory Status) installer for Linux. Run it on the machine where you use Hermes:
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/linux/install.sh | bash
# Uninstall:
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/linux/install.sh | bash -s -- --uninstall
set -euo pipefail
RAW="https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main"
DIR="$HOME/.local/share/hmms"
APP="$HOME/.local/share/applications/hmms.desktop"
AUTO="$HOME/.config/autostart/hmms.desktop"
CFG="${XDG_CONFIG_HOME:-$HOME/.config}/hmms/config.json"
TTY=/dev/tty

stop_running() { pkill -f "hmms/hmms.py" 2>/dev/null || true; pkill -f "model-state/model_state.py" 2>/dev/null || true; }
remove_legacy() {   # earlier builds were called MODEL STATE
  rm -rf "$HOME/.local/share/model-state" "$HOME/.local/share/applications/model-state.desktop" "$HOME/.config/autostart/model-state.desktop"
}
say()  { printf '%b\n' "$*"; }
ask()  { local a; printf '%s [%s] ' "$1" "$2" > "$TTY"; read -r a < "$TTY" || a=""; echo "${a:-$2}"; }
yesno() { local a; printf '%s (%s) ' "$1" "$([ "$2" = y ] && echo Y/n || echo y/N)" > "$TTY"; read -r a < "$TTY" || a=""
          a="${a:-$2}"; case "$a" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac; }

if [ "${1:-}" = "--uninstall" ]; then
  stop_running; remove_legacy; rm -rf "$DIR" "$APP" "$AUTO" "$(dirname "$CFG")"; say "MSMS removed."; exit 0
fi

say ""
say "  \033[36mMSMS  -  Model Server Memory Status\033[0m"
say "  Live / loading / offloaded LEDs for the models on your MLX or llama.cpp server"
say ""

# ---- dependencies: python3 + GTK 3 bindings + pycairo ----
have_deps() { python3 - <<'PY' 2>/dev/null
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk
import cairo
PY
}
command -v python3 >/dev/null || { say "python3 is required." >&2; exit 1; }
if ! have_deps; then
  if   command -v apt-get >/dev/null; then CMD="sudo apt-get install -y python3-gi python3-gi-cairo gir1.2-gtk-3.0"
  elif command -v dnf     >/dev/null; then CMD="sudo dnf install -y python3-gobject python3-cairo gtk3"
  elif command -v pacman  >/dev/null; then CMD="sudo pacman -S --needed --noconfirm python-gobject python-cairo gtk3"
  elif command -v zypper  >/dev/null; then CMD="sudo zypper install -y python3-gobject python3-gobject-cairo python3-cairo typelib-1_0-Gtk-3_0"
  else say "Please install PyGObject (GTK 3) and pycairo for python3, then run this again." >&2; exit 1; fi
  say "  MSMS needs GTK 3 bindings for Python:\n    $CMD"
  if yesno "  Install them now?" y; then eval "$CMD"; else say "  Run the command above, then this installer again."; exit 1; fi
  have_deps || { say "GTK bindings still missing." >&2; exit 1; }
fi

# ---- find Hermes and every model server it uses ----
HERMES_FOUND=n; HFILES=()
for h in "${HERMES_HOME:-}" "$HOME/.hermes" "${XDG_CONFIG_HOME:-$HOME/.config}/hermes" "$HOME/.local/share/hermes"; do
  if [ -n "$h" ] && [ -f "$h/config.yaml" ]; then
    HERMES_FOUND=y
    say "  Found Hermes settings in $h"
    HFILES=("$h/config.yaml"); [ -f "$h/.env" ] && HFILES+=("$h/.env")
    break
  fi
done
command -v hermes >/dev/null && HERMES_FOUND=y
OLD=""
if [ -f "$CFG" ]; then
  OLD=$(python3 -c '
import json, sys
c = json.load(open(sys.argv[1]))
s = [e.get("url") if isinstance(e, dict) else e for e in (c.get("servers") or [])] or [c.get("server")]
print("|".join(x for x in s if x))' "$CFG" 2>/dev/null || true)
fi

normalize() {
  local s="${1%/}"
  case "$s" in http://*|https://*) ;; *) s="http://$s" ;; esac
  echo "$s" | grep -Eq ':[0-9]+$' || s="$s:8090"
  echo "$s"
}

# lists every model server address in Hermes's settings (plus the last install), and checks each for the MSMS helper
SCAN=""
IFS= read -r -d '' SCAN <<'PYSCAN' || true
import re, sys, os, json, urllib.request, concurrent.futures as cf
# args: last_server_or_empty, file...
last, files = sys.argv[1], sys.argv[2:]
SKIP = ("openrouter.ai", "openai.com", "anthropic.com", "nousresearch.com", "googleapis.com", "google.com", "groq.com",
        "together.xyz", "together.ai", "deepseek.com", "mistral.ai", "x.ai", "fireworks.ai", "huggingface.co", "github.com",
        "githubusercontent.com", "perplexity.ai", "cohere.ai", "cohere.com", "azure.com", "amazonaws.com", "nvidia.com",
        "z.ai", "moonshot.ai", "moonshot.cn", "minimax.io", "minimaxi.com", "kimi.com", "bigmodel.cn", "dashscope.aliyuncs.com",
        "portal.nousresearch.com", "localhost.run", "ngrok.io", "elevenlabs.io", "exa.ai", "tavily.com", "firecrawl.dev",
        "browserbase.com", "fal.ai", "brave.com", "serper.dev", "duckduckgo.com", "wikipedia.org", "telegram.org", "discord.com",
        "slack.com", "whatsapp.net", "honcho.dev", "modal.com", "daytona.io", "e2b.dev")
URL = re.compile(r'(https?)://(\[[0-9a-fA-F:]+\]|[A-Za-z0-9._-]+)(?::(\d+))?')
found = {}
def add(host, label):
    h = host.lower()
    if any(h == d or h.endswith("." + d) for d in SKIP):
        return
    e = found.setdefault(h, {"host": host, "labels": []})
    if label and label not in e["labels"]:
        e["labels"].append(label)
NAMEKEYS = ("name", "label", "id", "title")
for path in files:
    try:
        text = open(path, encoding="utf-8-sig", errors="replace").read().splitlines()
    except OSError:
        continue
    if not path.endswith((".yaml", ".yml")):          # .env style
        for ln in text:
            m = re.match(r'\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*["\']?(.*)', ln)
            if m and not ln.lstrip().startswith("#"):
                for u in URL.finditer(m.group(2)):
                    add(u.group(2), m.group(1))
        continue
    rows = []                                      # (effective indent, key, value, item start)
    for ln in text:
        if not ln.strip() or ln.lstrip().startswith("#"):
            rows.append(None); continue
        ind = len(ln) - len(ln.lstrip(" "))
        s = ln.strip(); item = False
        if s.startswith("- "):
            item = True; s = s[2:].lstrip(); ind += 2
        m = re.match(r'([^:\s][^:]*?):(?:\s+(.*))?$', s)
        key, val = (m.group(1).strip().strip('"\''), (m.group(2) or "").strip()) if m and not s.startswith(("http:", "https:")) else (None, s)
        rows.append((ind, key, val, item))
    for i, r in enumerate(rows):
        if not r or not r[2]:
            continue
        for u in URL.finditer(r[2]):
            ind = r[0]; name = None; model = None
            j = i                                  # siblings above, inside the same block
            while j >= 0:
                q = rows[j]
                if q:
                    if q[0] < ind: break
                    if q[0] == ind:
                        if q[1] in NAMEKEYS and q[2]: name = name or q[2].strip('"\'')
                        if q[1] in ("model", "default") and q[2]: model = model or q[2].strip('"\'')
                        if q[3]: break
                j -= 1
            j = i + 1                              # siblings below
            while j < len(rows):
                q = rows[j]
                if q:
                    if q[0] < ind or (q[0] == ind and q[3]): break
                    if q[0] == ind:
                        if q[1] in NAMEKEYS and q[2]: name = name or q[2].strip('"\'')
                        if q[1] in ("model", "default") and q[2]: model = model or q[2].strip('"\'')
                j += 1
            path_keys, lvl = [], ind               # parent keys
            for q in reversed(rows[:i]):
                if q and q[0] < lvl and q[1]:
                    path_keys.insert(0, q[1]); lvl = q[0]
                    if lvl == 0: break
            label = name or (".".join(path_keys) if path_keys else (r[1] or ""))
            if label == "model": label = "main model"
            if model and model not in label:
                label += " (" + model.rsplit("/", 1)[-1] + ")"
            add(u.group(2), label)
cands = []
for one in [x for x in last.split("|") if x]:
    m = URL.match(one if "://" in one else "http://" + one)
    if m:
        h = m.group(2).lower()
        e = found.pop(h, None)
        cands.append({"addr": one, "labels": (e["labels"] if e else []) + ["your last install"]})
for h, e in found.items():
    cands.append({"addr": "http://%s:8090" % e["host"], "labels": e["labels"]})
NOPROXY = urllib.request.build_opener(urllib.request.ProxyHandler({}))   # the helper is local: no http_proxy
def probe(c):
    try:
        with NOPROXY.open(c["addr"].rstrip("/") + "/status", timeout=3) as r:
            d = json.load(r)
        names = [m.get("short") or m.get("name", "?") for m in d.get("models", [])]
        c["ok"] = True
        c["note"] = "MSMS ready: %s, %d model%s%s" % (d.get("engine", "MLX"), len(names), "" if len(names) == 1 else "s",
                                                     (" (" + ", ".join(names[:3]) + (", ..." if len(names) > 3 else "") + ")") if names else "")
    except Exception:
        c["ok"] = False
        c["note"] = "no MSMS helper answering yet"
    return c
with cf.ThreadPoolExecutor(8) as ex:
    cands = list(ex.map(probe, cands))
for c in cands:
    print("%s\t%s\t%s\t%s" % (c["addr"], ", ".join(c["labels"]) or "-", "1" if c["ok"] else "0", c["note"]))
PYSCAN

# ---- pick the server(s) and check they answer ----
host_of() { printf '%s' "$1" | sed -E 's#^[a-z]+://##; s#[:/].*$##'; }
name_of() {   # "Venus (gemma), your last install" -> "Venus"
  local n="${1%%,*}"; n="${n%% (*}"
  case "$n" in ""|-|"your last install") n=$(host_of "$2") ;; esac
  printf '%s' "$n"
}
say ""
say "  MSMS talks to a small helper on the machine running your models (MLX or llama.cpp), on port 8090."
say "  Checking the model servers in your Hermes settings..."
while true; do
  ADDRS=(); LABELS=(); LINES=(); DEF=""; LASTP=""
  while IFS=$'\t' read -r a l ok note; do
    [ -n "$a" ] || continue
    ADDRS+=("$a"); LABELS+=("$l")
    case "$l" in *"your last install"*) LASTP="${LASTP:+$LASTP,}${#ADDRS[@]}" ;; esac
    if [ "$ok" = 1 ]; then LINES+=("\033[1m$l\033[0m  -  $a  -  \033[32m$note\033[0m"); [ -z "$DEF" ] && DEF=${#ADDRS[@]}
    else LINES+=("\033[1m$l\033[0m  -  $a  -  \033[33m$note\033[0m"); fi
  done < <(python3 -I -c "$SCAN" "$OLD" "${HFILES[@]}" 2>/dev/null || true)
  N=$(( ${#ADDRS[@]} + 1 ))
  SEL_URL=(); SEL_NAME=()
  if [ ${#ADDRS[@]} -gt 0 ]; then
    say ""
    say "  Which model server(s) should the widget show?"
    for i in "${!LINES[@]}"; do say "    $((i + 1))) ${LINES[$i]}"; done
    say "    $N) Enter a port or address manually"
    say ""
    say "  Type ONE number for one server, or SEVERAL numbers separated by commas for several:"
    say "    1,3      = servers 1 and 3"
    say "    1,2,3,4  = servers 1, 2, 3 and 4"
    say "  Each server gets its own pill, stacked one under the other."
    C=$(ask "  Your choice" "${LASTP:-${DEF:-1}}")
    C=$(printf '%s' "$C" | tr -d ' ' | tr ';' ',')
    BAD=n; PICKS=(); SEEN=","
    IFS=',' read -r -a RAWP <<< "$C"
    for p in "${RAWP[@]}"; do
      [ -n "$p" ] || continue
      case "$p" in *[!0-9]*) BAD=y; break ;; esac
      if [ "$p" -lt 1 ] || [ "$p" -gt "$N" ]; then BAD=y; break; fi
      case "$SEEN" in *",$p,"*) continue ;; esac
      SEEN="$SEEN$p,"; PICKS+=("$p")
    done
    if [ "$BAD" = y ] || [ ${#PICKS[@]} -eq 0 ]; then say "  \033[33mType numbers from 1 to $N, separated by commas (for example 1,3).\033[0m"; continue; fi
  else
    say "  No model server addresses were found in Hermes's settings."
    PICKS=("$N")
  fi
  for p in "${PICKS[@]}"; do
    if [ "$p" -eq "$N" ]; then
      # a bare port uses the host Hermes already knows (a Tailscale address if there is one)
      KH=""
      for a in ${ADDRS[@]+"${ADDRS[@]}"}; do h=$(host_of "$a"); case "$h" in 100.*) KH="$h"; break ;; esac; [ -z "$KH" ] && KH="$h"; done
      if [ -n "$KH" ]; then
        printf '  Type the helper port (it uses %s), or a full address. Several: separate with commas (e.g. 8090, 8091): ' "$KH" > "$TTY"
      else
        printf '  Type the helper address, or several separated by commas (for example: 192.168.1.20, my-pc.local:8090): ' > "$TTY"
      fi
      read -r IN < "$TTY" || IN=""
      IFS=',' read -r -a MAN <<< "$(printf '%s' "$IN" | tr -d ' ')"
      for m in ${MAN[@]+"${MAN[@]}"}; do
        [ -n "$m" ] || continue
        case "$m" in *[!0-9]*) ;; *) [ -n "$KH" ] && m="$KH:$m" ;; esac
        u=$(normalize "$m"); SEL_URL+=("$u"); SEL_NAME+=("$(host_of "$u")")
      done
    else
      SEL_URL+=("$(normalize "${ADDRS[$((p - 1))]}")"); SEL_NAME+=("$(name_of "${LABELS[$((p - 1))]}" "${ADDRS[$((p - 1))]}")")
    fi
  done
  [ ${#SEL_URL[@]} -gt 0 ] || continue
  # check each one answers
  OK_URL=(); OK_NAME=(); MISS_URL=(); MISS_NAME=()
  for i in "${!SEL_URL[@]}"; do
    u="${SEL_URL[$i]}"
    RC=0; OUT=$(curl -fsS -m 6 --noproxy '*' "$u/status" 2>/dev/null) || RC=$?
    if [ $RC -eq 0 ]; then
      SUMMARY=$(printf '%s' "$OUT" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("engine", "MLX")+" is "+d["server"]+", models: "+", ".join(m.get("short") or m["name"] for m in d["models"]))' 2>/dev/null || echo "connected")
      say "  \033[32mConnected to ${SEL_NAME[$i]} ($u): $SUMMARY\033[0m"
      OK_URL+=("$u"); OK_NAME+=("${SEL_NAME[$i]}")
    else
      say "  \033[33mCan't reach ${SEL_NAME[$i]} ($u/status)\033[0m"
      case $RC in
        6)  say "    The name $(host_of "$u") can't be looked up from here: use the PC's IP address instead (shown at the end of the server install)." ;;
        7)  say "    The PC answered but nothing listens on that port for this address: re-run the server install there and pick \"all networks of this PC\"." ;;
        28) say "    No answer at all: usually Windows Firewall on the PC. Re-run the server install there and say yes to the firewall question." ;;
      esac
      MISS_URL+=("$u"); MISS_NAME+=("${SEL_NAME[$i]}")
    fi
  done
  if [ ${#MISS_URL[@]} -gt 0 ]; then
    say "  Install the MSMS server part on that machine first: https://github.com/mohanad-bahshwan/MSMS#1-on-the-machine-running-your-models"
    if yesno "  Keep the one(s) that didn't answer anyway? (their pill shows 'unreachable' until the helper is installed)" n; then
      OK_URL+=("${MISS_URL[@]}"); OK_NAME+=("${MISS_NAME[@]}")
    fi
  fi
  if [ ${#OK_URL[@]} -eq 0 ]; then
    yesno "  Pick again?" y && continue
    OK_URL=("${SEL_URL[@]}"); OK_NAME=("${SEL_NAME[@]}")
  fi
  break
done
SERVER="${OK_URL[0]}"
if [ ${#OK_URL[@]} -eq 1 ]; then OK_NAME=(""); fi   # one server: the pill shows just the engine, as before

# ---- follow Hermes? ----
FOLLOW=false; GATEWAY=false
if [ "$HERMES_FOUND" = y ]; then
  say ""
  if yesno "  Show the widget only while Hermes is running (appears with Hermes, disappears when it stops)?" y; then
    FOLLOW=true
    say "  Hermes also has a background gateway that may run all the time."
    yesno "  Count the gateway as 'Hermes running' too? (No = only the Hermes CLI or app you open)" n && GATEWAY=true
  fi
else
  say "  Hermes wasn't found here, so the widget will always be shown."
fi

# ---- install ----
mkdir -p "$DIR" "$(dirname "$APP")" "$(dirname "$AUTO")" "$(dirname "$CFG")"
stop_running; remove_legacy
curl -fsSL "$RAW/clients/linux/hmms.py" -o "$DIR/hmms.py"
chmod +x "$DIR/hmms.py"
SRVARGS=(); for i in "${!OK_URL[@]}"; do SRVARGS+=("${OK_URL[$i]}" "${OK_NAME[$i]:-}"); done
python3 - "$CFG" "$FOLLOW" "$GATEWAY" "${SRVARGS[@]}" <<'PY'
import json, sys
path, follow, gateway = sys.argv[1:4]
pairs = sys.argv[4:]
servers = [{"url": pairs[i], "name": pairs[i + 1]} for i in range(0, len(pairs), 2)]
try:
    cfg = json.load(open(path))
except Exception:
    cfg = {}
cfg.update(server=servers[0]["url"], servers=servers, follow_hermes=(follow == "true"), hermes_gateway=(gateway == "true"))
json.dump(cfg, open(path, "w"), indent=1)
PY
# drop pill positions of servers no longer listed
for f in "$(dirname "$CFG")"/config-slot*.json; do
  [ -e "$f" ] || continue
  n=$(basename "$f" .json); n=${n#config-slot}
  [ "$n" -ge ${#OK_URL[@]} ] 2>/dev/null && rm -f "$f"
done

for f in "$APP" "$AUTO"; do
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=MSMS
Comment=Model Server Memory Status: live / offloaded LEDs for your MLX or llama.cpp models
Exec=python3 $DIR/hmms.py
Icon=dialog-information
Terminal=false
Categories=Utility;
X-GNOME-Autostart-enabled=true
EOF
done

nohup python3 "$DIR/hmms.py" >/dev/null 2>&1 &
say ""
if [ "$FOLLOW" = true ]; then say "  \033[32mInstalled. MSMS starts at login and shows itself whenever Hermes runs.\033[0m"
else say "  \033[32mInstalled. MSMS starts at login and is showing now.\033[0m"; fi
say "  Run the same line again to change these answers or to update."
say "  Remove it:  curl -fsSL $RAW/clients/linux/install.sh | bash -s -- --uninstall"
say ""
