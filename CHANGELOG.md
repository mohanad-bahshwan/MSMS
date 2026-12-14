# Changelog

## 1.12.2

Fixes Linux (or any other machine) not reaching a Windows server PC.

- **Server install on Windows picks an address other machines can reach.** It used to offer the PC's first address, often a WSL, Hyper-V, Docker or VirtualBox one that nothing else can reach. It now skips virtual network cards and defaults to "all networks of this PC" (LAN and Tailscale). A saved address that isn't on a real network card is flagged and not offered as the default.
- **Windows Firewall is really opened.** The rule is fixed when it exists but for other ports. It covers all private LAN ranges, not only the PC's own subnet. Inbound *block* rules on Python / llama-server, which Windows leaves when its "allow access?" pop-up is cancelled and which beat every allow rule, are removed. Allow rules for those programs (on MSMS's ports only) stop the pop-up from coming back. The installer checks the result and says if it didn't take.
- **The address printed at the end is an IP**, not the Windows PC name, which Linux can't look up.
- **Linux: the helper is never sent through an internet proxy** (http_proxy), in the installer or the widget. When it can't connect, the installer says why: name not found, port closed, or no answer (firewall).

## 1.12.1

- **Logo: green and blue, tight and interlocked.** The first "MS" is full of the ready green, the second "MS" half full of the revving blue. The letters are pulled together so they overlap, each cutting a thin gap into the one before it. Drawn as letter outlines, so the half-full line sits exactly halfway up.

## 1.12.0

- **MSMS logo.** The memory bar's label is now the MSMS logo: letters as little memory gauges, the first "MS" full of orange (model weights), the second "MS" half full of blue (context).
- **The bar's name moved into the bar.** MEMORY (or RAM) is written centred in the bar's free part, cut short if the free part is narrow.
- Windows: the word in the free part of the bar didn't show at all since 1.11.5; fixed.

## 1.11.19

- **Off is grey, not red.** A model that isn't loaded (and a server that's offline) shows a grey light with no glow.

## 1.11.18

- **Windows: label left, power right, models centred.** The server label stays at the left end and the power / hide buttons at the right end; the models sit in the middle with equal space on both sides.

## 1.11.17

- **Windows: the top row stays together, centred.** The server label, the models and the power / hide buttons sit side by side in the middle of the widget; the extra width the memory bar needs is split evenly on both sides (no more power button stranded at the right end).

## 1.11.16

- **Windows: a drop line shows while you drag into a side.** Push the widget against the left or right edge and a glowing blue line runs down that whole edge before you let go; release there and it tucks into that side.
- **Windows: a lone model is centred** in the widget instead of sitting at the left.

## 1.11.15

- **Windows: shove the widget into a side of the screen to tuck it away.** Drag it against the left or right edge and it slides into a small tab on that side (like window snapping); click the tab and it comes back where it was. The › button tucks it into the nearer side.

## 1.11.14

- **No green flash when a model finishes loading.** The light simply turns solid green.

## 1.11.13

- **No light sweeping across the pill while revving.** The filling light and the % already show it.

## 1.11.12

- **Updates show up right away.** GitHub's raw file server caches a branch for ~5 minutes, so new versions took that long to appear (and an update could even fetch the old file). The widgets and the helper now ask git which commit `main` is on (never cached) and fetch files at that commit.

## 1.11.11

- **The light is a fill gauge while revving.** Loading a model or reading the prompt, the model's light is an empty circle filling with blue from the bottom (0%) to the top (100%); when it's done it turns solid green.

## 1.11.10

- **Status line readable, right below the name.** "Reading 64%" / "31 t/s" sit on their own line just under the model (or server) name, at a readable size, inside the pill's fixed height and never wider than the name.

## 1.11.9

- **Development: checks for updates every 10 seconds.** To be set back to once an hour when development is done.

## 1.11.8

- **Checks for updates by itself every 5 minutes** (was once an hour), so the update dot appears without opening any menu.

## 1.11.7

- **Activity text moved under the name, in tiny type.** "Reading 64%" / "31 t/s" no longer sit next to the model or server name, so they never widen a pill or the widget.

## 1.11.6

- **Revving is blue, ready is green.** While a model reads the prompt ("Reading 64%"), its text, sweep, progress line and the pill's glow are blue, not mint green. Green stays for ready / writing.

## 1.11.5

- **Memory gauge: no red.** The used / total figure is always the same colour as the MEMORY label, and the bar no longer gets a red pulsing outline when nearly full.
- **Every word inside the bar is black.**

