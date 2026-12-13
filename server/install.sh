#!/usr/bin/env bash
# MSMS (Model Server Memory Status): the server part, for the machine that runs your models.
# Model servers: MLX (mlx_lm.server) or llama.cpp (llama-server).
#   macOS (Apple Silicon: MLX or llama.cpp; Intel: llama.cpp)  -> launch agents
#   Linux (NVIDIA CUDA or CPU)                                  -> systemd user services
#   Linux without systemd (WSL, containers, ...)                -> the MSMS helper supervises the server itself
#   Windows with llama.cpp                                      -> use server/install.ps1 instead
#
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash
#   (add  -s -- --llamacpp  or  -s -- --mlx  to skip the question)
# Update the server files only (keeps all settings, no questions):
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash -s -- --update
# Uninstall (puts back the service it replaced, if any):
#   curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash -s -- --uninstall
#
# Installs into ~/.hmms:
#   status_server.py       the MSMS helper (port 8090) the widgets talk to
#   mlx_server_wrapped.py  (MLX) runs mlx_lm.server unchanged and records which model is loaded, load progress,
#                          prompt reading / writing speed, and refuses models too big for this machine
set -euo pipefail
RAW="https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main"
HM="$HOME/.hmms"
OS="$(uname -s)"; ARCH="$(uname -m)"
TTY=/dev/tty
# macOS
LA="$HOME/Library/LaunchAgents"; HELPER_LABEL="io.hmms.helper"; DOMAIN="gui/$(id -u)"
# Linux
SU="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"; HELPER_UNIT="hmms-helper.service"
ALL_LABELS="io.hmms.mlxserver io.hmms.llamaserver"; ALL_UNITS="hmms-mlx.service hmms-llama.service"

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
find_llama() {
  local c
  for c in "${LLAMA_SERVER:-}" "$(command -v llama-server 2>/dev/null || true)" /opt/homebrew/bin/llama-server \
           /usr/local/bin/llama-server /home/linuxbrew/.linuxbrew/bin/llama-server "$HOME/llama.cpp/build/bin/llama-server"; do
    if [ -n "$c" ] && [ -x "$c" ]; then echo "$c"; return 0; fi
  done
  return 1
}

ENGINE=""; UNINSTALL=n; UPDATE=n
for a in "$@"; do
  case "$a" in
    --uninstall) UNINSTALL=y ;;
    --update) UPDATE=y ;;
    --llamacpp|--llama.cpp|--llama) ENGINE=llamacpp ;;
    --mlx) ENGINE=mlx ;;
  esac
done

case "$OS" in
  Darwin|Linux) ;;
  *) die "This installer is for macOS and Linux. On Windows: llama.cpp -> server/install.ps1, MLX -> run this inside WSL." ;;
esac

