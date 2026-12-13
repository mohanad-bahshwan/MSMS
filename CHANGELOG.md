# Changelog

## 1.0.1
- README: Quick start at the top with what you need and the one-line install for each system.
- Installers: the helper address prompt now shows the suggested address and asks "Use this address? (Y/n)", and only asks you to type one if you say no or none was found.

## 1.0.0
First public release.
- Mac server part: the MLX wrapper (load tracking and progress, a guard against models too big for the Mac, offload, reading % and tokens/s), the helper on :8090, and a one-line installer that takes over an existing MLX launch agent.
- Windows (WPF) and Linux (GTK/cairo) widgets: glass LEDs, blue rev-up and green lock-in, reading/writing indicator, click menus (Load / Offload / Hide), power menu, hide-to-the-right arrow tab, short model names with the full name on hover.
- Follows Hermes: the pill shows only while the Hermes CLI or app runs (the always-on gateway is optional).
- Interactive one-line installers that read the MLX address from Hermes's config.
