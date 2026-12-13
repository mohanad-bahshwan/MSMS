# HMMS: Hermes MLX Model Status

An always-on-top LED pill that shows, live, which of your **MLX** models is ready to chat, loading, or offloaded. It's made for people who run models with [`mlx_lm.server`](https://github.com/ml-explore/mlx-lm) on a Mac or Linux machine and chat with them from another machine through [Hermes Agent](https://github.com/NousResearch/hermes-agent).

![HMMS in every state](docs/preview.png)

- 🟢 **Green: LIVE.** The model is loaded and can reply.
- 🔵 **Blue, flashing faster and faster: LOADING ("revving up").** A bar fills as the weights reach memory, then the pill double-flashes green: locked and loaded.
- 🔴 **Red: OFFLOADED.** The model isn't in memory. A 🔒 means it's too big for the machine's memory and is blocked.
- ✨ **Reading / writing.** While the live model reads your prompt, a mint light sweeps across it with the read %. While it writes, the LED shimmers and shows tokens per second.
- **Click a model** to load or offload it. **Hover over it** to see its full name. Use the **power button** to restart, stop or start MLX.
- **Short names.** `Qwen2.5-7B-Instruct-4bit` shows as **Qwen2.5**. Models that share a name get one extra word, e.g. **Qwen2.5 Coder**.
- **Follows Hermes.** The pill appears when you start Hermes and disappears when you close it.
- **Hide arrow.** Slide the pill off to the right edge, then click the arrow tab to bring it back.

**Where it runs:**

| Part | Runs on |
|---|---|
| **Server part** (next to MLX) | Anywhere MLX runs: **macOS on Apple Silicon**, **Linux with an NVIDIA GPU (CUDA)**, **Linux on CPU**, and **Windows through WSL** (Ubuntu) |
| **Widget** (where you chat) | **Windows** and **Linux** |

The server and the widget can be on the same machine or on different ones.

## Quick start

