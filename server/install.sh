#!/usr/bin/env bash
# HMMS (Hermes MLX Model Status): the server part, for the machine that runs MLX.
# Works wherever MLX runs:
#   macOS on Apple Silicon (Metal)                 -> launch agents
#   Linux with an NVIDIA GPU (CUDA) or CPU only    -> systemd user services
#   Linux without systemd (WSL, containers, ...)   -> the HMMS helper supervises MLX itself
#
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash
# Uninstall (puts back the MLX service it replaced, if any):
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash -s -- --uninstall
#
# Installs into ~/.hmms:
#   mlx_server_wrapped.py  runs mlx_lm.server unchanged and records which model is loaded, load progress,
#                          prompt reading / writing speed, and refuses models too big for this machine
#   status_server.py       the HMMS helper (port 8090) the widgets talk to
set -euo pipefail
RAW="https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main"
HM="$HOME/.hmms"
OS="$(uname -s)"
TTY=/dev/tty
# macOS
LA="$HOME/Library/LaunchAgents"; MLX_LABEL="io.hmms.mlxserver"; HELPER_LABEL="io.hmms.helper"; DOMAIN="gui/$(id -u)"
# Linux
SU="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"; MLX_UNIT="hmms-mlx.service"; HELPER_UNIT="hmms-helper.service"

say()   { printf '%b\n' "$*"; }
die()   { say "  \033[31m$*\033[0m" >&2; exit 1; }
ask()   { local a; printf '%s [%s] ' "$1" "$2" > "$TTY"; read -r a < "$TTY" || a=""; echo "${a:-$2}"; }
yesno() { local a; printf '%s (%s) ' "$1" "$([ "$2" = y ] && echo Y/n || echo y/N)" > "$TTY"; read -r a < "$TTY" || a=""
          a="${a:-$2}"; case "$a" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac; }
agent_out() { launchctl bootout "$DOMAIN/$1" 2>/dev/null || true; }
agent_in()  { local i; for i in 1 2 3 4 5; do launchctl bootstrap "$DOMAIN" "$LA/$1.plist" 2>/dev/null && return 0; sleep 1; done; return 1; }
has_systemd_user() { command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; }
xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
port_busy() {
  if command -v lsof >/dev/null; then lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
  elif command -v ss >/dev/null; then ss -ltn "sport = :$1" 2>/dev/null | grep -q LISTEN
  else return 1; fi
}

case "$OS" in
  Darwin) [ "$(uname -m)" = arm64 ] || die "MLX on macOS needs an Apple Silicon Mac." ;;
  Linux)  ;;
  *) die "MLX runs on macOS (Apple Silicon) and Linux. On Windows, run this inside WSL (Ubuntu)." ;;
esac

