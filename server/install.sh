#!/usr/bin/env bash
# HMMS (Hermes MLX Model Status): the server part, for the Mac (Apple Silicon) that runs MLX.
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash
# Uninstall (puts back the MLX launch agent it replaced, if any):
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash -s -- --uninstall
#
# Installs into ~/.hmms:
#   mlx_server_wrapped.py  runs mlx_lm.server unchanged and records which model is loaded, load progress,
#                          prompt reading / writing speed, and refuses models too big for this Mac
#   status_server.py       the HMMS helper (port 8090) the widgets talk to
# and two launch agents: io.hmms.mlxserver and io.hmms.helper.
set -euo pipefail
RAW="https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main"
HM="$HOME/.hmms"
LA="$HOME/Library/LaunchAgents"
MLX_LABEL="io.hmms.mlxserver"
HELPER_LABEL="io.hmms.helper"
DOMAIN="gui/$(id -u)"
TTY=/dev/tty

say()   { printf '%b\n' "$*"; }
die()   { say "  \033[31m$*\033[0m" >&2; exit 1; }
ask()   { local a; printf '%s [%s] ' "$1" "$2" > "$TTY"; read -r a < "$TTY" || a=""; echo "${a:-$2}"; }
yesno() { local a; printf '%s (%s) ' "$1" "$([ "$2" = y ] && echo Y/n || echo y/N)" > "$TTY"; read -r a < "$TTY" || a=""
          a="${a:-$2}"; case "$a" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac; }
agent_out() { launchctl bootout "$DOMAIN/$1" 2>/dev/null || true; }
agent_in()  { local i; for i in 1 2 3 4 5; do launchctl bootstrap "$DOMAIN" "$LA/$1.plist" 2>/dev/null && return 0; sleep 1; done; return 1; }

[ "$(uname -s)" = Darwin ] || die "The HMMS server part runs on macOS (it sits next to MLX). For the widget, use the Windows or Linux installer."
[ "$(uname -m)" = arm64 ]  || die "MLX needs an Apple Silicon Mac."

