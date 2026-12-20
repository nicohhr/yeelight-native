# yeelight-cli

Native Swift stack for the **Yeelight Screen Light Bar Pro (`lamp15`)**: a zero-dependency LAN control library (`YeelightCore`), an agent-friendly CLI (`yeelight`), a Studio Glass macOS menu bar app (`YeelightBar`), and a ready-to-install AI agent skill.

## Architecture

- **`Sources/YeelightCore`**: Zero-dependency Swift library implementing Yeelight LAN SSDP auto-discovery (with unicast & subnet port-55443 fallback), cached device config (`~/.config/yeelight-cli/config.json`), persistent single-socket TCP JSON-RPC sessions with live `props` push notifications (`YeelightLiveClient`), rate-limit-safe slider coalescing (`PendingCommandQueue`), built-in mood presets, and dual-zone (`front` tunable white `2700–6500 K` + `back` RGB/HSV/2-sector segments) command builders.
- **`Sources/yeelight`**: Fast native CLI designed for both humans and AI agents (Claude, Antigravity, Codex, etc.) with `--json` output, flexible flag placement, declarative one-shot `set`, relative adjustments (`+15`, `-500`), built-in mood presets, `--dry-run`, and `schema`.
- **`Sources/YeelightBar`**: Native macOS 14+ Studio Glass menu bar agent app (`LSUIElement`, no Dock icon) featuring an interactive side-elevation light bar preview (click left/right zones to toggle rear ambient and front desk lights), dual-zone brightness/temperature/RGB controls, quick presets, live two-way sync with the physical wireless puck and CLI, automatic wake-from-sleep reconnection, and Launch at Login support.
- **`Resources/Info.plist`**: App bundle metadata for `YeelightBar.app` (`LSUIElement`, Local Network usage description, macOS 14.0+ minimum).
- **`skills/yeelight/SKILL.md`**: Ready-to-install agent skill teaching AI assistants how to inspect and drive the light bar cleanly via `yeelight --json`.

## Requirements

- macOS 14 (Sonoma) or newer
- Swift 6 toolchain (Xcode 16+ or Command Line Tools)
- Yeelight Screen Light Bar Pro (`lamp15`) on the same local Wi-Fi network with **LAN Control** enabled in the Yeelight app

## Build & Install

The `Makefile` provides targets for the CLI, macOS `.app` bundle, and agent skill:

```bash
# Build everything (debug / release) and run unit tests
make build
make release
make test

# Build & ad-hoc sign .build/YeelightBar.app
make app

# Install individually
make install-cli    # -> ~/.local/bin/yeelight (override with PREFIX=...)
make install-app    # -> /Applications/YeelightBar.app (override with APP_DIR=...)
make install-skill  # -> ~/.agents/skills/yeelight/SKILL.md (override with SKILL_DIR=...)

# Install CLI, YeelightBar.app, and the agent skill all at once
make install-all
```

Once installed, open `/Applications/YeelightBar.app` to launch the menu bar app (macOS will prompt once for Local Network access).

## Quick CLI Examples

```bash
# Discover & inspect
yeelight discover --json
yeelight status --json
yeelight schema

# Single-zone control
yeelight front on --brightness 80 --temp 4000 --json
yeelight back on --color "#bd93f9" --brightness 50 --json
yeelight back segments "#ff0000" "#0000ff" --brightness 60 --json

# One-shot multi-zone update & relative adjustments
yeelight set --front on --front-temp warm --front-brightness 55 --back on --back-color amber --back-brightness 40 --json
yeelight set --front-brightness +15 --front-temp -500 --json

# Built-in mood presets (focus, work, warm, relax, ambient, movie, night, off)
yeelight preset focus --json
yeelight preset off --json

# Preview wire JSON-RPC commands without sending
yeelight preset relax --dry-run --json
```
