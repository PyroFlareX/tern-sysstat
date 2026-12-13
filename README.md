# tern-sysstat

A compact system panel for Tern, written as a Tern plugin in Luau: CPU, RAM, disk, battery, GPU, VRAM and network rings, a swap bar, an optional LLM-quota card, and a calendar. It floats over your terminal on a palette command, or docks beside a pane.

It is a port of an [Eww](https://github.com/elkowar/eww) popup. The layout and settings carry over; the Eww config, Python poll scripts and `.env` loader are replaced by one plugin that samples `/proc` and sysfs itself.

![the panel](docs/images/panel.png)

Endpoints, tokens and host names are kept out of the plugin. Everything machine-specific comes from an env file that is parsed and never executed. Leave a setting unset and its card hides or falls back to an auto-detected value.

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Install](#install)
- [Using the panel](#using-the-panel)
- [Configuration](#configuration)
- [LLM quota endpoint](#llm-quota-endpoint)
- [Theming](#theming)
- [Layout](#layout)
- [Development](#development)
- [Differences from the Eww version](#differences-from-the-eww-version)
- [Troubleshooting](#troubleshooting)

## Features

- **Ring gauges** for CPU (with temperature), RAM, root disk and battery, plus GPU, VRAM and network when present. Rings turn amber at 70% and red at 90%. The battery ring warns only while discharging, at 30% and 15%.
- **Btrfs-correct disk usage** through `stat -f` (statvfs), not df-style accounting.
- **Battery from sysfs.** With no battery present the ring is hidden.
- **GPU** from amdgpu sysfs, falling back to `nvidia-smi`. The ring pair is hidden with no GPU.
- **Network ring** on the default-route interface: the busier direction as a share of the link speed (ethernet speed, Wi-Fi bitrate, or `SYSSTAT_NET_MAX_MBPS`).
- **Swap bar**, hidden when there is no swap.
- **LLM quota card** with 5-hour and 7-day windows, coloured bars, time to the next reset, a per-row tooltip and a refresh button. Hidden unless `LLM_USAGE_URL` (or a fixture) is set.
- **Calendar** with month navigation (‹ ›), a click on the month name to jump back to today, and Sunday or Monday week start.
- **Task Manager** button that opens Tern's own Processes block, or any command you set.
- **One sampler for all panels.** Every open panel shares one timer loop; with none open nothing runs.
- **Theme aware.** Surfaces and text use Tern's theme tokens, so light and dark themes both work.

## Requirements

| Need | Notes |
|---|---|
| Tern with plugin support | Developed against Tern 0.9.14 on Linux. |
| Linux | Sampling reads `/proc` and `/sys`; `stat`, `ip`, `nmcli` and `iw` are optional extras. |
| `stat` (coreutils) | Disk ring. |

No fonts, no Python, no build step.

## Install

```sh
git clone https://github.com/PyroFlareX/tern-sysstat.git ~/src/tern-sysstat
cd ~/src/tern-sysstat
cp .env.example .env      # edit as needed; .env is git-ignored
tern plugin link .        # use the plugin where it is; edits apply on `tern plugin reload sysstat`
```

`tern plugin install .` copies the plugin into Tern's plugins folder instead, so keep settings in the data-dir location below rather than a `.env` in the checkout.

Remove it with `tern plugin unlink sysstat` (linked) or `tern plugin remove sysstat` (installed).

Installing a plugin means trusting it: Tern plugins can read files, run programs and make network requests. This one reads `/proc`, `/sys` and your env file, runs `stat -f`, `nvidia-smi`, `ip`, `nmcli` and `iw`, and makes HTTP requests only to the URLs you configure (plus `SYSSTAT_PUBLIC_IP_URL` if you turn on `SYSSTAT_NET_INFO`).

## Using the panel

Open the command palette (Ctrl/Cmd+Shift+P) and run:

| Command | What it does |
|---|---|
| **Sysstat: toggle panel** | Floats the panel over the focused pane in a corner (`SYSSTAT_CORNER`), or closes it if it is already open. |
| **Sysstat: open beside** | Docks the panel beside the focused pane. |
| **New Sysstat block** | Opens a panel the way any block opens. |

The floating panel is a glance card: click it to focus it and it grows to its full size. In the small glance state the footer can be below the fold; scroll the card or focus it.

No key chord is bound by default, because every one I tried collides with a preset. Bind your own in `settings.json`:

```json
{ "keybinds": { "ctrl+alt+shift+y": "plugin.sysstat.toggle" } }
```

A plugin cannot claim a chord a preset already owns (Tern logs `plugin bind left out`), but your own `keybinds` entry is the user layer and overrides presets, so any chord you choose here applies.

## Configuration

Settings are read from, in order of precedence:

1. the environment of the Tern daemon, so `SYSSTAT_INTERVAL=1000 tern daemon` works for one-offs;
2. the file named by `$SYSSTAT_ENV`, if set;
3. `<plugin data dir>/env`, which survives reinstalling the plugin. That directory is `tern/plugin-data/sysstat/` under Tern's state directory, e.g. `~/.local/state/tern/plugin-data/sysstat/env` (Tern 0.9.14); it is the directory `tern.plugin.data` reports to a plugin;
4. `.env` next to `plugin.toml`.

The file is parsed line by line (`KEY=value`, optional `export`, optional quotes, `#` comments), never executed. A blank value counts as unset. See [`.env.example`](.env.example) for the full annotated list. After editing, run `tern plugin reload sysstat` and reopen the panel.

| Variable | Default | Purpose |
|---|---|---|
| `LLM_USAGE_URL` | *(empty, card hidden)* | Usage endpoint, e.g. `https://gateway.example.com/v1/usage` |
| `LLM_USAGE_TOKEN` | none | Bearer token |
| `LLM_USAGE_TOKEN_FILE` | none | Read the token from the first line of this file instead (`~/` expands) |
| `LLM_USAGE_TIMEOUT` | `5` | HTTP timeout, seconds |
| `LLM_USAGE_INTERVAL` | `120` | Refresh period in seconds (5 to 86400) |
| `LLM_USAGE_PROVIDERS` | none | Display renames: `anthropic=Claude,openai-codex=Codex` |
| `LLM_USAGE_FIXTURE` | none | Render a saved JSON payload instead of calling HTTP |
| `SYSSTAT_HOSTNAME` | machine hostname | Header label |
| `SYSSTAT_DISK_PATH` | `/` | Filesystem for the disk ring |
| `SYSSTAT_CPU_SENSOR` | first of `k10temp`, `coretemp`, `zenpower`, `cpu_thermal` | hwmon driver for CPU temperature |
| `SYSSTAT_BATTERY` | first `BAT*` | `power_supply` name; a non-existent name hides the ring |
| `SYSSTAT_GPU` | largest AMD card, or nvidia-smi index `0` | DRM card name (`card1`) or nvidia-smi index |
| `SYSSTAT_NET_IFACE` | default-route interface | Interface for the network ring |
| `SYSSTAT_NET_MAX_MBPS` | detected, else 1000 | Link speed when the kernel can't report it |
| `SYSSTAT_NET_INFO` | `false` | Show network name, local IP and public IP under the rings |
| `SYSSTAT_PUBLIC_IP_URL` | `https://api.ipify.org` | Service for the public IP, queried at most every 10 minutes, only with `SYSSTAT_NET_INFO` |
| `SYSSTAT_TASK_MANAGER` | Tern's Processes block | Command line for the Task Manager button: split on whitespace into argv, no shell and no quoting, so put arguments that need spaces in a script |
| `SYSSTAT_INTERVAL` | `2000` | Sampling period in ms (500 to 60000) |
| `SYSSTAT_WEEK_START` | `0` | `0` Sunday, `1` Monday |
| `SYSSTAT_CORNER` | `br` | Corner for the floating panel: `tl`, `tr`, `bl`, `br` |
| `SYSSTAT_DEMO` | none | Render a fixed JSON snapshot instead of sampling this machine (preview, screenshots) |
| `SYSSTAT_COLOR_OK` / `_WARN` / `_CRIT` | `#6cb6ff` / `#f0c674` / `#f28b82` | Ring colours (any CSS colour) |

Keep secrets out of the env file if you share it: put the token in a `chmod 600` file and set `LLM_USAGE_TOKEN_FILE`.

## LLM quota endpoint

The card expects `GET $LLM_USAGE_URL` to return JSON shaped like this (extra fields are ignored):

```json
{
  "reports": [
    {
      "provider": "anthropic",
      "limits": [
        {
          "label": "5 hours",
          "status": "ok",
          "window": { "id": "5h", "resetsAt": 1791848241000 },
          "amount": { "usedFraction": 0.18 }
        }
      ]
    }
  ]
}
```

- `window.id` must be `5h` or `7d`; other windows are ignored.
- `resetsAt` is epoch milliseconds.
- Usage is read from the first of `amount.remainingFraction`, `amount.usedFraction`, or `amount.used` / `amount.limit`.
- Reports that share a provider, window **and** label (several accounts of one limit) collapse to the tightest one. Different labels stay separate rows, and when a provider then has several rows the label is appended (`Claude · 7 Day (Fable)`).
- Errors show inline as `Quota unavailable: token rejected` (HTTP 401/403), `Quota unavailable: endpoint` (anything else, or no response), `Quota unavailable: fixture` (unreadable fixture), and `No limits` when a valid response has no `5h`/`7d` limits.

[`docs/fixtures/usage.json`](docs/fixtures/usage.json) is a working example. Set `LLM_USAGE_FIXTURE` to it to style the card offline.

## Theming

[`style.css`](style.css) uses only Tern's theme tokens (`--l1`..`--l3` surfaces, `--t1`..`--t4` ink, `--accent`, `--warn`, `--bad`), so it follows the active theme. Ring colours are drawn into the SVG and come from `SYSSTAT_COLOR_*`.

Constraints of Tern's plugin view worth knowing before you restyle:

- Plugin view nodes take no arbitrary inline `style` attribute, so bar widths are `w0` to `w100` classes that `window.luau` generates with `tern.css`.
- CSS `conic-gradient` rings and inline `<svg>` element nodes do not render. The rings are SVG documents handed to an `image` node as blobs (`lib/ring.luau`), cached per percent and colour.
- A region's root node is never drawn, so the panel wraps its `.sysstat` element in a `col`.
- Icon names such as `chevron-left` are not guaranteed to exist; the month arrows are plain text.

Edit the CSS and run `tern plugin reload sysstat` to apply it.

## Layout

```
plugin.toml        manifest: one block, host and window halves, styles
host.luau          the `panel` block: view and events
window.luau        palette commands, Task Manager link route, bar-width CSS
style.css          styles
lib/
  util.luau        formatting and thresholds (pure)
  config.luau      env-file parser and layered loader
  sample.luau      /proc, sysfs and command-output parsers (pure)
  sampler.luau     the shared timer loop and state
  quota.luau       quota JSON to card rows (pure)
  calendar.luau    month grid arithmetic (pure)
  ring.luau        SVG ring generator (pure)
tests/             pytest suite for the pure modules
tools/screenshot   regenerates docs/images on a private Tern
docs/fixtures/     demo quota payload and demo system snapshot
docs/images/       README screenshot
.env.example       every setting, documented
```

## Development

The pure modules in `lib/` use plain Lua (no Luau-only syntax) so they test under a stock Lua VM through [lupa](https://pypi.org/project/lupa/), which currently bundles Lua 5.5:

```sh
python3 -m venv .venv && .venv/bin/pip install lupa pytest
.venv/bin/pytest tests
```

For type checking, `tern plugin types DIR` writes `DIR/tern.d.luau` for luau-lsp.

`tools/screenshot` renders the README image with a real Tern window on a private Xvfb display, a private config directory and a private session daemon, so your running Tern and its sessions are untouched. It renders `docs/fixtures/demo.json` through `SYSSTAT_DEMO`, so the image contains no values from the machine that produced it, and it ignores any real env file. It needs `Xvfb`, `tern`, `python3` and ImageMagick's `convert`:

```sh
tools/screenshot            # writes docs/images/panel.png
```

## Differences from the Eww version

| Eww | Tern |
|---|---|
| Popup window anchored to the screen | A pane inside Tern, floating or docked |
| Python poll scripts per widget | One Luau sampler for all panels |
| `circular-progress` widget | SVG rings as blobs |
| Nerd Font icons | Short text labels (CPU, RAM, SSD, ...) so no font is required |
| `sysstat-toggle` script, systemd unit | Palette commands; Tern keeps the plugin loaded |
| Hotkey via the window manager | Bind in Tern's `keybinds` |
| `EWW_SYSSTAT_ENV` | `SYSSTAT_ENV` |

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| "Sampling…" forever | The sampler never ticked. Run `tern plugin list`; the plugin should be `ready`. |
| No quota card | `LLM_USAGE_URL` is empty; that is expected. |
| "token rejected" | The endpoint returned 401/403; check `LLM_USAGE_TOKEN(_FILE)`. |
| Disk ring shows "Disk n/a" | `stat -f` failed for `SYSSTAT_DISK_PATH`. |
| No GPU rings | No amdgpu sysfs card and no working `nvidia-smi`. |
| Network ring pegged at 100% on Wi-Fi | Set `SYSSTAT_NET_MAX_MBPS` to your link speed. |
| Settings edits ignored | Run `tern plugin reload sysstat`, then reopen the panel; the sampler loads settings when the first panel opens. |
| Footer buttons off-screen | The floating glance card is short: focus it, or scroll it. |

## License

MIT, see [LICENSE](LICENSE).