# ======================= uninstall =======================
if [ "${1:-}" = "--uninstall" ]; then
  if [ "$OS" = Darwin ]; then
    agent_out "$HELPER_LABEL"; agent_out "$MLX_LABEL"
    rm -f "$LA/$HELPER_LABEL.plist" "$LA/$MLX_LABEL.plist"
    for f in "$LA"/*.plist.hmms-disabled; do
      [ -e "$f" ] || continue
      orig="${f%.hmms-disabled}"; mv "$f" "$orig"
      launchctl bootstrap "$DOMAIN" "$orig" 2>/dev/null || true
      say "  Restored your MLX launch agent: $(basename "$orig")"
    done
  else
    if has_systemd_user; then
      systemctl --user disable --now "$HELPER_UNIT" "$MLX_UNIT" 2>/dev/null || true
      rm -f "$SU/$HELPER_UNIT" "$SU/$MLX_UNIT"
      for f in "$SU"/*.service.hmms-disabled; do
        [ -e "$f" ] || continue
        orig="${f%.hmms-disabled}"; mv "$f" "$orig"
        systemctl --user daemon-reload; systemctl --user enable --now "$(basename "$orig")" 2>/dev/null || true
        say "  Restored your MLX service: $(basename "$orig")"
      done
      systemctl --user daemon-reload 2>/dev/null || true
    fi
    pkill -f "$HM/status_server.py" 2>/dev/null || true
    pkill -f "$HM/mlx_server_wrapped.py" 2>/dev/null || true
    if command -v crontab >/dev/null; then (crontab -l 2>/dev/null | grep -v "$HM/start.sh") | crontab - 2>/dev/null || true; fi
  fi
  rm -rf "$HM"
  say "HMMS server part removed."
  exit 0
fi

say ""
say "  \033[36mHMMS  -  Hermes MLX Model Status  (server part)\033[0m"
say "  Runs your mlx_lm.server through HMMS and starts the helper the widgets talk to."
say ""

# ======================= an existing MLX service? reuse its settings =======================
EXISTING=""; PY=""; MODEL=""; HOST=""; PORT=""; EXTRA=""
PARSE_ARGS='
import json, sys, shlex
args = json.loads(sys.stdin.read())
py, model, host, port, extra, i = "", "", "", "", [], 0
if args and "python" in args[0].split("/")[-1]:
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
'
PYTHON_ANY="$(command -v python3 || echo /usr/bin/python3)"
if [ "$OS" = Darwin ]; then
  for f in "$LA"/*.plist; do
    [ -e "$f" ] || continue
    case "$(basename "$f")" in "$MLX_LABEL.plist"|"$HELPER_LABEL.plist") continue ;; esac
    if grep -q "mlx_lm" "$f" 2>/dev/null; then EXISTING="$f"; break; fi
  done
  if [ -n "$EXISTING" ]; then
    PARSED=$(plutil -convert json -o - "$EXISTING" | "$PYTHON_ANY" -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("ProgramArguments", [])))' 2>/dev/null \
             | "$PYTHON_ANY" -c "$PARSE_ARGS" 2>/dev/null || true)
  fi
else
  if [ -d "$SU" ]; then
    for f in "$SU"/*.service; do
      [ -e "$f" ] || continue
      case "$(basename "$f")" in "$MLX_UNIT"|"$HELPER_UNIT") continue ;; esac
      if grep -q "mlx_lm" "$f" 2>/dev/null; then EXISTING="$f"; break; fi
    done
  fi
  if [ -n "$EXISTING" ]; then
    PARSED=$(grep -m1 '^ExecStart=' "$EXISTING" | sed 's/^ExecStart=//' \
             | "$PYTHON_ANY" -c 'import json,shlex,sys; print(json.dumps(shlex.split(sys.stdin.read())))' 2>/dev/null \
             | "$PYTHON_ANY" -c "$PARSE_ARGS" 2>/dev/null || true)
  fi
fi
if [ -n "$EXISTING" ]; then
  say "  Found your MLX service: $(basename "$EXISTING")"
  if [ -n "${PARSED:-}" ]; then eval "set -- $PARSED"; PY="$1"; MODEL="$2"; HOST="$3"; PORT="$4"; EXTRA="$5"; fi
fi

# ======================= Python with mlx-lm =======================
if [ -z "$PY" ] && command -v mlx_lm.server >/dev/null; then
  PY=$(head -1 "$(command -v mlx_lm.server)" | sed 's/^#!//')
fi
if [ -z "$PY" ] || ! "$PY" -c "import mlx_lm" 2>/dev/null; then
  say "  No Python with mlx-lm was found."
  if [ "$OS" = Linux ]; then
    if command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null 2>&1; then BACKEND="mlx[cuda]"; say "  NVIDIA GPU found: MLX will use CUDA."
    else BACKEND="mlx[cpu]"; say "  No NVIDIA GPU found: MLX will run on the CPU (slow for big models)."; fi
  else BACKEND="mlx"; fi
  if yesno "  Create one in ~/.hmms/venv and install mlx-lm there?" y; then
    command -v python3 >/dev/null || die "python3 is needed. Install it with your package manager, then run this again."
    mkdir -p "$HM"
    python3 -m venv "$HM/venv" || die "Couldn't create a virtual environment (on Debian/Ubuntu: sudo apt install python3-venv)."
    "$HM/venv/bin/pip" install -q --upgrade pip
    "$HM/venv/bin/pip" install -q "$BACKEND" mlx-lm || "$HM/venv/bin/pip" install -q mlx-lm || die "Couldn't install mlx-lm."
    PY="$HM/venv/bin/python3"
  else
    die "Install mlx-lm (pip install mlx-lm; on Linux also mlx[cuda] or mlx[cpu]), then run this again."
  fi
fi
say "  Python with mlx-lm: $PY ($("$PY" -c 'import mlx_lm; print("mlx-lm", mlx_lm.__version__)' 2>/dev/null || echo ok))"
DEV=$("$PY" -c 'import mlx.core as mx
try:
    i = mx.device_info(); print(i.get("device_name") or mx.default_device(), "-", round(int(i.get("memory_size", 0)) / 2**30), "GB")
except Exception:
    print(mx.default_device())' 2>/dev/null || true)
[ -n "$DEV" ] && say "  MLX device: $DEV"

# ======================= settings =======================
if [ -z "$HOST" ]; then
  TS=""
  for t in tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
    if command -v "$t" >/dev/null 2>&1; then TS=$("$t" ip -4 2>/dev/null | head -1 || true); [ -n "$TS" ] && break; fi
  done
  if [ -z "$TS" ]; then
    if [ "$OS" = Darwin ]; then TS=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)
    else TS=$(hostname -I 2>/dev/null | awk '{print $1}' || true); fi
  fi
  HOST="${TS:-127.0.0.1}"
fi
say ""
say "  The address must be reachable from the PCs running Hermes (a Tailscale or LAN address)."
say "  Anyone who can reach it can see and switch your models, so don't use a public address."
MODEL=$(ask "  Default model (Hugging Face id)" "${MODEL:-mlx-community/Qwen2.5-7B-Instruct-4bit}")
HOST=$(ask "  Address to listen on" "$HOST")
PORT=$(ask "  MLX server port" "${PORT:-8080}")
HPORT=$(ask "  HMMS helper port" "8090")

# ======================= files =======================
mkdir -p "$HM"
curl -fsSL "$RAW/server/mlx_server_wrapped.py" -o "$HM/mlx_server_wrapped.py"
curl -fsSL "$RAW/server/status_server.py" -o "$HM/status_server.py"
# the MLX command, as a list (used by supervisor mode; kept for reference otherwise)
"$PY" - "$HM/mlx-cmd.json" "$PY" "$HM/mlx_server_wrapped.py" "$MODEL" "$HOST" "$PORT" "$EXTRA" <<'PY'
import json, shlex, sys
out, py, wrapper, model, host, port, extra = sys.argv[1:]
json.dump([py, wrapper, "--model", model, "--host", host, "--port", port] + shlex.split(extra), open(out, "w"))
PY

# ======================= take over the existing service (kept as a backup) =======================
if [ -n "$EXISTING" ]; then
  say ""
  say "  HMMS will run MLX in place of $(basename "$EXISTING") (same model, address and port)."
  if yesno "  Replace it? (your original is kept and restored on uninstall)" y; then
    if [ "$OS" = Darwin ]; then agent_out "$(basename "$EXISTING" .plist)"
    else systemctl --user disable --now "$(basename "$EXISTING")" 2>/dev/null || true; fi
    mv "$EXISTING" "$EXISTING.hmms-disabled"
  else
    die "Stopped: two MLX servers can't share one port. Run again when ready."
  fi
fi

MANAGER=""
if [ "$OS" = Darwin ]; then MANAGER=launchd
elif has_systemd_user; then MANAGER=systemd
else MANAGER=supervisor; fi

# a stray MLX server on the port (not ours)?
OURS_RUNNING=n
case "$MANAGER" in
  launchd)    launchctl print "$DOMAIN/$MLX_LABEL" >/dev/null 2>&1 && OURS_RUNNING=y ;;
  systemd)    systemctl --user is-active --quiet "$MLX_UNIT" 2>/dev/null && OURS_RUNNING=y ;;
  supervisor) pgrep -f "$HM/status_server.py" >/dev/null 2>&1 && OURS_RUNNING=y ;;
esac
if [ "$OURS_RUNNING" = n ] && port_busy "$PORT"; then
  sleep 2
  port_busy "$PORT" && die "Something else is already using port $PORT (another mlx_lm.server?). Stop it or pick another port, then run again."
fi

ENVS=(HMMS_HOST="$HOST" HMMS_PORT="$HPORT" HMMS_MLX_URL="http://$HOST:$PORT")

# ======================= start: macOS launch agents =======================
if [ "$MANAGER" = launchd ]; then
  mkdir -p "$LA"
  EXTRA_XML=""; for a in $EXTRA; do EXTRA_XML="$EXTRA_XML<string>$(xml "$a")</string>"; done
  ENV_XML="<key>EnvironmentVariables</key><dict>
    <key>HMMS_HOST</key><string>$(xml "$HOST")</string>
    <key>HMMS_PORT</key><string>$HPORT</string>
    <key>HMMS_MLX_URL</key><string>http://$(xml "$HOST"):$PORT</string>
    <key>HMMS_MANAGER</key><string>launchd</string>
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
fi

# ======================= start: Linux systemd user services =======================
if [ "$MANAGER" = systemd ]; then
  mkdir -p "$SU"
  q() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }   # systemd-quote one argument
  EXEC="$(q "$PY") $(q "$HM/mlx_server_wrapped.py") --model $(q "$MODEL") --host $(q "$HOST") --port $PORT"
  for a in $EXTRA; do EXEC="$EXEC $(q "$a")"; done
  ENV_LINES=""; for e in "${ENVS[@]}"; do ENV_LINES="${ENV_LINES}Environment=$(q "$e")
"; done
  cat > "$SU/$MLX_UNIT" <<EOF
[Unit]
Description=HMMS: MLX server (mlx_lm.server through the HMMS wrapper)
After=network-online.target

[Service]
ExecStart=$EXEC
${ENV_LINES}Restart=always
RestartSec=2
StandardOutput=append:$HM/mlx-server.log
StandardError=append:$HM/mlx-server.log

[Install]
WantedBy=default.target
EOF
  cat > "$SU/$HELPER_UNIT" <<EOF
[Unit]
Description=HMMS: helper the widgets talk to
After=network-online.target

[Service]
ExecStart=$(q "$PY") $(q "$HM/status_server.py")
${ENV_LINES}Environment="HMMS_MANAGER=systemd"
Environment="HMMS_MLX_UNIT=$MLX_UNIT"
Restart=always
RestartSec=2
StandardOutput=append:$HM/helper.log
StandardError=append:$HM/helper.log

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable "$MLX_UNIT" "$HELPER_UNIT" >/dev/null 2>&1
  systemctl --user restart "$MLX_UNIT" "$HELPER_UNIT" || die "Couldn't start the services. See: journalctl --user -u $MLX_UNIT"
  if command -v loginctl >/dev/null && [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || echo no)" != yes ]; then
    say ""
    say "  Right now MLX stops when you log out of this machine."
    if yesno "  Keep it running after logout and start it at boot? (may ask for your password)" y; then
      loginctl enable-linger "$USER" 2>/dev/null || sudo loginctl enable-linger "$USER" || say "  Couldn't enable that; MLX will run while you're logged in."
    fi
  fi
fi

# ======================= start: supervisor (no service manager) =======================
if [ "$MANAGER" = supervisor ]; then
  say "  No systemd here: the HMMS helper will run MLX itself and restart it if it stops."
  cat > "$HM/start.sh" <<EOF
#!/bin/sh
# Starts the HMMS helper, which starts and supervises the MLX server (HMMS_MANAGER=supervisor).
pkill -f "$HM/status_server.py" 2>/dev/null
pkill -f "$HM/mlx_server_wrapped.py" 2>/dev/null
sleep 1
cd "$HM" && env ${ENVS[*]} HMMS_MANAGER=supervisor HMMS_MLX_CMD_FILE="$HM/mlx-cmd.json" \\
  nohup "$PY" "$HM/status_server.py" >> "$HM/helper.log" 2>&1 &
EOF
  chmod +x "$HM/start.sh"
  "$HM/start.sh"
  if command -v crontab >/dev/null; then
    if yesno "  Start HMMS and MLX automatically at boot (adds an @reboot line to your crontab)?" y; then
      (crontab -l 2>/dev/null | grep -v "$HM/start.sh"; echo "@reboot $HM/start.sh") | crontab -
    fi
  else
    say "  To start it again after a reboot, run: $HM/start.sh"
  fi
fi

# ======================= wait until it answers =======================
say ""
printf "  Starting MLX and loading %s " "$MODEL"
OK=""
for i in $(seq 1 120); do
  if S=$(curl -fsS -m 2 "http://$HOST:$HPORT/status" 2>/dev/null) && printf '%s' "$S" | grep -q '"live"'; then OK=1; break; fi
  printf "."; sleep 2
done
say ""
if [ -n "$OK" ]; then say "  \033[32mHMMS server part is running ($MANAGER): $MODEL is live.\033[0m"
else say "  \033[33mInstalled, but the model isn't live yet (the first run downloads it, and big models take a while).\033[0m"
     say "  Logs: $HM/mlx-server.log"; fi
say ""
say "  Point Hermes at:      http://$HOST:$PORT/v1"
say "  HMMS helper address:  http://$HOST:$HPORT"
say ""
say "  Now, on each PC where you use Hermes, run ONE line:"
say "    Windows (PowerShell):  irm $RAW/clients/windows/install.ps1 | iex"
say "    Linux:                 curl -fsSL $RAW/clients/linux/install.sh | bash"
say ""