# ======================= uninstall =======================
if [ "$UNINSTALL" = y ]; then
  if [ "$OS" = Darwin ]; then
    for l in $HELPER_LABEL $ALL_LABELS; do agent_out "$l"; rm -f "$LA/$l.plist"; done
    for f in "$LA"/*.plist.hmms-disabled; do
      [ -e "$f" ] || continue
      orig="${f%.hmms-disabled}"; mv "$f" "$orig"
      launchctl bootstrap "$DOMAIN" "$orig" 2>/dev/null || true
      say "  Restored your launch agent: $(basename "$orig")"
    done
  else
    if has_systemd_user; then
      for u in $HELPER_UNIT $ALL_UNITS; do systemctl --user disable --now "$u" 2>/dev/null || true; rm -f "$SU/$u"; done
      for f in "$SU"/*.service.hmms-disabled; do
        [ -e "$f" ] || continue
        orig="${f%.hmms-disabled}"; mv "$f" "$orig"
        systemctl --user daemon-reload; systemctl --user enable --now "$(basename "$orig")" 2>/dev/null || true
        say "  Restored your service: $(basename "$orig")"
      done
      systemctl --user daemon-reload 2>/dev/null || true
    fi
    pkill -f "$HM/status_server.py" 2>/dev/null || true
    pkill -f "$HM/mlx_server_wrapped.py" 2>/dev/null || true
    if command -v crontab >/dev/null; then (crontab -l 2>/dev/null | grep -v "$HM/start.sh") | crontab - 2>/dev/null || true; fi
  fi
  rm -rf "$HM"
  say "MSMS server part removed."
  exit 0
fi

# ======================= update: new server files only, no questions =======================
# Keeps every setting (launch agents / services, address, ports, models): only the helper and the MLX
# wrapper are replaced, then restarted. The model server restarts only if its wrapper changed.
if [ "$UPDATE" = y ]; then
  [ -f "$HM/status_server.py" ] || die "MSMS isn't installed on this computer yet. Run the installer without --update first."
  say "  Updating MSMS server files in $HM ..."
  fetch() { curl -fsSL "$RAW/server/$1" -o "$HM/$1.new" || { rm -f "$HM/$1.new"; die "Couldn't download $1."; }; }
  fetch status_server.py
  NEWSRV=n
  if [ -f "$HM/mlx_server_wrapped.py" ]; then
    fetch mlx_server_wrapped.py
    cmp -s "$HM/mlx_server_wrapped.py.new" "$HM/mlx_server_wrapped.py" || NEWSRV=y
    mv "$HM/mlx_server_wrapped.py.new" "$HM/mlx_server_wrapped.py"
  fi
  mv "$HM/status_server.py.new" "$HM/status_server.py"
  if [ "$OS" = Darwin ]; then
    launchctl kickstart -k "$DOMAIN/$HELPER_LABEL" 2>/dev/null || say "  \033[33mThe helper isn't loaded; start it with: launchctl bootstrap $DOMAIN $LA/$HELPER_LABEL.plist\033[0m"
    [ "$NEWSRV" = y ] && launchctl kickstart -k "$DOMAIN/io.hmms.mlxserver" 2>/dev/null || true
  elif has_systemd_user && [ -f "$SU/$HELPER_UNIT" ]; then
    systemctl --user restart "$HELPER_UNIT"
    [ "$NEWSRV" = y ] && systemctl --user restart hmms-mlx.service 2>/dev/null || true
  elif [ -x "$HM/start.sh" ]; then
    "$HM/start.sh"
  fi
  say "  \033[32mMSMS server part updated to v$(curl -fsSL "$RAW/VERSION" 2>/dev/null || echo latest).\033[0m"
  [ "$NEWSRV" = y ] && say "  The MLX server restarted to use the new wrapper (load your model again)."
  exit 0
fi

say ""
say "  \033[36mMSMS  -  Model Server Memory Status  (server part)\033[0m"
say "  Runs your model server (MLX or llama.cpp) through MSMS and starts the helper the widgets talk to."
say ""

PYTHON_ANY="$(command -v python3 || echo /usr/bin/python3)"
"$PYTHON_ANY" -c 'import sys; assert sys.version_info >= (3, 8)' 2>/dev/null \
  || die "Python 3.8+ is needed (macOS: xcode-select --install or brew install python; Linux: your package manager)."

# ======================= an existing model server service? reuse its settings =======================
# EXISTING: someone else's service we take over (kept as a backup). OWN: ours, from an earlier install.
EXISTING=""; OWN=""
if [ "$OS" = Darwin ]; then
  for f in "$LA"/*.plist; do
    [ -e "$f" ] || continue
    case "$(basename "$f" .plist)" in io.hmms.*) grep -q "mlx_server_wrapped\|llama-server" "$f" 2>/dev/null && OWN="$f"; continue ;; esac
    if grep -q "mlx_lm\|llama-server" "$f" 2>/dev/null; then EXISTING="$f"; break; fi
  done
else
  if [ -d "$SU" ]; then
    for f in "$SU"/*.service; do
      [ -e "$f" ] || continue
      case "$(basename "$f")" in hmms-*) [ "$(basename "$f")" != "$HELPER_UNIT" ] && OWN="$f"; continue ;; esac
      if grep -q "mlx_lm\|llama-server" "$f" 2>/dev/null; then EXISTING="$f"; break; fi
    done
  fi
  [ -z "$OWN" ] && [ -f "$HM/server-cmd.json" ] && OWN="$HM/server-cmd.json"
fi
PARSE_ARGS='
import json, sys, shlex
args = json.loads(sys.stdin.read())
is_llama = lambda a: a.rsplit("/", 1)[-1].startswith("llama-server")
eng = "llamacpp" if any(is_llama(a) for a in args) else "mlx"
exe, extra, vals = "", [], {}
if eng == "llamacpp":
    exe = next(a for a in args if is_llama(a))
    rest = args[args.index(exe) + 1:]
else:
    if args and "python" in args[0].split("/")[-1]:
        exe, args = args[0], args[1:]
    if args and "mlx_lm" in args[0] and not exe:
        try:
            first = open(args[0]).readline()
            exe = first[2:].strip() if first.startswith("#!") else ""
        except Exception:
            pass
    if args and args[0] == "-m":
        args = args[1:]
    if args and ("mlx_lm" in args[0] or args[0].endswith("mlx_server_wrapped.py")):
        args = args[1:]
    rest = args
flags = {"--model": "model", "-m": "model", "--models-dir": "mdir", "--host": "host", "--port": "port", "--models-max": "mmax"}
i = 0
while i < len(rest):
    a = rest[i]
    if a in flags and i + 1 < len(rest):
        vals[flags[a]] = rest[i + 1]; i += 2; continue
    extra.append(a); i += 1
print(" ".join(shlex.quote(x) for x in [eng, exe] + [vals.get(k, "") for k in ("model", "mdir", "host", "port", "mmax")] + [" ".join(extra)]))
'
args_of() {   # a service file -> JSON list of its command
  case "$1" in
    *.plist)   plutil -convert json -o - "$1" | "$PYTHON_ANY" -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("ProgramArguments", [])))' ;;
    *.service) grep -m1 '^ExecStart=' "$1" | sed 's/^ExecStart=//' | "$PYTHON_ANY" -c 'import json,shlex,sys; print(json.dumps(shlex.split(sys.stdin.read())))' ;;
    *.json)    cat "$1" ;;
  esac
}
P_ENG=""; EXE=""; MODEL=""; MDIR=""; HOST=""; PORT=""; MMAX=""; EXTRA=""
SRC="${EXISTING:-$OWN}"
if [ -n "$SRC" ]; then
  PARSED=$(args_of "$SRC" 2>/dev/null | "$PYTHON_ANY" -c "$PARSE_ARGS" 2>/dev/null || true)
  if [ -n "$PARSED" ]; then eval "set -- $PARSED"; P_ENG="$1"; EXE="$2"; MODEL="$3"; MDIR="$4"; HOST="$5"; PORT="$6"; MMAX="$7"; EXTRA="$8"; fi
  [ -n "$EXISTING" ] && say "  Found your model server service: $(basename "$EXISTING")"
fi
# a llama-server already running (started by hand or by a script)? reuse its settings
if [ -z "$P_ENG" ]; then
  RUNNING=$(ps -ww -eo pid=,ppid=,args= 2>/dev/null | "$PYTHON_ANY" -c '
import sys, shlex, json, os
rows = []
for line in sys.stdin:
    p = line.split(None, 2)
    if len(p) < 3:
        continue
    try:
        a = shlex.split(p[2])
    except ValueError:
        a = p[2].split()
    if a and a[0].rsplit("/", 1)[-1].startswith("llama-server"):
        try:
            a[0] = os.readlink("/proc/%s/exe" % p[0])
        except OSError:
            pass
        rows.append((p[0], p[1], a))
pids = {r[0] for r in rows}
top = [r for r in rows if r[1] not in pids]   # not a router child
if top:
    print(json.dumps(top[0][2]))' 2>/dev/null || true)
  if [ -n "$RUNNING" ]; then
    PARSED=$(printf '%s' "$RUNNING" | "$PYTHON_ANY" -c "$PARSE_ARGS" 2>/dev/null || true)
    if [ -n "$PARSED" ]; then
      eval "set -- $PARSED"; P_ENG="$1"; EXE="$2"; MODEL="$3"; MDIR="$4"; HOST="$5"; PORT="$6"; MMAX="$7"; EXTRA="$8"
      say "  Found a running llama-server. Reusing its settings."
    fi
  fi
fi

# ======================= wrong computer? =======================
if [ -z "$ENGINE" ] && [ -z "$P_ENG" ] && ! command -v mlx_lm.server >/dev/null 2>&1 \
   && ! find_llama >/dev/null && ! "$PYTHON_ANY" -c "import mlx_lm" 2>/dev/null; then
  say "  \033[33mNo model server (llama.cpp or MLX) was found on this computer.\033[0m"
  say "  This installer is for the computer that RUNS your models."
  say ""
  say "  If your models run on ANOTHER computer:"
  say "    1. On THAT computer, run the server installer:"
  say "         Windows (PowerShell):  irm $RAW/server/install.ps1 | iex"
  say "         Mac or Linux:          curl -fsSL $RAW/server/install.sh | bash"
  say "    2. On THIS computer (where you chat with Hermes), install only the widget."
  say ""
  if [ "$OS" = Linux ] && yesno "  Install the widget on this computer now?" y; then
    curl -fsSL "$RAW/clients/linux/install.sh" | bash
    exit 0
  fi
  yesno "  Set up a model server on THIS computer anyway?" n || exit 0
fi

# ======================= which model server =======================
if [ -z "$ENGINE" ] && [ -n "$P_ENG" ]; then ENGINE="$P_ENG"; fi
if [ -z "$ENGINE" ]; then
  HAVE_MLX=n; HAVE_LLAMA=n
  command -v mlx_lm.server >/dev/null 2>&1 && HAVE_MLX=y
  find_llama >/dev/null && HAVE_LLAMA=y
  if [ $HAVE_MLX = y ] && [ $HAVE_LLAMA = n ]; then ENGINE=mlx
  elif [ $HAVE_LLAMA = y ] && [ $HAVE_MLX = n ]; then ENGINE=llamacpp
  else
    DEF=2; [ "$OS" = Darwin ] && [ "$ARCH" = arm64 ] && DEF=1
    say "  Which model server do you use?"
    say "    1) MLX        (mlx_lm.server: Apple Silicon Macs, Linux with CUDA or CPU)"
    say "    2) llama.cpp  (llama-server: GGUF models, any machine)"
    if [ "$(ask "  Choose 1 or 2" "$DEF")" = 2 ]; then ENGINE=llamacpp; else ENGINE=mlx; fi
  fi
fi
if [ "$ENGINE" = mlx ] && [ "$OS" = Darwin ] && [ "$ARCH" != arm64 ]; then
  die "MLX needs an Apple Silicon Mac. On this Mac use llama.cpp: run again with  bash -s -- --llamacpp"
fi
if [ "$ENGINE" = mlx ]; then SRV_LABEL=io.hmms.mlxserver; SRV_UNIT=hmms-mlx.service; LOG="$HM/mlx-server.log"; NAME=MLX
else SRV_LABEL=io.hmms.llamaserver; SRV_UNIT=hmms-llama.service; LOG="$HM/llama-server.log"; NAME=llama.cpp; fi
say "  Model server: $NAME"

# ======================= MLX: Python with mlx-lm =======================
if [ "$ENGINE" = mlx ]; then
  PY="$EXE"
  if [ -z "$PY" ] && command -v mlx_lm.server >/dev/null; then PY=$(head -1 "$(command -v mlx_lm.server)" | sed 's/^#!//'); fi
  if [ -z "$PY" ] || ! "$PY" -c "import mlx_lm" 2>/dev/null; then
    say "  No Python with mlx-lm was found."
    if [ "$OS" = Linux ]; then
      if command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null 2>&1; then BACKEND="mlx[cuda]"; say "  NVIDIA GPU found: MLX will use CUDA."
      else BACKEND="mlx[cpu]"; say "  No NVIDIA GPU found: MLX will run on the CPU (slow for big models)."; fi
    else BACKEND="mlx"; fi
    if yesno "  Create one in ~/.hmms/venv and install mlx-lm there?" y; then
      mkdir -p "$HM"
      "$PYTHON_ANY" -m venv "$HM/venv" || die "Couldn't create a virtual environment (on Debian/Ubuntu: sudo apt install python3-venv)."
      "$HM/venv/bin/pip" install -q --upgrade pip
      "$HM/venv/bin/pip" install -q "$BACKEND" mlx-lm || "$HM/venv/bin/pip" install -q mlx-lm || die "Couldn't install mlx-lm."
      PY="$HM/venv/bin/python3"
    else
      die "Install mlx-lm (pip install mlx-lm; on Linux also mlx[cuda] or mlx[cpu]), then run this again."
    fi
  fi
  HPY="$PY"
  say "  Python with mlx-lm: $PY ($("$PY" -c 'import mlx_lm; print("mlx-lm", mlx_lm.__version__)' 2>/dev/null || echo ok))"
  DEV=$("$PY" -c 'import mlx.core as mx
try:
    i = mx.device_info(); print(i.get("device_name") or mx.default_device(), "-", round(int(i.get("memory_size", 0)) / 2**30), "GB")
except Exception:
    print(mx.default_device())' 2>/dev/null || true)
  [ -n "$DEV" ] && say "  MLX device: $DEV"
fi

# ======================= llama.cpp: llama-server =======================
if [ "$ENGINE" = llamacpp ]; then
  LLAMA="$EXE"
  if [ -z "$LLAMA" ] || [ ! -x "$LLAMA" ]; then LLAMA=$(find_llama || true); fi
  if [ -z "$LLAMA" ]; then
    say "  llama.cpp (llama-server) wasn't found."
    if command -v brew >/dev/null && yesno "  Install it now with Homebrew (brew install llama.cpp)?" y; then
      brew install llama.cpp; LLAMA=$(find_llama || true)
    fi
    while [ -z "$LLAMA" ]; do
      say "  Get it from https://github.com/ggml-org/llama.cpp (a release, or build it; for NVIDIA build with -DGGML_CUDA=ON)."
      t=$(ask "  Full path of llama-server (or Enter to quit)" "")
      [ -z "$t" ] && exit 1
      if [ -x "$t" ]; then LLAMA="$t"; else say "  Not found: $t"; fi
    done
  fi
  HPY="$PYTHON_ANY"
  say "  llama-server: $LLAMA"
  say ""
  KEEP=n
  if [ -n "$MDIR" ] && [ -d "$MDIR" ]; then
    say "  Your setup now: router mode, models in $MDIR (up to ${MMAX:-1} loaded at once)."
    if yesno "  Keep it that way?" y; then KEEP=y; LMODE=router; MMAX="${MMAX:-1}"; fi
  elif [ -n "$MODEL" ] && [ -f "$MODEL" ]; then
    say "  Your setup now: one model, $MODEL"
    if yesno "  Keep it that way?" y; then KEEP=y; LMODE=single; MDIR=$(dirname "$MODEL"); MMAX=1; fi
  fi
fi
if [ "$ENGINE" = llamacpp ] && [ "$KEEP" = n ]; then
  say "  How should llama-server run?"
  say "    1) Router mode (recommended): every .gguf in a folder shows in the pill; load and offload any of them."
  say "    2) One model file, like 'llama-server -m model.gguf'. The pill shows it live or dead."
  MDEF=1; [ -n "$MODEL" ] && [ -z "$MDIR" ] && MDEF=2
  if [ "$(ask "  Choose 1 or 2" "$MDEF")" = 2 ]; then
    LMODE=single
    while :; do
      MODEL=$(ask "  Model file (.gguf)" "$MODEL"); MODEL="${MODEL/#\~/$HOME}"
      [ -f "$MODEL" ] && break; say "  Not found: $MODEL"
    done
    MDIR=$(dirname "$MODEL"); MMAX=1
  else
    LMODE=router
    [ -z "$MDIR" ] && [ -n "$MODEL" ] && MDIR=$(dirname "$MODEL")
    while :; do
      MDIR=$(ask "  Folder with your .gguf models" "${MDIR:-$HOME/models}"); MDIR="${MDIR/#\~/$HOME}"
      N=$( (find "$MDIR" -maxdepth 2 -name '*.gguf' ! -iname '*mmproj*' 2>/dev/null || true) | wc -l | tr -d ' ')
      if [ "$N" -gt 0 ]; then say "  Found $N model file(s)."; break; fi
      say "  No .gguf files in $MDIR"
      yesno "  Pick another folder?" y || break
    done
    MMAX=$(ask "  How many models may be loaded at once? (1 = loading one unloads the other)" "${MMAX:-1}")
  fi
fi

# ======================= settings =======================
# every IPv4 address of this machine, labelled
list_ips() {
  { if [ "$OS" = Darwin ]; then ifconfig 2>/dev/null | awk '/inet /{print $2}'
    else hostname -I 2>/dev/null | tr ' ' '\n'; ip -4 -o addr show 2>/dev/null | awk '{sub(/\/.*/, "", $4); print $4}'; fi
    for t in tailscale /Applications/Tailscale.app/Contents/MacOS/Tailscale; do
      command -v "$t" >/dev/null 2>&1 && "$t" ip -4 2>/dev/null; done; } | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | grep -v '^127\.' | awk '!s[$0]++'
}
ip_label() {
  case "$1" in
    100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) echo "Tailscale" ;;
    192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) echo "home / office network (LAN)" ;;
    169.254.*) echo "link-local (usually not useful)" ;;
    *) echo "other network (make sure it's not public)" ;;
  esac
}
say ""
say "  The address must be reachable from the machines running Hermes (a Tailscale or LAN address)."
say "  Anyone who can reach it can see and switch your models, so don't use a public address."
[ "$ENGINE" = mlx ] && MODEL=$(ask "  Default model (Hugging Face id)" "${MODEL:-mlx-community/Qwen2.5-7B-Instruct-4bit}")
IPS=(); LBL=()
if [ -n "$HOST" ]; then IPS+=("$HOST"); LBL+=("your current setting"); fi
while read -r ip; do
  [ -n "$ip" ] && [ "$ip" != "$HOST" ] && { IPS+=("$ip"); LBL+=("$(ip_label "$ip")"); }
