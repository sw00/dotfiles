# Tiling Window Managers — AeroSpace, greenTile & COSMIC

Keybinding parity and layout policy. Reference material — load when modifying a WM config.

## Workspace scheme

10 workspaces per monitor (not 7). Matches the number row on a full keyboard and
gives each monitor a contiguous block (1-5 → primary, 6-10 → secondary) for
muscle memory across multi-monitor setups.

## AeroSpace (macOS)

AeroSpace (mbpm3) uses the traditional `alt`-centered grammar:

| Action | AeroSpace |
|---|---|
| Focus | `alt-h/j/k/l` |
| Move window | `alt-shift-h/j/k/l` |
| Workspace | `alt-1...0` |
| Move to workspace | `alt-shift-1...0` |
| Resize ±50 | `alt-minus/equal` |
| Resize ±200 | `alt-shift-minus/equal` |
| Close window | `alt-q` |
| Toggle float | `alt-f` |
| Cycle layout | `alt-x` |
| Back-and-forth | `alt-tab` |
| Focus monitor | `alt-ctrl-h/l` |
| Move to monitor | `alt-shift-ctrl-h/l` |

All workspaces start as **BSP** (binary space partition). Custom per-workspace
layouts were removed for consistency — use `alt-x` (cycle-layout) as the escape
hatch. Float rules are kept minimal: system dialogs, Bitwarden, Mullvad VPN,
Flameshot, and (on macOS) Brave + Obsidian.

## Cinnamon (x13yg2) — greenTile

Linux Mint runs a stock Cinnamon session with the greenTile extension (upstream
carsteneu/greenTile v2.4.2, vendored — check.sh pins the version). The session
stays stock Cinnamon; nothing replaces the DE.

| Action | Mechanism |
|---|---|
| Focus | gsettings `push-tile-left/down/up/right` = `alt-h/j/k/l`; greenTile handles them only on a monitor+workspace where auto mode is on, otherwise they fall through to stock half-tiling |
| Move window | greenTile swap hotkeys (`settings-override.json`): `alt-shift-h/j/k/l` |
| Workspace / move to workspace | gsettings `switch-to-workspace-1..10` = `alt-1..0`, `move-to-workspace-1..10` = `alt-shift-1..0`; `num-workspaces` 10, global across monitors |
| Resize | greenTile narrower/wider = `alt-minus/equal`; per-axis continuous, tap = 1 px, no ±200 step |
| Close | gsettings `close` = `alt-q` (stock `alt-F4` kept) |
| Toggle float | greenTile `excludeHotkey` = `alt-f` (toggles the never-tile list) |
| Cycle layout | greenTile `presetHotkey` = `alt-x` opens the preset panel rather than cycling blind |
| Back-and-forth | no Cinnamon binding; `alt-tab` stays stock `switch-windows` |
| Focus monitor | gsettings `switch-monitor` cycles forward only; `alt-ctrl-h` and `alt-ctrl-l` both trigger it |
| Move to monitor | gsettings `move-to-monitor-left/right` = `alt-shift-ctrl-h/l` |

**Known asymmetries:** greenTile layouts are column presets, not BSP; workspaces
span monitors; there is no workspace back-and-forth; `alt-x` opens a panel
rather than cycling; monitor focus cycles forward only; resizing is per-axis
continuous rather than the ±50/±200 steps on macOS.

Hotkeys for columns, auto on/off and vertical resize keep greenTile's upstream
defaults. GUI-only settings (gaps, exclusions, panel theme) stay host-local in
`~/.config/cinnamon/spices/greenTile@carsteneu/greenTile@carsteneu.json`, which
Cinnamon rewrites atomically and must never be stowed. The extension is enabled
and the gsettings applied by `apply_greentile_bindings()` on every bootstrap;
the first enable needs a Cinnamon restart (`Ctrl+Alt+Esc`) to load it. On a host
that already ran a GUI-installed greenTile, bootstrap moves that extension dir
and its settings JSON aside to `*.pre-dotfiles-<stamp>` — Cinnamon keeps stored
values across a schema upgrade, so the old JSON would otherwise shadow the
override defaults.

## COSMIC (x1eg2) — stock DE

Pop!_OS 26.04 runs the stock COSMIC session; no extension or WM replacement is
installed. COSMIC's built-in tiling defaults are `Super`-centered and
`autotile_behavior = PerWorkspace`:

| Action | COSMIC default |
|---|---|
| Focus | `Super-h/j/k/l` (also arrow keys) |
| Move window | `Super-Shift-h/j/k/l` |
| Workspace | `Super-1..9`, `Super-0` last workspace |
| Move to workspace | `Super-Shift-1..0` |
| Toggle tiling | `Super-y` |
| Toggle orientation | `Super-o` |
| Toggle stacking | `Super-s` |
| Toggle float | `Super-g` |
| Swap window | `Super-x` |
| Maximize / fullscreen | `Super-m` / `F11` |
| Close | `Super-q` / `Alt-F4` |

Configs live under `~/.config/cosmic/`: shortcuts default to
`/usr/share/cosmic/com.system76.CosmicSettings.Shortcuts/v1/defaults` (user
overrides go in the same path under `~/.config`), and keymap options in
`com.system76.CosmicComp/v1/xkb_config` (x1eg2 adds `ctrl:nocaps` there).

## Config paths

- macOS: `hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml`
- Linux (x13yg2): `hosts/x13yg2/greentile/.local/share/cinnamon/extensions/greenTile@carsteneu/` — vendored extension plus `settings-override.json` (greenTile's own hotkey defaults, Cinnamon sibling-key shape: `{"key": {"default": ..., "override-props": true}}`); gsettings live in dconf and are owned by `apply_greentile_bindings()` in `bootstrap.sh`
- Linux (x1eg2): stock COSMIC, host-local `~/.config/cosmic/` (not stowed)
