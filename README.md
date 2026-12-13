# MSMS: Model Server Memory Status

An always-on-top LED pill that shows, live, which models are in memory on every AI server you run: loaded, loading, or offloaded, and lets you load and unload them. It works with **[MLX](https://github.com/ml-explore/mlx-lm)** (`mlx_lm.server`), **[llama.cpp](https://github.com/ggml-org/llama.cpp)** (`llama-server`), **Stable Diffusion** (A1111 / Forge), **ComfyUI** and **SillyTavern**, on the same machine or from another one. If you use [Hermes Agent](https://github.com/NousResearch/hermes-agent), it finds your servers in Hermes's settings and appears while Hermes runs.

*Formerly **HMMS** (Hermes MLX Model Status). Old links and installs keep working; they update to MSMS by themselves.*

![MSMS in every state](docs/preview.png)

- 🟢 **Green: LIVE.** The model is loaded and can reply.
- 🔵 **Blue, flashing faster and faster: LOADING ("revving up").** A bar fills as the weights reach memory, then the pill double-flashes green: locked and loaded.
- 🔴 **Red: OFFLOADED.** The model isn't in memory. A 🔒 means it's too big for the machine's memory and is blocked.
- ✨ **Reading / writing.** While the live model reads your prompt, a mint light sweeps across it with the read %. While it writes, the LED shimmers and shows tokens per second.
- **Click a model** to load or offload it. **Hover over it** to see its full name. Use the **power button** to restart, stop or start the model server.
- **Short names.** `Qwen2.5-7B-Instruct-4bit` shows as **Qwen2.5**. Models that share a name get one extra word, e.g. **Qwen2.5 Coder**.
- **Follows Hermes.** The pill appears when you start Hermes and disappears when you close it.
- **Hide arrow.** Slide the pill off to the right edge, then click the arrow tab to bring it back.

**Where it runs:**

| Part | Runs on |
|---|---|
| **Server part** with **MLX** | **macOS on Apple Silicon**, **Linux with an NVIDIA GPU (CUDA)**, **Linux on CPU**, **Windows through WSL** |
| **Server part** with **llama.cpp** | **Windows**, **Linux** and **macOS** (Apple Silicon or Intel), with any GPU llama.cpp supports, or CPU only |
| **Widget** (where you chat) | **Windows** and **Linux** |

The server and the widget can be on the same machine or on different ones.

## Quick start

<p align="center"><img src="docs/where-to-run.svg" alt="Step 1 runs on the computer with your models (llama.cpp or MLX); Step 2 runs on the computer with Hermes, where the pill shows up" width="900"></p>

**What you need first:**
1. **A machine that runs your models** with MLX (`mlx-lm`) or llama.cpp (`llama-server`). MSMS shows the models on this machine. The installers can install either one for you.
2. **A private network between your PC and that machine**, e.g. [Tailscale](https://tailscale.com) or the same home network. If they're the same machine, there's nothing to set up.
3. *(Optional)* **[Hermes Agent](https://github.com/NousResearch/hermes-agent)** on your PC. With it, the pill appears only while Hermes runs; without it, the pill is always shown.

> **Models on one computer, Hermes on another?** (e.g. llama.cpp on a Windows PC, Hermes on a Linux box) Run **Step 1 on the computer with the models** and **Step 2 on the computer with Hermes**. Don't run Step 1 on the Hermes computer: it has no models to show.

**Step 1: on the machine running your models**, once. If your model server is already running, the installer picks up its settings: press Enter to keep them.

Mac or Linux (Terminal), for MLX or llama.cpp:

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash
```

Windows with llama.cpp (PowerShell):

```powershell
irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.ps1 | iex
```

**Step 2: on each PC where you chat**, pick yours:

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/windows/install.ps1 | iex
```

Linux (terminal):

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/linux/install.sh | bash
```

The installer finds **every** model server address in Hermes's settings (main model, custom providers, fallbacks, ...), checks which ones already answer, and shows a numbered list. Then it installs and starts the widget.

**Stable Diffusion, ComfyUI, SillyTavern:** the Step 1 installer asks *"Do you also run any of these on this computer: A1111 / Forge, ComfyUI or SillyTavern?"*. Say yes and it sets each up in turn (port, models folder). Already installed? Just run the Step 1 line again.

With more than one server, the pill turns into **one row of servers** with a **drawer** for the one you open:

![One row of servers, the open one's models below](docs/servers.png)

- **The light** next to each name: 🟢 a model is in memory · 🔵 loading · 🟡 running, nothing loaded · 🔴 offline.
- **The count** is models in memory / models installed (`1/4`). "no models" in red means its folder is empty.
- **The dots** are one per model, green in memory, red not. A busy server also shows `45%` or `31 t/s`.
- **Click a server's name** and its models slide open in the drawer below, edged in its colour, with a notch pointing at it. Click again to close it. Drag a name to move the pill.
- **Never wider than your screen.** Lots of models wrap onto more rows (up to 5; past that the last one says "+N more" and opens the full list). One server with many models wraps the same way.
- **Click a model** to load or unload it (A1111 needs `--api`). For ComfyUI you can free VRAM; it loads models itself when a workflow runs.

**Updating:** when a new version is out, a green dot appears on the pill's power button. Open the power menu and click **Update available**: the widget updates itself from GitHub and restarts, keeping your settings. Nothing updates until you click it.

**Picking servers:**
- **One server:** type its number, e.g. `2`.
- **Several servers:** type the numbers separated by commas: `1,3` means servers 1 and 3; `1,2,3,4` means servers 1, 2, 3 and 4. Each server gets its own pill, stacked one under the other and labelled with its name (e.g. **llama.cpp · RTX**).
- **An address that isn't listed:** choose the last number, *Enter an address manually*. You can type several there too, separated by commas.

Run the line again to add or remove servers: Enter keeps the ones you picked last time. **Run the same line again any time to update** to the latest version or to change your answers. These links always point to the newest release.

Details for each step are in [Install](#install) below.

---

## Memory gauge

Under the models, the pill shows the host's **real memory**: all of it, and what's using it. It reads the host's actual memory (unified memory on a Mac, RAM on a PC), and with an NVIDIA card a second bar for the GPU.

![The memory gauge](docs/memory.png)

- **Grey: System & apps.** The OS, your browser, everything that isn't AI.
- **A colour per model: its weights**, and right next to it, **striped in the same colour: its context**. The context is the KV cache: the chat, the model's thinking, documents you gave it, everything it holds right now. It grows as the chat gets longer, and the stripes drift to show it.
- **Blue stripes: MLX cache**, memory MLX keeps for reuse and gives back when needed.
- **Orange / purple / pink: A1111, ComfyUI, SillyTavern.**
- **The dark rest is free.** The figure on the right turns amber above 80% and red above 90%, and the end of the bar pulses.

**Hover** any piece to see what it is, its size and its share. **Click** the bar for the full breakdown. Turn it off or on from the power menu ("Hide memory gauge").

Where the numbers come from: MLX reports its weights, context and cache directly. For llama.cpp, A1111 and ComfyUI the helper measures their processes (on a GPU, their GPU memory too); a model's weights are its file size, and the rest of what that process uses is its context and buffers. System is everything the OS counts as used minus the AI parts.

## How it works

```
 Windows / Linux PC                        Model server (Mac / Linux / Windows)
┌──────────────────────┐   your private    ┌──────────────────────────────────────────┐
│ Hermes ──────────────┼───── network ─────┼─▶ mlx_lm.server or llama-server :8080    │
│                      │  (Tailscale/LAN)  │                                          │
│ MSMS widget ─────────┼───────────────────┼─▶ MSMS helper   :8090                     │
└──────────────────────┘                   └──────────────────────────────────────────┘
```

With **llama.cpp**, the helper reads `llama-server`'s own API: `/health`, `/models` and `/slots`. In **router mode** (`llama-server --models-dir <folder>`, no `-m`), every `.gguf` in the folder shows in the pill and can be loaded or offloaded, and several can be live at once. With a single `-m model.gguf`, the pill shows that model live or dead, and offloading stops the server.

With **MLX**:

- **MSMS wrapper** (`server/mlx_server_wrapped.py`) starts `mlx_lm.server` **unchanged**, with the same model, address and port, so Hermes needs no changes. It records which model is loaded, load progress, prompt reading % and writing speed. It also refuses models too big for the machine's model memory (unified memory on Apple Silicon, GPU memory on NVIDIA, RAM on CPU) instead of letting the server crash with an out-of-memory error.
- **MSMS helper** (`server/status_server.py`) reports all of that on port 8090 and carries out Load / Offload / Restart / Stop / Start. It's the same file for MLX and llama.cpp, standard-library Python only.
- **MSMS widget** (`clients/`) polls the helper once a second and draws the pill.

## Install

### 1. On the machine running your models

**Mac or Linux** (MLX or llama.cpp; it asks which, or add `-s -- --llamacpp` / `-s -- --mlx`):

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash
```

**Windows** (llama.cpp):

```powershell
irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.ps1 | iex
```

| System | How MSMS keeps the model server running |
|---|---|
| macOS | launch agents `io.hmms.mlxserver` or `io.hmms.llamaserver`, and `io.hmms.helper` |
| Linux with systemd | user services `hmms-mlx.service` or `hmms-llama.service`, and `hmms-helper.service` (it offers to keep them running after logout) |
| Linux without systemd (WSL, containers) | the MSMS helper runs the server itself and restarts it if it stops; an `@reboot` crontab line starts it at boot |
| Windows | the MSMS helper runs `llama-server` itself (hidden, restarted if it stops); a Startup shortcut starts it at login |

- **Your existing setup:** if it finds an `mlx_lm.server` or `llama-server` already set up (a launch agent, a systemd unit or, on Windows, a running `llama-server`), it reuses its model, address, port and options. Any original service is kept as a backup.
- **Missing software:** it offers to install what's missing. For MLX: a Python with `mlx-lm` (`mlx[cuda]` with an NVIDIA GPU, `mlx[cpu]` otherwise). For llama.cpp: `llama-server` with Homebrew or winget, plus Python 3 for the helper on Windows.
- **llama.cpp router mode** (recommended): you pick a folder of `.gguf` files and how many models may be loaded at once. **Hermes must then name the model it wants**: the installer lists the names to put in Hermes's model setting.
- **Questions:** it lists every address of the machine (Tailscale, LAN, all networks, this machine only) as numbered options, plus "Enter an address manually", then asks for the ports. On Windows, it offers to open those ports in Windows Firewall for your LAN and Tailscale only.
- **When it's done,** it prints the address to give Hermes, plus the one-line installers for your PCs.
- **Run it yourself instead (scripts, agents, your own launcher):** on Windows, answer **No** to "Let MSMS run llama-server?". MSMS then never starts, stops or restarts llama-server; it only watches the one you start, and asks just where that server answers. The pill shows live / loading / offloaded; in router mode you can still load and offload from the pill (through llama-server's own API). Re-run the installer to switch either way.

### 2. On each PC where you use Hermes

**Windows** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/windows/install.ps1 | iex
```

**Linux:**

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/linux/install.sh | bash
```

The installer:

1. Reads Hermes's settings (`config.yaml` and `.env`) and lists **every** model server address in them, by name (e.g. `1) Venus`, `2) RTX`), each marked "MSMS ready" or "no MSMS helper answering yet". Pick a number, several numbers separated by commas (`1,3`) for one pill per server, or the last option to type an address manually. Cloud APIs (OpenRouter, OpenAI, ...) are left out.
2. Checks the helper answers and lists your models.
3. Asks whether to **show the widget only while Hermes runs** (default yes), and whether Hermes's always-on **gateway** counts as "running" (default no, so only the Hermes CLI or app you open counts).
4. Installs the widget, sets it to start at login, and starts it.

To change your answers or update to the latest version, **run the same line again**.

## Using it

| Do this | Get this |
|---|---|
| Hover over a model | Its full name, state and size slide out under the pill |
| Click a model | Menu: **Load** (unloads the current model) · **Offload** · **Hide from pill** |
| Power button (⏻) or right-click | **Restart / Stop / Start MLX** (each confirms first) · choose which models to show · reset position · close |
| Chevron (›) | Slide the pill away to the right edge; click the arrow tab to bring it back |
| Drag the pill | Move it (it remembers where) |

`mlx_lm.server` holds **one model at a time**. Loading another model unloads the current one, and whatever Hermes asks for gets loaded. If you offload a model and then message Hermes, the model comes back. The pill always shows what's really happening.

## Configuration

**Widget** settings live in `%APPDATA%\HMMS\config.json` (Windows) or `~/.config/hmms/config.json` (Linux):

| Key | Meaning |
|---|---|
| `server` | MSMS helper address, e.g. `http://my-mlx-box.tailnet.ts.net:8090` |
| `follow_hermes` | `true`: show only while Hermes runs |
| `hermes_gateway` | `true`: Hermes's background gateway counts as running |
| `hidden` | model ids not shown in the pill |

**Server** settings are environment variables in the launch agents (`~/Library/LaunchAgents/io.hmms.*.plist`), the systemd units (`~/.config/systemd/user/hmms-*.service`), `~/.hmms/start.sh`, or on Windows `%LOCALAPPDATA%\HMMS-Server\start.ps1`. Running the installer again is the easy way to change them.

| Variable | Default | Meaning |
|---|---|---|
| `HMMS_BACKEND` | `mlx` | `mlx` or `llamacpp` |
| `HMMS_HOST` | `127.0.0.1` | address the helper listens on (same as the model server) |
| `HMMS_PORT` | `8090` | helper port |
| `HMMS_SERVER_URL` | `http://HMMS_HOST:8080` | the model server (`HMMS_MLX_URL` also works) |
| `HMMS_MANAGER` | per system | what runs the model server: `launchd`, `systemd`, `supervisor` (the helper runs it), or `none` (you run it; MSMS only watches) |
| `HMMS_SERVER_CMD_FILE` | `server-cmd.json` | `supervisor` mode: the server command, as a JSON list |
| `HMMS_MODELS_DIR` | | llama.cpp: the `.gguf` folder (for model sizes) |
| `HMMS_MODELS_MAX` | | llama.cpp router mode: `--models-max`, so the pill knows if loading one model unloads another |
| `HMMS_MEM_FRACTION` | `0.70` | MLX: largest model allowed, as a share of the model memory |
| `HMMS_MEMORY_GB` | detected | MLX: override the model memory if detection is wrong |

Linux only: if your desktop won't keep the pill on top, or won't let you drag it, start it with `HMMS_HINT=utility`.

## Uninstall

```bash
# Server part on Mac / Linux (your original service is put back)
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash -s -- --uninstall
# Linux widget
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/linux/install.sh | bash -s -- --uninstall
```

```powershell
# Server part on Windows (llama.cpp)
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.ps1))) -Uninstall
# Windows widget
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/clients/windows/install.ps1))) -Uninstall
```

## Security

The helper can **switch, stop and start** your models. Anyone who can reach port 8090 can do that too. Keep it on a private network such as [Tailscale](https://tailscale.com) or your home LAN, and **never** expose it to the internet. Control requests must carry an `X-ModelState: 1` header, which stops web pages from triggering them. That header isn't a password, though.

## Troubleshooting

- **"Can't reach …/status"**: check the server part is installed on the machine running your models and that both machines are on the same network. On that machine, run `curl http://<address>:8090/status`. **On Windows**, also check Windows Firewall allows ports 8080 and 8090 (the server installer offers to add the rule).
- **llama.cpp: Hermes gets "model not found"**: in router mode, Hermes's model setting must be one of the names in the pill (hover a model to see its full name).
- **llama.cpp: no reading / writing light**: that comes from `llama-server`'s `/slots` endpoint. Don't start it with `--no-slots`.
- **WSL**: by default, other machines can't reach WSL. Install Tailscale inside WSL, or turn on [mirrored networking](https://learn.microsoft.com/windows/wsl/networking#mirrored-mode-networking), and use that address.
- **The pill doesn't appear with Hermes**: run the installer again and answer **No** to "only while Hermes runs" to confirm the widget works. Then [open an issue](https://github.com/mohanad-bahshwan/MSMS/issues) and say how you start Hermes.
- **A model is "too big"** (MLX): weights larger than 70% of the model memory are refused to protect the server. Raise `HMMS_MEM_FRACTION` at your own risk.
- **Logs**: `~/.hmms/mlx-server.log` or `~/.hmms/llama-server.log`, and `~/.hmms/helper.log` (with systemd also `journalctl --user -u hmms-mlx` or `-u hmms-llama`). On Windows: `%LOCALAPPDATA%\HMMS-Server\llama-server.log` and `helper.log`.
- **New in 1.1 / 1.2**: the Linux MLX server, llama.cpp support and the Windows server installer have been tested in parts against simulated servers, but not yet end to end on real hardware. Please [report how it goes](https://github.com/mohanad-bahshwan/MSMS/issues).

## Contributing

Pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how the pieces fit together and how to test your changes. Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
