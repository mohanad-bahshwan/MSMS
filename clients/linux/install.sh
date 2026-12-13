#!/usr/bin/env bash
# HMMS (Hermes MLX Model Status) installer for Linux. Run it on the machine where you use Hermes:
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/linux/install.sh | bash
# Uninstall:
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/linux/install.sh | bash -s -- --uninstall
set -euo pipefail
RAW="https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main"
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
  stop_running; remove_legacy; rm -rf "$DIR" "$APP" "$AUTO" "$(dirname "$CFG")"; say "HMMS removed."; exit 0
fi

say ""
say "  \033[36mHMMS  -  Hermes MLX Model Status\033[0m"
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
  say "  HMMS needs GTK 3 bindings for Python:\n    $CMD"
  if yesno "  Install them now?" y; then eval "$CMD"; else say "  Run the command above, then this installer again."; exit 1; fi
  have_deps || { say "GTK bindings still missing." >&2; exit 1; }
fi

# ---- find Hermes and the model server it uses ----
GUESS=""; SOURCE=""; HERMES_FOUND=n
for h in "${HERMES_HOME:-}" "$HOME/.hermes" "${XDG_CONFIG_HOME:-$HOME/.config}/hermes" "$HOME/.local/share/hermes"; do
  if [ -n "$h" ] && [ -f "$h/config.yaml" ]; then
    HERMES_FOUND=y
    say "  Found Hermes settings in $h"
    host=$(grep -Eo 'base_url:[[:space:]]*["'"'"']?https?://[^/[:space:]"'"'"':]+' "$h/config.yaml" | head -1 | grep -Eo 'https?://.*' || true)
    if [ -n "$host" ]; then GUESS="$host:8090"; SOURCE="from your Hermes settings"; say "  Hermes uses the model server at $host"; fi
    break
  fi
done
command -v hermes >/dev/null && HERMES_FOUND=y
if [ -f "$CFG" ]; then
  OLD=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("server") or "")' "$CFG" 2>/dev/null || true)
  if [ -n "$OLD" ]; then GUESS="$OLD"; SOURCE="from your last install"; fi
fi

normalize() {
  local s="${1%/}"
  case "$s" in http://*|https://*) ;; *) s="http://$s" ;; esac
  echo "$s" | grep -Eq ':[0-9]+$' || s="$s:8090"
  echo "$s"
}

# ---- ask for the server and check it answers ----
say ""
say "  HMMS talks to a small helper on the machine running your models (MLX or llama.cpp), on port 8090."
while true; do
  IN=""
  if [ -n "$GUESS" ]; then
    say "  Suggested helper address ($SOURCE):"
    say "    \033[1m$GUESS\033[0m"
    if yesno "  Use this address?" y; then IN="$GUESS"; fi
  fi
  if [ -z "$IN" ]; then
    printf '  Type the helper address (for example: http://my-mac.local:8090): ' > "$TTY"
    read -r IN < "$TTY" || IN=""
    if [ -z "$IN" ]; then continue; fi
  fi
  SERVER=$(normalize "$IN")
  if OUT=$(curl -fsS -m 6 "$SERVER/status" 2>/dev/null); then
    SUMMARY=$(printf '%s' "$OUT" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("engine", "MLX")+" is "+d["server"]+", models: "+", ".join(m.get("short") or m["name"] for m in d["models"]))' 2>/dev/null || echo "connected")
    say "  \033[32mConnected: $SUMMARY\033[0m"
    break
  fi
  say "  \033[33mCan't reach $SERVER/status\033[0m"
  say "  Is the HMMS server part installed on the machine running your models? See https://github.com/mohanad-bahshwan/HMMS#1-on-the-machine-running-your-models"
  yesno "  Type a different address?" y || break
  GUESS=""
done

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
python3 - "$CFG" "$SERVER" "$FOLLOW" "$GATEWAY" <<'PY'
import json, sys
path, server, follow, gateway = sys.argv[1:]
try:
    cfg = json.load(open(path))
except Exception:
    cfg = {}
cfg.update(server=server, follow_hermes=(follow == "true"), hermes_gateway=(gateway == "true"))
json.dump(cfg, open(path, "w"), indent=1)
PY

for f in "$APP" "$AUTO"; do
  cat > "$f" <<EOF
[Desktop Entry]
Type=Application
Name=HMMS
Comment=Hermes MLX Model Status: live / offloaded LEDs for your MLX or llama.cpp models
Exec=python3 $DIR/hmms.py
Icon=dialog-information
Terminal=false
Categories=Utility;
X-GNOME-Autostart-enabled=true
EOF
done

nohup python3 "$DIR/hmms.py" >/dev/null 2>&1 &
say ""
if [ "$FOLLOW" = true ]; then say "  \033[32mInstalled. HMMS starts at login and shows itself whenever Hermes runs.\033[0m"
else say "  \033[32mInstalled. HMMS starts at login and is showing now.\033[0m"; fi
say "  Run the same line again to change these answers or to update."
say "  Remove it:  curl -fsSL $RAW/clients/linux/install.sh | bash -s -- --uninstall"
say ""