done < <(list_ips || true)
for x in 0.0.0.0 127.0.0.1; do
  [ "$x" != "$HOST" ] || continue
  IPS+=("$x"); [ $x = 0.0.0.0 ] && LBL+=("all networks of this machine") || LBL+=("this machine only (Hermes must run here too)")
done
DEFI=1
if [ -z "$HOST" ]; then for i in "${!LBL[@]}"; do [ "${LBL[$i]}" = Tailscale ] && { DEFI=$((i + 1)); break; }; done; fi
NIP=$(( ${#IPS[@]} + 1 ))
while :; do
  say "  Which address should the model server listen on?"
  for i in "${!IPS[@]}"; do say "    $((i + 1))) \033[1m${IPS[$i]}\033[0m  -  ${LBL[$i]}"; done
  say "    $NIP) Enter an address manually"
  C=$(ask "  Choose 1-$NIP" "$DEFI")
  case "$C" in ''|*[!0-9]*) say "  Type a number from 1 to $NIP."; continue ;; esac
  if [ "$C" -ge 1 ] && [ "$C" -lt "$NIP" ]; then HOST="${IPS[$((C - 1))]}"; break; fi
  if [ "$C" -eq "$NIP" ]; then
    t=$(ask "  Address to listen on" ""); [ -n "$t" ] && { HOST="$t"; break; }
  else say "  Type a number from 1 to $NIP."; fi
done
PORT=$(ask "  $NAME server port" "${PORT:-8080}")
HPORT=$(ask "  MSMS helper port" "8090")
[ "$ENGINE" = llamacpp ] && EXTRA=$(ask "  Extra llama-server options (e.g. -ngl 99 -c 8192), Enter for none" "$EXTRA")
LOCAL="$HOST"; REACH="$HOST"
case "$HOST" in 0.0.0.0|::|"[::]") LOCAL=127.0.0.1; REACH=$(hostname) ;; esac

# the server command
if [ "$ENGINE" = mlx ]; then
  SRV=("$PY" "$HM/mlx_server_wrapped.py" --model "$MODEL" --host "$HOST" --port "$PORT")
elif [ "$LMODE" = router ]; then
  SRV=("$LLAMA" --models-dir "$MDIR" --models-max "$MMAX" --host "$HOST" --port "$PORT")
else
  SRV=("$LLAMA" -m "$MODEL" --host "$HOST" --port "$PORT")
fi
for a in $EXTRA; do SRV+=("$a"); done

# ======================= extra services: A1111 / Forge, ComfyUI, SillyTavern =======================
url_code() { curl -s -o /dev/null -m 2 -w '%{http_code}' "$1" 2>/dev/null || true; }
app_root() {   # folder of a running app from its python command line: $1 = script names (a|b), $2 = marker in that folder
  ps -ww -eo pid=,args= 2>/dev/null | while read -r pid args; do
    for t in $args; do
      case "${t##*/}" in $1) ;; *) continue ;; esac
      for c in "$t" "/proc/$pid/cwd/$t"; do
        [ -f "$c" ] || continue
        d=$(cd "$(dirname "$c")" 2>/dev/null && pwd -P) || continue
        [ -e "$d/$2" ] && { echo "$d"; return 0; }
      done
    done
  done
}
SVC_FILE="$HM/services.json"
SVC_OLD=$( [ -f "$SVC_FILE" ] && cat "$SVC_FILE" || echo "[]")
svc_prev() { printf '%s' "$SVC_OLD" | "$PYTHON_ANY" -c 'import json,sys
k, f = sys.argv[1], sys.argv[2]
try:
    e = next((x for x in json.load(sys.stdin) if x.get("kind") == k), None)
except Exception:
    e = None
print("" if e is None else (e.get(f) or "") if f != "any" else "y")' "$1" "$2" 2>/dev/null || true; }
SVC_ARGS=()
NOW_A=$(url_code http://127.0.0.1:7860/sdapi/v1/sd-models); NOW_C=$(url_code http://127.0.0.1:8188/system_stats); NOW_T=$(url_code http://127.0.0.1:8000/)
ANYDEF=n
for c in "$NOW_A" "$NOW_C" "$NOW_T"; do [ -n "$c" ] && [ "$c" != 000 ] && ANYDEF=y; done
[ "$SVC_OLD" != "[]" ] && [ -n "$(printf '%s' "$SVC_OLD" | tr -d '[:space:][]')" ] && ANYDEF=y
say ""
say "  MSMS can also show Stable Diffusion (A1111 / Forge), ComfyUI and SillyTavern on the pill."
if yesno "  Do you also run any of these on this computer: A1111 / Forge, ComfyUI or SillyTavern?" "$ANYDEF"; then
  for K in a1111 comfyui sillytavern; do
    case $K in
      a1111)       T="Stable Diffusion: A1111 / Forge"; N=A1111;       U=http://127.0.0.1:7860; P=/sdapi/v1/sd-models; NOW=$NOW_A
                   LEAVES="launch.py|webui.py"; MARK=webui.py;     SUB=models/Stable-diffusion; DQ="Folder with your Stable Diffusion models" ;;
      comfyui)     T=ComfyUI; N=ComfyUI; U=http://127.0.0.1:8188; P=/system_stats; NOW=$NOW_C
                   LEAVES="main.py"; MARK=custom_nodes; SUB=models/checkpoints; DQ="Folder with your ComfyUI checkpoints" ;;
      sillytavern) T=SillyTavern; N=SillyTavern; U=http://127.0.0.1:8000; P=/; NOW=$NOW_T; SUB="" ;;
    esac
    DEF=n; HINT=""
    [ -n "$(svc_prev $K any)" ] && DEF=y
    if [ -n "$NOW" ] && [ "$NOW" != 000 ]; then DEF=y; HINT=" (it's running now)"; fi
    say ""
    yesno "  Add $T$HINT?" "$DEF" || continue
    PU=$(svc_prev $K url); [ -n "$PU" ] && U="$PU"
    while :; do
      PIN=$(ask "    $N port (or a full address)" "${U##*:}"); PIN="${PIN%/}"
      case "$PIN" in
        *[!0-9]*|"") U="$PIN"; case "$U" in http://*|https://*) ;; *) U="http://$U" ;; esac ;;
        *) U="${U%:*}:$PIN" ;;                       # just a port: same host
      esac
      CODE=$(url_code "$U$P")
      if [ "$CODE" = 200 ]; then say "    \033[32m$N answers at $U\033[0m"; break; fi
      if [ "$K" = a1111 ] && [ -n "$CODE" ] && [ "$CODE" != 000 ]; then
        say "    \033[33mA1111 answers, but its API is off. Start it with --api (COMMANDLINE_ARGS in webui-user.sh),\033[0m"
        say "    \033[33mor MSMS can only list the models, not see or switch the loaded one.\033[0m"
        break
      fi
      [ -n "$CODE" ] && [ "$CODE" != 000 ] && break
      say "    \033[33mNothing answers at $U right now.\033[0m"
      yesno "    Use it anyway? (fine if $N isn't running right now)" y && break
    done
    MD=""
    if [ -n "$SUB" ]; then
      MD=$(svc_prev $K models_dir)
      if [ -z "$MD" ]; then
        R=$(app_root "$LEAVES" "$MARK" | head -1 || true)
        if [ -n "$R" ]; then MD="$R/$SUB"
        else
          for c in "$HOME/stable-diffusion-webui/$SUB" "$HOME/ComfyUI/$SUB" "$HOME/stable-diffusion-webui-forge/$SUB"; do
            case "$c" in *"$SUB") [ -d "$c" ] && { MD="$c"; break; } ;; esac
          done
        fi
      fi
      while :; do
        MD=$(ask "    $DQ (Enter to skip)" "$MD"); MD="${MD/#\~/$HOME}"
        [ -z "$MD" ] && break
        NM=$( (find "$MD" -maxdepth 3 -type f \( -name '*.safetensors' -o -name '*.ckpt' -o -name '*.gguf' -o -name '*.sft' \) 2>/dev/null || true) | wc -l | tr -d ' ')
        if [ "$NM" -gt 0 ]; then say "    \033[32mFound $NM model file(s).\033[0m"; break; fi
        say "    \033[33mNo model files in $MD\033[0m"
        yesno "    Pick another folder?" y || break
        MD=""
      done
    fi
    SVC_ARGS+=("$K" "$N" "$U" "$MD")
  done
