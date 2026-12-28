<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/banner-light.png">
    <img alt="yeelight-native: CLI, macOS menu bar app, and agent skill for Yeelight Screen Light Bar Pro" src="assets/banner-dark.png" width="100%">
  </picture>
</p>

<p align="center">
  <a href="#install">Install</a> &nbsp;·&nbsp;
  <a href="#menu-bar-app">Menu Bar App</a> &nbsp;·&nbsp;
  <a href="#cli">CLI</a> &nbsp;·&nbsp;
  <a href="#agent-skill">Agent Skill</a> &nbsp;·&nbsp;
  <a href="#architecture">Architecture</a>
</p>

---

Local LAN control for the **Yeelight Screen Light Bar Pro (`lamp15`)**, written in Swift with zero external dependencies. Drives both independent lighting zones (front tunable-white desk light at `2700–6500 K` and rear RGB ambient backlight) over TCP JSON-RPC without cloud round trips.

| Component | Path | What it does |
| --- | --- | --- |
| **`yeelight`** | `Sources/yeelight` | Native CLI with `--json`, one-shot multi-zone `set`, relative edits, presets, `--dry-run`, and `schema` |
| **`YeelightNative.app`** | `Sources/YeelightNative` | macOS menu bar app (`LSUIElement`) with interactive elevation preview, dual-zone controls, and live two-way sync |
| **`YeelightCore`** | `Sources/YeelightCore` | Swift library for SSDP/port-55443 discovery, cached config, persistent `kqueue` TCP sessions, and command builders |
| **Agent Skill** | `skills/yeelight/SKILL.md` | Drop-in instructions teaching AI coding agents how to inspect and control the bar via `yeelight --json` |

## Menu Bar App

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/app-preview-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/app-preview-light.png">
    <img alt="Yeelight Native menu bar panel showing ambient-only mode and expanded dual-zone RGB color picker" src="assets/app-preview-dark.png" width="100%">
  </picture>
</p>

- **Interactive side-elevation preview**: click the rear wall or desk throw to toggle each zone directly.
- **Dual-zone controls**: front brightness, Kelvin slider with Warm / Neutral / Cool stops, rear brightness, and a collapsible 2D Hue × Saturation picker with swatches and hex input.
- **Two-way hardware sync**: stays in sync with the physical wireless puck and CLI changes over a single event-driven `kqueue` socket (`0%` idle CPU), with automatic reconnection after sleep.
- **Native macOS integration**: adapts to Light and Dark appearance, uses Liquid Glass on macOS 26+ (falling back to popover vibrancy on macOS 14–15), and supports Launch at Login.

## Requirements

- macOS 14 (Sonoma) or newer
- Swift 6 toolchain (Xcode 16+ or Xcode Command Line Tools)
- Yeelight Screen Light Bar Pro (`lamp15`) on the same local network with **LAN Control** enabled in the Yeelight app

## Install

```bash
git clone https://github.com/nicohhr/yeelight-native.git
cd yeelight-native

# Install CLI, menu bar app, and agent skill
make install-all
```

Or install only what you need:

```bash
make install-cli    # -> ~/.local/bin/yeelight (override with PREFIX=/usr/local)
make install-app    # -> /Applications/YeelightNative.app (override with APP_DIR=...)
make install-skill  # -> ~/.agents/skills/yeelight/SKILL.md (override with SKILL_DIR=...)
```

Make sure `~/.local/bin` is on your `PATH` (or pass `PREFIX=/usr/local` to `make install-cli`).
Open `/Applications/YeelightNative.app` to start the menu bar app. macOS will prompt once for Local Network access.

## CLI

The CLI discovers the light bar automatically on first run and caches it in `~/.config/yeelight-native/config.json` (or `$XDG_CONFIG_HOME/yeelight-native/config.json`). If its DHCP IP changes, it rediscovers automatically. You can also target an explicit address via `--ip <addr>` or `YEELIGHT_IP`.

```bash
# Discover and inspect
yeelight discover
yeelight status
yeelight status --json

# Control both zones in a single TCP session
yeelight set \
  --front on --front-brightness 80 --front-temp 4000 \
  --back on --back-color "#bd93f9" --back-brightness 45

# Relative adjustments
yeelight set --front-brightness +15 --front-temp -500

# Single-zone commands
yeelight front on --brightness 85 --temp neutral
yeelight front toggle
yeelight back on --color amber --brightness 50
yeelight back hsv 210 80 --brightness 50
yeelight back segments "#ff0000" "#0000ff" --brightness 60

# Presets and dry-run wire preview
yeelight preset focus
yeelight preset off
yeelight preset relax --dry-run --json
```

Global flags (`--json`, `--ip <addr>`, `--transition <ms|s>`, `--timeout <sec>`, `--dry-run`) are accepted anywhere in the command.

<details>
<summary>Built-in presets, named colors, and exit codes</summary>

**Presets** (`yeelight preset <name>`):

| Preset | Front (Desk) | Back (Ambient) |
| --- | --- | --- |
| `focus` | `85%`, `4500 K` | `35%`, `#65cfff` |
| `work` | `90%`, `4000 K` | Off |
| `warm` | `55%`, `2700 K` | `40%`, `#ffb86c` |
| `relax` | `25%`, `2700 K` | `45%`, `#bd93f9` |
| `ambient` | Off | `60%`, `#a2d399` |
| `movie` | Off | `20%`, `#ff6b8a` |
| `night` | `5%`, `2700 K` | Off |
| `off` | Off | Off |

**Temperature names**: `warm` (`2700 K`), `cozy` / `soft` (`3200 K`), `neutral` / `daylight` (`4000 K`), `crisp` / `bright` (`5000 K`), `cool` / `cold` (`6500 K`).

**Named backlight colors**: `red`, `coral`, `orange`, `amber`, `warm`, `yellow`, `green`, `mint`, `sage`, `teal`, `cyan`, `sky`, `blue`, `indigo`, `purple`, `lavender`, `pink`, `rose`, `magenta`, `white`, or any `#rrggbb` / `#rgb` hex code.

**Exit codes**: `0` ok · `1` network or device error · `2` invalid arguments · `3` device not found.

</details>

## Agent Skill

`skills/yeelight/SKILL.md` provides a concise reference for AI agents (Claude Code, OpenCode, Codex, etc.) using structured `--json` output, one-shot `set` calls, and `yeelight schema` for machine-readable capability discovery.

```bash
make install-skill
yeelight schema
```

## Architecture

```text
Sources/
  YeelightCore/    LAN SSDP + port-55443 discovery, TCP JSON-RPC client, kqueue live session, presets
  yeelight/        CLI argument parser, declarative command builder, JSON output envelopes
  YeelightNative/  Menu bar app, side-elevation Canvas renderer, sliders, 2D color field
Resources/         Info.plist and adaptive Light/Dark AppIcon.icon bundle
skills/yeelight/   Agent skill definition (SKILL.md)
Tests/             Unit tests and mock TCP/kqueue session tests (make test)
```

Run tests locally with `make test` (or `YEELIGHT_LIVE_TEST=1 make test` to also run the opt-in hardware push-sync test against a bar on your LAN).

## License

[MIT](LICENSE)

This is an unofficial project, not affiliated with or endorsed by Yeelight.