## 1.11.4

- **Windows: "Close widget" no longer kills it when it follows Hermes.** It hides until Hermes next starts, then comes back by itself. (Before, it quit until the next login, so restarting Hermes didn't bring it back.)

## 1.11.3

- **Windows: the widget no longer vanishes silently.** An error while it runs is logged to `%LOCALAPPDATA%\HMMS\crash.log` and the widget keeps going; an error at startup is logged there too.

## 1.11.2

- Test: no glow around the model lights (Windows).

## 1.11.1

- **Words in the memory bar stay full size.** When a piece is too narrow the word is cut short ("CONTE…") instead of shrinking.
- **A model's pill never grows when it goes live.** The live name is bold; every pill now reserves the bold width, so the green one is exactly the size of the red ones.

## 1.11.0

- **One click updates the server too.** "Update available" now also shows when the helper on the model machine is older than GitHub, and clicking it updates the helper first (it fetches its own new files, checks them, swaps them in and restarts itself; the model server restarts only if its wrapper changed), then the widget. No more `install.sh --update` by hand. Helpers older than 1.11.0 need that one last time.
- **CONTEXT always shows inside the bar.** The word is never hidden or cut: in a narrow piece it shrinks to fit.

## 1.10.3

- **SYSTEM is written in dark grey** inside its grey piece of the memory bar.

## 1.10.2

- **Mac: System & apps no longer drops to 0 while a llama.cpp model sits idle.** Idle, macOS moves the model's mapped weights out of "Memory Used"; the helper now counts them back in. Helper only: `install.sh --update`.
- **The word inside the memory bar always shows.** On Windows it stayed hidden; now every piece shows its word (SYSTEM, MODEL, CONTEXT, ...), cut short with "…" when the piece is narrow.

## 1.10.1

- **Update the server without reinstalling.** One line replaces the helper (and the MLX wrapper) and restarts them, keeping every setting: `curl -fsSL https://raw.githubusercontent.com/mohanad-bahshwan/MSMS/main/server/install.sh | bash -s -- --update`. The MLX server only restarts if its wrapper changed.
- **Memory gauge: llama.cpp on a Mac shows its real size.** llama.cpp maps the .gguf file and pins it for the GPU; macOS leaves those pages out of a process's footprint, so a model holding ~11 GB showed as ~1.5 GB and the rest landed in "System & apps". The helper now counts the mapped model file as the model's weights.
- A llama-server started with `--alias <model id>` is named by that id on the gauge (not by its .gguf file name).
- Models the server lists that aren't in the Hugging Face cache (served through a router or proxy in front of mlx_lm.server) can be loaded from the pill.
- **Memory bar: one colour and one word per kind.** SYSTEM is grey, MODEL (weights) orange, CONTEXT (KV cache) blue, CACHE purple, ENGINE (the server process) teal, IMAGES (A1111) yellow, COMFYUI red, TAVERN (SillyTavern) green, and FREE is the empty part. The word sits inside its piece of the bar and shows only when it fits. The bar is a little taller (14 px) to hold it; the widget's height doesn't change.
- **Info text never resizes the widget.** Every note under the memory breakdown is one line: too long, it ends in "…" and the full text shows on hover (Windows) or is cut short (Linux). The helper's notes are also shorter.
- **Green light's glow no longer cut off.** The glow around each model's light now fits inside the pill's own frame (the same size for green and red), so the row's edge can't clip it; the "loaded" burst brightens instead of growing.
- Needs the new helper: run the `--update` line above on the model machine. The widget updates with the Update available button.

## 1.10.0

- **Never wider than the screen.** The pill knows the width of the screen it's on. Several servers: the servers sit in one row, and the one you click opens a drawer below with its models side by side, wrapping onto more rows as needed (up to 5, then "+N more" opens the full list). The drawer slides open, edged in the server's colour, with a notch pointing at it. One server with many models wraps the same way (up to 4 rows).
- If the pill grows past the screen's edge, it slides back inside.
- Several pills stacked: each one makes room for the real height of the ones above it (they could overlap once a pill grew taller).
- The full model list (from "+N more" or a server's menu) shows every model; on Windows it scrolls.

## 1.9.0

- **Memory gauge.** The pill shows the host's real memory and what's using it, in one bar: System & apps, each model's weights and its context (KV cache: chats, thinking, documents; striped, same colour as its model), the MLX cache, and A1111 / ComfyUI / SillyTavern. With an NVIDIA card there's a second bar for GPU memory. Hover a piece for its size and share, click the bar for the full breakdown; amber above 80%, red and pulsing above 90%. Toggle it in the power menu.
- The helper measures it: the host's used / total memory (counted like Activity Monitor / Task Manager), each AI process's memory (its real footprint on macOS, GPU memory per process on NVIDIA), and, for MLX, exact weights / context / cache from the MLX wrapper.
- Needs the new helper: re-run the Step 1 line on the model machine. The widget updates with the Update available button.

## 1.8.2

- **"Update available" shows up right away.** Opening the menu checks GitHub every time (unless it checked in the last 30 seconds) and the row changes from "Checking for updates…" to "Update available" while the menu is open. Before, the menu was drawn before the answer came back and only re-checked after 10 minutes, so it could keep saying "Up to date". The background check now runs hourly instead of every 6 hours.

## 1.8.1

- Windows: the green LED's glow no longer gets cut into a hard-edged frame. The glow is now drawn at full size on a layer that can't clip, and green glows at the same strength as red (it used to be nearly twice as strong). Same for the server lights in the segment view.

## 1.8.0

- **HMMS is now MSMS: Model Server Memory Status.** It long outgrew "Hermes MLX Model Status": it shows and controls MLX, llama.cpp, A1111 / Forge, ComfyUI and SillyTavern. New repo address: github.com/mohanad-bahshwan/MSMS (the old one redirects).
- Existing installs keep their folders and settings (`HMMS` / `.hmms` folder names stay, so nothing moves) and update through the **Update available** button as usual.

## 1.7.0

- **One segment per server.** With A1111 / ComfyUI / SillyTavern set up, the pill shows every server side by side, each with a status light (green: model in memory, blue: loading, amber: running with nothing loaded, red: offline), models in memory / installed (`1/4`, or "no models"), and a dot per model. A busy server shows `45%` / `31 t/s` even when folded.
- Click a server's name to slide its drawer open with its model chips (one open at a time, remembered); drag the name to move the pill.
- A1111 / Forge models are now chips of their own: click one to load or unload it. Long lists show the 5 most relevant plus "+N more".
- With only one server, the pill looks exactly as before.

## 1.6.1

- **Ports instead of long addresses.** The installers ask for just a port where they already know the computer:
  - Step 1: A1111 / ComfyUI / SillyTavern ("A1111 port [7860]") and, in watch-only mode, "llama-server port [8080]".
  - Step 2: "Enter a port or address manually" takes a bare port (e.g. `8091`) and uses the address Hermes already knows (its Tailscale address when there is one).
  A full address still works everywhere.

## 1.6.0

- **Stable Diffusion (A1111 / Forge), ComfyUI and SillyTavern on the pill.** The server installer now asks once whether you run any of them on that computer, then sets each up: its address (checked) and, for A1111 and ComfyUI, its models folder (found from the running app when it can). Each gets its own section on the pill:
  - **A1111 / Forge:** the checkpoint in memory; click it to load any model in the folder or unload. Shows "Generating 45%" while it works. Needs A1111 started with `--api` (the installer warns if it isn't).
  - **ComfyUI:** the last-used checkpoint and VRAM use; click it to free VRAM. (ComfyUI loads models only when a workflow runs.)
  - **SillyTavern:** running or not.
  Saved in `services.json` next to the helper.
- Installer fix: picking a wrong models folder no longer loops; Enter skips.

## 1.5.0

- **"Update available" button.** The widgets (Windows and Linux) check GitHub's `VERSION` file at start and every 6 hours (and when you open the power menu, if the last check is old). When a newer version exists, a green dot appears on the power button and the power menu shows **Update available (vX)**. Click it: the widget downloads the newest widget from GitHub, checks the file is complete and valid, swaps it in and restarts every pill. Settings and positions are kept. Nothing updates without the click; otherwise the menu shows a greyed **Up to date (vX)**.

## 1.4.3

- **Linux widget: drag to move works.** The pill asked the window manager to drag it, which many desktops refuse for dock-type windows, and the "stay centred" timer then pulled it back. The widget now moves its own window while you drag, and remembers where you drop it.

## 1.4.2

- **Windows widget: no more dark box behind a live LED.** The LED glow used a WPF DropShadowEffect, which on some graphics drivers left a hard-edged dark rectangle behind the green LED (worst after the lock-in flash). The glow is now a soft radial gradient behind the bulb: same look, no effect, no artifact.

## 1.4.1

- **Windows server installer, watch-only mode fixed.** When you answer **No** to "Let HMMS run llama-server?" (because you or your own scripts/agents start it), the installer no longer asks how llama-server should listen, its port or its options. It asks only where the HMMS helper should listen and finds where your llama-server already answers. The firewall opens only the helper port.
- **"Let HMMS run llama-server?" is asked on every run**, with your last answer as the default, so you can switch between HMMS-run and watch-only by running the installer again.

## 1.4.0

- **Several servers at once.** In the widget installers (Windows and Linux), type several numbers separated by commas, e.g. `1,3` or `1,2,3,4`. Each server gets its own pill, stacked under the first and labelled with its name (**llama.cpp · RTX**), with its own load/offload, power menu, position and hide arrow. Manual entry takes several comma-separated addresses too. Config: `"servers": [{"url": ..., "name": ...}]` (the old `"server"` key still works).
- Re-running the installer pre-selects every server you picked last time.

## 1.3.0

- **Pick from every server Hermes knows.** The widget installers (Windows and Linux) now read *all* model server addresses in Hermes's settings (main model, custom providers, fallback and auxiliary models, `.env` base URLs), name each one, check which already has the HMMS helper, and show them as numbered options with "Enter an address manually" last. Before, only the first address was suggested.
- **Numbered listen-address menu.** The server installers (Mac/Linux and Windows) list every address of the machine (Tailscale, LAN, all networks, this machine only) as numbered options, plus manual entry.

## 1.2.1

- **Wrong-computer guard.** Running the server installer on a computer with no model server (for example the Linux box that only runs Hermes) now says so, shows which line to run on which computer, and offers to install the widget instead.
- **Keeps your setup.** If llama-server is already running (or was installed before), the installers show its current setup (router folder or model file) and ask "Keep it that way?" instead of making you choose a mode again. The Mac/Linux installer now also finds a llama-server started by hand.

## 1.2.0
- **llama.cpp support.** The helper reads `llama-server` directly (`HMMS_BACKEND=llamacpp`). In router mode (`--models-dir`) every `.gguf` shows in the pill and can be loaded or offloaded, with several live at once. Single-model mode (`-m`) is also supported. Reading and writing come from `/slots`.
- **Windows server installer** (`server/install.ps1`) for llama.cpp. It can install llama.cpp and Python with winget, reuses a running `llama-server`'s settings, runs the server hidden and restarts it if it stops, starts at login and offers a Windows Firewall rule (LAN and Tailscale only).
- `server/install.sh` asks MLX or llama.cpp (or `--mlx` / `--llamacpp`), supports llama.cpp on macOS (including Intel) and Linux, and reuses its own earlier settings when run again.
- Helper: `HMMS_MANAGER=none` to only watch a server you run yourself. The supervisor stops the server when the helper stops, cleans up after a crash, backs off when the server keeps dying, and works on Windows. The helper waits for its address at boot.
- The widgets show the engine the server reports (MLX or llama.cpp) instead of always "MLX".

## 1.1.0
- The server part runs anywhere MLX runs: macOS on Apple Silicon (launch agents), Linux with NVIDIA/CUDA or CPU (systemd user services), and Linux without systemd, e.g. WSL or containers (the helper supervises MLX itself and starts at boot from crontab).
- Model-memory detection per machine (unified / GPU / RAM) through `mx.device_info()`, with an `HMMS_MEMORY_GB` override.
- The Linux server installer installs `mlx[cuda]` or `mlx[cpu]` as needed and takes over an existing systemd MLX service.
- Widgets and installers say "MLX machine" instead of "Mac".

## 1.0.1
- README: Quick start at the top with what you need and the one-line install for each system.
- Installers: the helper address prompt now shows the suggested address and asks "Use this address? (Y/n)", and only asks you to type one if you say no or none was found.

## 1.0.0
First public release.
- Mac server part: the MLX wrapper (load tracking and progress, a guard against models too big for the Mac, offload, reading % and tokens/s), the helper on :8090, and a one-line installer that takes over an existing MLX launch agent.
- Windows (WPF) and Linux (GTK/cairo) widgets: glass LEDs, blue rev-up and green lock-in, reading/writing indicator, click menus (Load / Offload / Hide), power menu, hide-to-the-right arrow tab, short model names with the full name on hover.
- Follows Hermes: the pill shows only while the Hermes CLI or app runs (the always-on gateway is optional).
- Interactive one-line installers that read the MLX address from Hermes's config.