fi

# ======================= files =======================
mkdir -p "$HM"
curl -fsSL "$RAW/server/status_server.py" -o "$HM/status_server.py"
[ "$ENGINE" = mlx ] && curl -fsSL "$RAW/server/mlx_server_wrapped.py" -o "$HM/mlx_server_wrapped.py"
rm -f "$HM/mlx-cmd.json"
"$HPY" -c 'import json, sys; json.dump(sys.argv[2:], open(sys.argv[1], "w"))' "$HM/server-cmd.json" "${SRV[@]}"
"$PYTHON_ANY" -c 'import json, sys
a = sys.argv[2:]
json.dump([{"kind": a[i], "name": a[i + 1], "url": a[i + 2], "models_dir": a[i + 3]} for i in range(0, len(a), 4)],
          open(sys.argv[1], "w"), indent=1)' "$SVC_FILE" ${SVC_ARGS[@]+"${SVC_ARGS[@]}"}

# ======================= take over the existing service (kept as a backup) =======================
if [ -n "$EXISTING" ]; then
  say ""
  say "  MSMS will run $NAME in place of $(basename "$EXISTING") (same settings)."
  if yesno "  Replace it? (your original is kept and restored on uninstall)" y; then
    if [ "$OS" = Darwin ]; then agent_out "$(basename "$EXISTING" .plist)"
    else systemctl --user disable --now "$(basename "$EXISTING")" 2>/dev/null || true; fi
    mv "$EXISTING" "$EXISTING.hmms-disabled"
  else
    die "Stopped: two servers can't share one port. Run again when ready."
  fi
