---
name: yeelight
description: Control the user's Yeelight Screen Light Bar Pro (monitor desk light + rear RGB ambient backlight) via the local `yeelight` CLI. Use whenever the user asks to turn on/off, toggle, dim, brighten, warm up, cool down, change the color/mood/preset of, or inspect the status of their desk light, monitor light bar, or ambient backlight.
---

# Yeelight Light Bar Control

Use the local `yeelight` CLI to inspect and control the Yeelight Screen Light Bar Pro (`lamp15`) over LAN.

## Hardware Model (Two Independent Zones)

This monitor light bar has **two separate lights** (never confuse them):
- **`front`** (alias `desk`): Front-facing desk light. **Tunable white only** (`2700–6500 K`) + brightness (`1–100%`). Does **not** support RGB colors.
- **`back`** (aliases `ambient`, `rear`, `bg`): Rear wall-wash ambient light. Full **RGB hex / named color / HSV / 2-sector segments** + brightness (`1–100%`).

## Core Rules for Agents

1. **Always pass `--json`** so responses and errors are structured JSON (`{"ok": true, ...}` or `{"ok": false, "error": {"code": "...", "message": "..."}}`).
2. **Use `yeelight set` for multi-property changes.** Combining front and back changes in one `yeelight set ... --json` invocation reuses a single TCP connection, avoids Yeelight's ~60 commands/min rate limit, and returns the verified post-change state.
3. **Auto-discovery is automatic.** You do not need to pass `--ip` unless the user explicitly gives one. The CLI caches the discovered device in `~/.config/yeelight-native/config.json` and automatically rediscovers if the cached IP stops responding. If discovery fails (exit code `3`), run `yeelight discover --json` or ask the user to confirm Wi-Fi / LAN Control.
4. **Check state before relative or conditional edits** if unsure what is on: `yeelight status --json` returns `front.power`, `front.brightness`, `front.temperature`, `back.power`, `back.brightness`, and `back.color` (note: always read `front.power`, never `aggregate_power`, to know if the desk light is on).
5. **Never run `yeelight save`** unless the user explicitly asks to overwrite the light's hardware power-on defaults.
6. **Flags can go anywhere** before or after subcommands (`--json`, `--transition <ms>`, `--ip <addr>`, `--dry-run`).

## Quick Command Reference

### Inspect & Discover
```bash
yeelight status --json
yeelight discover --json
yeelight schema
yeelight preset list --json
```

### One-Shot Multi-Zone Control (Preferred)
```bash
# Set both front and back in one call
yeelight set \
  --front on --front-brightness 80 --front-temp 4000 \
  --back on --back-color "#bd93f9" --back-brightness 45 \
  --json

# Relative adjustments
yeelight set --front-brightness +15 --front-temp -500 --json
```

### Single-Zone Commands
```bash
# Front desk light (white only: 2700–6500 K or warm|cozy|neutral|crisp|cool)
yeelight front on --brightness 85 --temp neutral --json
yeelight front off --json
yeelight front toggle --json
yeelight front brightness 60 --json
yeelight front brightness -15 --json
yeelight front temp 3200 --json
yeelight front temp warm --json

# Rear RGB ambient backlight
yeelight back on --color purple --brightness 50 --json
yeelight back off --json
yeelight back toggle --json
yeelight back brightness 70 --json
yeelight back color "#a2d399" --json
yeelight back hsv 210 80 --brightness 50 --json
yeelight back segments "#ff0000" "#0000ff" --brightness 60 --json

# Both zones together
yeelight on --json
yeelight off --json
yeelight toggle --json
```

### Mood Presets
Built-in presets: `focus`, `work`, `warm`, `relax`, `ambient`, `movie`, `night`, `off`.
```bash
yeelight preset focus --json
yeelight preset relax --json
yeelight preset off --json
```

### Named Colors for Backlight
`red`, `coral`, `orange`, `amber`, `warm`, `yellow`, `green`, `mint`, `sage`, `teal`, `cyan`, `sky`, `blue`, `indigo`, `purple`, `lavender`, `pink`, `rose`, `magenta`, `white` (or any `#rrggbb` / `#rgb` hex value).

## Exit Codes
- `0`: Success
- `1`: Network, timeout, or device protocol error
- `2`: Invalid CLI arguments or out-of-range values
- `3`: No Yeelight light bar found on the local network

## Verification & Dry Run
Use `--dry-run --json` to preview the exact Yeelight JSON-RPC wire commands without touching the physical light.