if [ "${1:-}" = "--uninstall" ]; then
  agent_out "$HELPER_LABEL"; agent_out "$MLX_LABEL"
  rm -f "$LA/$HELPER_LABEL.plist" "$LA/$MLX_LABEL.plist"
  for f in "$LA"/*.plist.hmms-disabled; do
    [ -e "$f" ] || continue
    orig="${f%.hmms-disabled}"; mv "$f" "$orig"
    launchctl bootstrap "$DOMAIN" "$orig" 2>/dev/null || true
    say "  Restored your MLX launch agent: $(basename "$orig")"
  done
  rm -rf "$HM"
  say "HMMS server part removed."
  exit 0
fi

say ""
say "  \033[36mHMMS  -  Hermes MLX Model Status  (server part)\033[0m"
say "  Runs your mlx_lm.server through HMMS and starts the helper the widgets talk to."
say ""

# ---- an existing launch agent that runs mlx_lm.server? reuse its settings ----
EXISTING=""; PY=""; MODEL=""; HOST=""; PORT=""; EXTRA=""
for f in "$LA"/*.plist; do
  [ -e "$f" ] || continue
  case "$(basename "$f")" in "$MLX_LABEL.plist"|"$HELPER_LABEL.plist") continue ;; esac
  if grep -q "mlx_lm" "$f" 2>/dev/null; then EXISTING="$f"; break; fi
done
if [ -n "$EXISTING" ]; then
  say "  Found your MLX launch agent: $(basename "$EXISTING")"
  PARSED=$(plutil -convert json -o - "$EXISTING" | /usr/bin/python3 -c '
import json, sys, shlex
args = json.load(sys.stdin).get("ProgramArguments", [])
py, model, host, port, extra, i = "", "", "", "", [], 0
if args and args[0].endswith("python") or (args and "python" in args[0].split("/")[-1]):
    py = args[0]; args = args[1:]
if args and "mlx_lm" in args[0] and not py:
    try:
        first = open(args[0]).readline()
        py = first[2:].strip() if first.startswith("#!") else ""
    except Exception:
        pass
rest = args[1:] if args and ("mlx_lm" in args[0] or args[0] == "-m") else args
if rest[:1] == ["mlx_lm.server"]: rest = rest[1:]
while i < len(rest):
    a = rest[i]
    if a in ("--model", "--host", "--port") and i + 1 < len(rest):
        v = rest[i + 1]
        model, host, port = (v, host, port) if a == "--model" else (model, v, port) if a == "--host" else (model, host, v)
        i += 2; continue
    extra.append(a); i += 1
print(shlex.quote(py), shlex.quote(model), shlex.quote(host), shlex.quote(port), shlex.quote(" ".join(extra)))
' 2>/dev/null || true)
  if [ -n "$PARSED" ]; then eval "set -- $PARSED"; PY="$1"; MODEL="$2"; HOST="$3"; PORT="$4"; EXTRA="$5"; fi
fi

# ---- Python with mlx-lm ----
if [ -z "$PY" ] && command -v mlx_lm.server >/dev/null; then
  PY=$(head -1 "$(command -v mlx_lm.server)" | sed 's/^#!//')
fi
if [ -z "$PY" ] || ! "$PY" -c "import mlx_lm" 2>/dev/null; then
  say "  No Python with mlx-lm was found."
  if yesno "  Create one in ~/.hmms/venv and install mlx-lm there?" y; then
    command -v python3 >/dev/null || die "python3 is needed (install it from python.org or with Homebrew)."
    mkdir -p "$HM"; python3 -m venv "$HM/venv"; "$HM/venv/bin/pip" install -q --upgrade pip mlx-lm
    PY="$HM/venv/bin/python3"
  else
    die "Install mlx-lm (pip install mlx-lm), then run this again."
  fi
fi
say "  Python with mlx-lm: $PY ($("$PY" -c 'import mlx_lm; print("mlx-lm", mlx_lm.__version__)' 2>/dev/null || echo ok))"

# ---- settings ----
if [ -z "$HOST" ]; then
  TS=""
  for t in tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
    command -v "$t" >/dev/null 2>&1 && TS=$("$t" ip -4 2>/dev/null | head -1) && [ -n "$TS" ] && break
  done
  HOST="${TS:-$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo 127.0.0.1)}"
fi
say ""
say "  The address must be reachable from the PCs running Hermes (a Tailscale or LAN address)."
say "  Anyone who can reach it can see and switch your models, so don't use a public address."
MODEL=$(ask "  Default model (Hugging Face id)" "${MODEL:-mlx-community/Qwen2.5-7B-Instruct-4bit}")
HOST=$(ask "  Address to listen on" "$HOST")
PORT=$(ask "  MLX server port" "${PORT:-8080}")
HPORT=$(ask "  HMMS helper port" "8090")

# ---- files ----
mkdir -p "$HM" "$LA"
curl -fsSL "$RAW/server/mlx_server_wrapped.py" -o "$HM/mlx_server_wrapped.py"
curl -fsSL "$RAW/server/status_server.py" -o "$HM/status_server.py"

# ---- take over the existing agent (kept as a backup) ----
if [ -n "$EXISTING" ]; then
  say ""
  say "  HMMS will run MLX in place of $(basename "$EXISTING") (same model, address and port)."
  if yesno "  Replace it? (your original is kept and restored on uninstall)" y; then
    agent_out "$(basename "$EXISTING" .plist)"
    mv "$EXISTING" "$EXISTING.hmms-disabled"
  else
    die "Stopped: two MLX servers can't share one port. Run again when ready."
  fi
fi
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1 && ! launchctl print "$DOMAIN/$MLX_LABEL" >/dev/null 2>&1; then
  sleep 2
  lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1 && die "Something else is already using port $PORT. Stop it (or pick another port), then run again."
fi

# ---- launch agents ----
xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
EXTRA_XML=""
for a in $EXTRA; do EXTRA_XML="$EXTRA_XML<string>$(xml "$a")</string>"; done
ENV_XML="<key>EnvironmentVariables</key><dict>
    <key>HMMS_HOST</key><string>$(xml "$HOST")</string>
    <key>HMMS_PORT</key><string>$HPORT</string>
    <key>HMMS_MLX_URL</key><string>http://$(xml "$HOST"):$PORT</string>
    <key>HMMS_MLX_LABEL</key><string>$MLX_LABEL</string>
  </dict>"
cat > "$LA/$MLX_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$MLX_LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$(xml "$PY")</string><string>$HM/mlx_server_wrapped.py</string>
    <string>--model</string><string>$(xml "$MODEL")</string>
    <string>--host</string><string>$(xml "$HOST")</string>
    <string>--port</string><string>$PORT</string>$EXTRA_XML
  </array>
  $ENV_XML
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HM/mlx-server.log</string>
  <key>StandardErrorPath</key><string>$HM/mlx-server.log</string>
</dict></plist>
EOF
cat > "$LA/$HELPER_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$HELPER_LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$(xml "$PY")</string><string>$HM/status_server.py</string>
  </array>
  $ENV_XML
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HM/helper.log</string>
  <key>StandardErrorPath</key><string>$HM/helper.log</string>
</dict></plist>
EOF
plutil -lint "$LA/$MLX_LABEL.plist" "$LA/$HELPER_LABEL.plist" >/dev/null || die "Couldn't write valid launch agents."
agent_out "$HELPER_LABEL"; agent_out "$MLX_LABEL"
agent_in "$MLX_LABEL" || die "Couldn't start $MLX_LABEL. See $HM/mlx-server.log"
agent_in "$HELPER_LABEL" || die "Couldn't start $HELPER_LABEL. See $HM/helper.log"

# ---- wait until it answers ----
say ""
printf "  Starting MLX and loading %s " "$MODEL"
OK=""
for i in $(seq 1 90); do
  if S=$(curl -fsS -m 2 "http://$HOST:$HPORT/status" 2>/dev/null) && printf '%s' "$S" | grep -q '"live"'; then OK=1; break; fi
  printf "."; sleep 2
done
say ""
if [ -n "$OK" ]; then say "  \033[32mHMMS server part is running: $MODEL is live.\033[0m"
else say "  \033[33mInstalled, but the model isn't live yet (large models take a while). Logs: $HM/mlx-server.log\033[0m"; fi
say ""
say "  Point Hermes at:      http://$HOST:$PORT/v1"
say "  HMMS helper address:  http://$HOST:$HPORT"
say ""
say "  Now, on each PC where you use Hermes, run ONE line:"
say "    Windows (PowerShell):  irm $RAW/clients/windows/install.ps1 | iex"
say "    Linux:                 curl -fsSL $RAW/clients/linux/install.sh | bash"
say ""