**What you need first:**
1. **A machine that runs MLX** (`mlx-lm`): an Apple Silicon Mac, or Linux with MLX (NVIDIA GPU or CPU). HMMS shows the models on this machine. MLX doesn't run on Intel Macs or natively on Windows, but it does run in WSL.
2. **A private network between your PC and that machine**, e.g. [Tailscale](https://tailscale.com) or the same home network. If they're the same machine, there's nothing to set up.
3. *(Optional)* **[Hermes Agent](https://github.com/NousResearch/hermes-agent)** on your PC. With it, the pill appears only while Hermes runs; without it, the pill is always shown.

**Step 1: on the machine running MLX**, once (Terminal; on Windows, in WSL):

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash
```

**Step 2: on each PC where you chat**, pick yours:

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/windows/install.ps1 | iex
```

Linux (terminal):

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/linux/install.sh | bash
```

The installer suggests your MLX machine's address (read from Hermes's settings) and asks **"Use this address? (Y/n)"**, then installs and starts the widget. **Run the same line again any time to update** to the latest version or to change your answers. These links always point to the newest release.

Details for each step are in [Install](#install) below.

---

## How it works

```
 Windows / Linux PC                        MLX machine (Mac / Linux / WSL)
┌──────────────────────┐   your private    ┌──────────────────────────────────────────┐
│ Hermes ──────────────┼───── network ─────┼─▶ mlx_lm.server :8080  (via HMMS wrapper) │
│                      │  (Tailscale/LAN)  │                                          │
│ HMMS widget ─────────┼───────────────────┼─▶ HMMS helper   :8090                     │
└──────────────────────┘                   └──────────────────────────────────────────┘
```

- **HMMS wrapper** (`server/mlx_server_wrapped.py`) starts `mlx_lm.server` **unchanged**, with the same model, address and port, so Hermes needs no changes. It records which model is loaded, load progress, prompt reading % and writing speed. It also refuses models too big for the machine's model memory (unified memory on Apple Silicon, GPU memory on NVIDIA, RAM on CPU) instead of letting the server crash with an out-of-memory error.
- **HMMS helper** (`server/status_server.py`) reports all of that on port 8090 and carries out Load / Offload / Restart / Stop / Start.
- **HMMS widget** (`clients/`) polls the helper once a second and draws the pill.

## Install

### 1. On the machine running MLX

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash
```

| System | How HMMS keeps MLX running |
|---|---|
| macOS (Apple Silicon) | launch agents `io.hmms.mlxserver` and `io.hmms.helper` |
| Linux with systemd | user services `hmms-mlx.service` and `hmms-helper.service` (it offers to keep them running after logout) |
| Linux without systemd (WSL, containers) | the HMMS helper runs MLX itself and restarts it if it stops; an `@reboot` crontab line starts it at boot |

- **Finding Python:** it looks for a Python with `mlx-lm`, or offers to create one. On Linux, it installs `mlx[cuda]` if it finds an NVIDIA GPU, and `mlx[cpu]` otherwise.
- **Your existing MLX service:** if it finds one (a launch agent or systemd unit running `mlx_lm.server`), it reuses its model, address and port, and keeps the original as a backup.
- **Questions:** it asks for the default model, the address to listen on (it suggests your Tailscale or LAN IP) and the ports.
- **When it's done,** it prints the address to give Hermes, plus the one-line installers for your PCs.

### 2. On each PC where you use Hermes

**Windows** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/windows/install.ps1 | iex
```

**Linux:**

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/linux/install.sh | bash
```

The installer:

1. Reads Hermes's own config to find your MLX machine, shows the suggested helper address and asks **"Use this address? (Y/n)"**. Answer `n` to type a different one.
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
| `server` | HMMS helper address, e.g. `http://my-mlx-box.tailnet.ts.net:8090` |
| `follow_hermes` | `true`: show only while Hermes runs |
| `hermes_gateway` | `true`: Hermes's background gateway counts as running |
| `hidden` | model ids not shown in the pill |

**Server** settings are environment variables in the launch agents (`~/Library/LaunchAgents/io.hmms.*.plist`), the systemd units (`~/.config/systemd/user/hmms-*.service`) or `~/.hmms/start.sh`:

| Variable | Default | Meaning |
|---|---|---|
| `HMMS_HOST` | `127.0.0.1` | address the helper listens on (same as MLX) |
| `HMMS_PORT` | `8090` | helper port |
| `HMMS_MLX_URL` | `http://HMMS_HOST:8080` | the MLX server |
| `HMMS_MEM_FRACTION` | `0.70` | largest model allowed, as a share of the model memory |
| `HMMS_MEMORY_GB` | detected | override the model memory if detection is wrong |
| `HMMS_MANAGER` | `launchd` / `systemd` | what runs MLX: `launchd`, `systemd` or `supervisor` |

Linux only: if your desktop won't keep the pill on top, or won't let you drag it, start it with `HMMS_HINT=utility`.

## Uninstall

```bash
# MLX machine (server part; your original MLX service is put back)
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash -s -- --uninstall
# Linux widget
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/linux/install.sh | bash -s -- --uninstall
```

```powershell
# Windows widget
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/windows/install.ps1))) -Uninstall
```

## Security

The helper can **switch, stop and start** your models. Anyone who can reach port 8090 can do that too. Keep it on a private network such as [Tailscale](https://tailscale.com) or your home LAN, and **never** expose it to the internet. Control requests must carry an `X-ModelState: 1` header, which stops web pages from triggering them. That header isn't a password, though.

## Troubleshooting

- **"Can't reach …/status"**: check the server part is installed on the MLX machine and that both machines are on the same network. On the MLX machine, run `curl http://<address>:8090/status`.
- **WSL**: by default, other machines can't reach WSL. Install Tailscale inside WSL, or turn on [mirrored networking](https://learn.microsoft.com/windows/wsl/networking#mirrored-mode-networking), and use that address.
- **The pill doesn't appear with Hermes**: run the installer again and answer **No** to "only while Hermes runs" to confirm the widget works. Then [open an issue](https://github.com/mohanad-bahshwan/HMMS/issues) and say how you start Hermes.
- **A model is "too big"**: weights larger than 70% of the model memory are refused to protect the server. Raise `HMMS_MEM_FRACTION` at your own risk.
- **Logs**: `~/.hmms/mlx-server.log` and `~/.hmms/helper.log` on the MLX machine (with systemd also `journalctl --user -u hmms-mlx`).
- **Linux server support is new**: it has been tested in parts, but not yet on a real NVIDIA or CPU Linux machine end to end. Please [report how it goes](https://github.com/mohanad-bahshwan/HMMS/issues).

## Contributing

Pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how the pieces fit together and how to test your changes. Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