fi

if [ "$OS" = Darwin ]; then MANAGER=launchd
elif has_systemd_user; then MANAGER=systemd
else MANAGER=supervisor; fi

# stop ours (either engine) before checking the port
case "$MANAGER" in
  launchd)    for l in $HELPER_LABEL $ALL_LABELS; do agent_out "$l"; done ;;
  systemd)    for u in $HELPER_UNIT $ALL_UNITS; do systemctl --user stop "$u" 2>/dev/null || true; done ;;
  supervisor) pkill -f "$HM/status_server.py" 2>/dev/null || true ;;
esac
sleep 2
port_busy "$PORT" && die "Something else is already using port $PORT (another model server?). Stop it or pick another port, then run again."

ENVS=(HMMS_BACKEND="$ENGINE" HMMS_HOST="$HOST" HMMS_PORT="$HPORT" HMMS_SERVER_URL="http://$LOCAL:$PORT"
      HMMS_MODELS_DIR="${MDIR:-}" HMMS_MODELS_MAX="$( [ "${LMODE:-}" = router ] && echo "$MMAX" || true )")

# ======================= start: macOS launch agents =======================
if [ "$MANAGER" = launchd ]; then
  mkdir -p "$LA"
  for l in $ALL_LABELS; do [ "$l" != "$SRV_LABEL" ] && rm -f "$LA/$l.plist"; done
  ARGS_XML=""; for a in "${SRV[@]}"; do ARGS_XML="$ARGS_XML<string>$(xml "$a")</string>"; done
  ENV_XML="<key>EnvironmentVariables</key><dict>"
  for e in "${ENVS[@]}" HMMS_MANAGER=launchd HMMS_MLX_LABEL="$SRV_LABEL"; do
    ENV_XML="$ENV_XML<key>${e%%=*}</key><string>$(xml "${e#*=}")</string>"
  done
  ENV_XML="$ENV_XML</dict>"
  cat > "$LA/$SRV_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$SRV_LABEL</string>
  <key>ProgramArguments</key><array>$ARGS_XML</array>
  $ENV_XML
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$(xml "$LOG")</string>
  <key>StandardErrorPath</key><string>$(xml "$LOG")</string>
</dict></plist>
EOF
  cat > "$LA/$HELPER_LABEL.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$HELPER_LABEL</string>
  <key>ProgramArguments</key><array><string>$(xml "$HPY")</string><string>$(xml "$HM/status_server.py")</string></array>
  $ENV_XML
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$(xml "$HM/helper.log")</string>
  <key>StandardErrorPath</key><string>$(xml "$HM/helper.log")</string>
</dict></plist>
EOF
  plutil -lint "$LA/$SRV_LABEL.plist" "$LA/$HELPER_LABEL.plist" >/dev/null || die "Couldn't write valid launch agents."
  agent_in "$SRV_LABEL" || die "Couldn't start $SRV_LABEL. See $LOG"
  agent_in "$HELPER_LABEL" || die "Couldn't start $HELPER_LABEL. See $HM/helper.log"
fi

# ======================= start: Linux systemd user services =======================
if [ "$MANAGER" = systemd ]; then
  mkdir -p "$SU"
  q() { printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"; }   # systemd-quote one argument
  for u in $ALL_UNITS; do [ "$u" != "$SRV_UNIT" ] && { systemctl --user disable "$u" 2>/dev/null || true; rm -f "$SU/$u"; }; done
  EXEC=""; for a in "${SRV[@]}"; do EXEC="$EXEC $(q "$a")"; done
  ENV_LINES=""; for e in "${ENVS[@]}" HMMS_MANAGER=systemd HMMS_MLX_UNIT="$SRV_UNIT"; do ENV_LINES="${ENV_LINES}Environment=$(q "$e")
"; done
  cat > "$SU/$SRV_UNIT" <<EOF
[Unit]
Description=MSMS: $NAME model server
After=network-online.target

[Service]
ExecStart=${EXEC# }
${ENV_LINES}Restart=always
RestartSec=2
StandardOutput=append:$LOG
StandardError=append:$LOG

[Install]
WantedBy=default.target
EOF
  cat > "$SU/$HELPER_UNIT" <<EOF
[Unit]
Description=MSMS: helper the widgets talk to
After=network-online.target

[Service]
ExecStart=$(q "$HPY") $(q "$HM/status_server.py")
${ENV_LINES}Restart=always
RestartSec=2
StandardOutput=append:$HM/helper.log
StandardError=append:$HM/helper.log

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable "$SRV_UNIT" "$HELPER_UNIT" >/dev/null 2>&1
  systemctl --user restart "$SRV_UNIT" "$HELPER_UNIT" || die "Couldn't start the services. See: journalctl --user -u $SRV_UNIT"
  if command -v loginctl >/dev/null && [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null || echo no)" != yes ]; then
    say ""
    say "  Right now the model server stops when you log out of this machine."
    if yesno "  Keep it running after logout and start it at boot? (may ask for your password)" y; then
      loginctl enable-linger "$USER" 2>/dev/null || sudo loginctl enable-linger "$USER" || say "  Couldn't enable that; it will run while you're logged in."
    fi
  fi
fi

# ======================= start: supervisor (no service manager) =======================
if [ "$MANAGER" = supervisor ]; then
  say "  No systemd here: the MSMS helper will run $NAME itself and restart it if it stops."
  {
    echo '#!/usr/bin/env bash'
    echo "# Starts the MSMS helper, which starts and supervises the $NAME server (HMMS_MANAGER=supervisor)."
    echo "pkill -f '$HM/status_server.py' 2>/dev/null"
    echo "sleep 1"
    printf 'cd %q && env' "$HM"
    for e in "${ENVS[@]}" HMMS_MANAGER=supervisor HMMS_SERVER_CMD_FILE="$HM/server-cmd.json"; do printf ' %q' "$e"; done
    printf ' nohup %q %q >> %q 2>&1 &\n' "$HPY" "$HM/status_server.py" "$HM/helper.log"
  } > "$HM/start.sh"
  chmod +x "$HM/start.sh"
  "$HM/start.sh"
  if command -v crontab >/dev/null; then
    if yesno "  Start MSMS and $NAME automatically at boot (adds an @reboot line to your crontab)?" y; then
      (crontab -l 2>/dev/null | grep -v "$HM/start.sh"; echo "@reboot $HM/start.sh") | crontab -
    fi
  else
    say "  To start it again after a reboot, run: $HM/start.sh"
  fi
fi

# ======================= wait until it answers =======================
say ""
printf "  Starting %s " "$NAME"
OK=""; S=""
for i in $(seq 1 120); do
  if S=$(curl -fsS -m 2 "http://$LOCAL:$HPORT/status" 2>/dev/null); then
    if printf '%s' "$S" | grep -q '"live"'; then OK=1; break; fi
    if [ "${LMODE:-}" = router ] && printf '%s' "$S" | grep -q '"server": "up"'; then OK=1; break; fi
  fi
  printf "."; sleep 2
done
say ""
if [ -n "$OK" ]; then say "  \033[32mMSMS server part is running ($NAME, $MANAGER).\033[0m"
else say "  \033[33mInstalled, but it isn't live yet (a first MLX run downloads the model; big models take a while).\033[0m"
     say "  Logs: $LOG and $HM/helper.log"; fi
if [ "${LMODE:-}" = router ] && [ -n "$S" ]; then
  IDS=$(printf '%s' "$S" | "$PYTHON_ANY" -c 'import json,sys; print("\n".join("    " + m["id"] for m in json.load(sys.stdin).get("models", [])))' 2>/dev/null || true)
  if [ -n "$IDS" ]; then say ""; say "  In router mode, Hermes picks the model by name. Set Hermes's model to one of these:"; say "$IDS"; fi
fi
say ""
say "  Point Hermes at:      http://$REACH:$PORT/v1"
say "  MSMS helper address:  http://$REACH:$HPORT"
say ""
say "  Now, on each machine where you use Hermes, run ONE line:"
say "    Windows (PowerShell):  irm $RAW/clients/windows/install.ps1 | iex"
say "    Linux:                 curl -fsSL $RAW/clients/linux/install.sh | bash"
say ""
