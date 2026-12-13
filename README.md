# HMMS: Hermes MLX Model Status

An always-on-top LED pill that shows, live, which of your **MLX** models is ready to chat, loading, or offloaded. It's made for people who run models on a Mac with [`mlx_lm.server`](https://github.com/ml-explore/mlx-lm) and chat with them from another machine through [Hermes Agent](https://github.com/NousResearch/hermes-agent).

![HMMS in every state](docs/preview.png)

- 🟢 **Green: LIVE.** The model is loaded and can reply.
- 🔵 **Blue, flashing faster and faster: LOADING ("revving up").** A bar fills as the weights reach memory, then the pill double-flashes green: locked and loaded.
- 🔴 **Red: OFFLOADED.** The model isn't in memory. A 🔒 means it's too big for the Mac and is blocked.
- ✨ **Reading / writing.** While the live model reads your prompt, a mint light sweeps across it with the read %. While it writes, the LED shimmers and shows tokens per second.
- **Click a model** to load or offload it. **Hover over it** to see its full name. Use the **power button** to restart, stop or start MLX.
- **Short names.** `Qwen2.5-7B-Instruct-4bit` shows as **Qwen2.5**. Models that share a name get one extra word, e.g. **Qwen2.5 Coder**.
- **Follows Hermes.** The pill appears when you start Hermes and disappears when you close it.
- **Hide arrow.** Slide the pill off to the right edge, then click the arrow tab to bring it back.

Runs on **Windows** and **Linux** (the machines where you use Hermes). The server part runs on the **Apple Silicon Mac** with MLX.

## Quick start

**What you need first:**
1. **An Apple Silicon Mac running MLX** (`mlx-lm`). HMMS shows the models of this Mac.
2. **A private network between your PC and that Mac**, e.g. [Tailscale](https://tailscale.com) or the same home network.
3. *(Optional)* **[Hermes Agent](https://github.com/NousResearch/hermes-agent)** on your PC. With it, the pill appears only while Hermes runs; without it, the pill is always shown.

**Step 1: on the Mac running MLX**, once (Terminal):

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

The installer suggests your Mac's address (read from Hermes's settings) and asks **"Use this address? (Y/n)"**, then installs and starts the widget. **Run the same line again any time to update** to the latest version or to change your answers. These links always point to the newest release.

Details for each step are in [Install](#install) below.

---

## How it works

```
 Windows / Linux PC                          Mac with MLX (Apple Silicon)
┌──────────────────────┐   your private    ┌──────────────────────────────────────────┐
│ Hermes ──────────────┼───── network ─────┼─▶ mlx_lm.server :8080  (via HMMS wrapper) │
│                      │  (Tailscale/LAN)  │                                          │
│ HMMS widget ─────────┼───────────────────┼─▶ HMMS helper   :8090                     │
└──────────────────────┘                   └──────────────────────────────────────────┘
```

- **HMMS wrapper** (`server/mlx_server_wrapped.py`) starts `mlx_lm.server` **unchanged**, with the same model, address and port, so Hermes needs no changes. It records which model is loaded, load progress, prompt reading % and writing speed. It also refuses models too big for the Mac's memory instead of letting the server crash with a Metal out-of-memory error.
- **HMMS helper** (`server/status_server.py`) reports all of that on port 8090 and carries out Load / Offload / Restart / Stop / Start.
- **HMMS widget** (`clients/`) polls the helper once a second and draws the pill.

## Install

### 1. On the Mac running MLX

```bash
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash
```

- **Finding Python:** it looks for a Python with `mlx-lm`, or offers to create one.
- **Your existing MLX launch agent:** if it finds one, it reuses its model, address and port, and keeps the original as a backup.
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

1. Reads Hermes's own config to find your Mac, shows the suggested helper address and asks **"Use this address? (Y/n)"**. Answer `n` to type a different one.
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
| `server` | HMMS helper address, e.g. `http://my-mac.tailnet.ts.net:8090` |
| `follow_hermes` | `true`: show only while Hermes runs |
| `hermes_gateway` | `true`: Hermes's background gateway counts as running |
| `hidden` | model ids not shown in the pill |

**Server** settings are environment variables in the launch agents `~/Library/LaunchAgents/io.hmms.*.plist`:

| Variable | Default | Meaning |
|---|---|---|
| `HMMS_HOST` | `127.0.0.1` | address the helper listens on (same as MLX) |
| `HMMS_PORT` | `8090` | helper port |
| `HMMS_MLX_URL` | `http://HMMS_HOST:8080` | the MLX server |
| `HMMS_MEM_FRACTION` | `0.70` | largest model allowed, as a share of the Mac's memory |

Linux only: if your desktop won't keep the pill on top, or won't let you drag it, start it with `HMMS_HINT=utility`.

## Uninstall

```bash
# Mac (server part; your original MLX launch agent is put back)
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/server/install.sh | bash -s -- --uninstall
# Linux
curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/linux/install.sh | bash -s -- --uninstall
```

```powershell
# Windows
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/mohanad-bahshwan/HMMS/main/clients/windows/install.ps1))) -Uninstall
```

## Security

The helper can **switch, stop and start** your models. Anyone who can reach port 8090 can do that too. Keep it on a private network such as [Tailscale](https://tailscale.com) or your home LAN, and **never** expose it to the internet. Control requests must carry an `X-ModelState: 1` header, which stops web pages from triggering them. That header isn't a password, though.

## Troubleshooting

- **"Can't reach …/status"**: check the server part is installed on the Mac and that both machines are on the same network. On the Mac, run `curl http://<address>:8090/status`.
- **The pill doesn't appear with Hermes**: run the installer again and answer **No** to "only while Hermes runs" to confirm the widget works. Then [open an issue](https://github.com/mohanad-bahshwan/HMMS/issues) and say how you start Hermes.
- **A model is "too big"**: weights larger than 70% of the Mac's memory are refused to protect the server. Raise `HMMS_MEM_FRACTION` at your own risk.
- **Logs**: `~/.hmms/mlx-server.log` and `~/.hmms/helper.log` on the Mac.

## Contributing

Pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how the pieces fit together and how to test your changes. Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
