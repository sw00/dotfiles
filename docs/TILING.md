# Tiling Window Managers — AeroSpace, Komorebi & greenTile

Keybinding parity and layout policy. Reference material — load when modifying WM config.

## Workspace scheme

10 workspaces per monitor (not 7). Matches the number row on a full keyboard and gives each monitor a contiguous block (1-5 → primary, 6-10 → secondary) for muscle memory across dual-monitor setups.

## Keybinding parity

AeroSpace (macOS) and whkdrc (Komorebi, Windows) share the same key grammar.

| Action | AeroSpace | whkdrc (Komorebi) |
|---|---|---|
| Focus | `alt-h/j/k/l` | `alt+h/j/k/l` |
| Move window | `alt-shift-h/j/k/l` | `alt+shift+h/j/k/l` |
| Workspace | `alt-1...0` | `alt+1...0` (0 → workspace 9) |
| Move to workspace | `alt-shift-1...0` | `alt+shift+1...0` |
| Resize ±50 | `alt-minus/equal` | `alt+-/= ` |
| Resize ±200 | `alt-shift-minus/equal` | `alt+shift+-/=` |
| Close window | `alt-q` | `alt+q` |
| Toggle float | `alt-f` | `alt+f` |
| Cycle layout | `alt-x` | `alt+x` |
| Back-and-forth | `alt-tab` | `alt+tab` |
| Focus monitor | `alt-ctrl-h/l` | `alt+ctrl+h/l` (h=prev, l=next) |
| Move to monitor | `alt-shift-ctrl-h/l` | `alt+shift+ctrl+h/l` (h=0, l=1) |

**Known asymmetry:** Komorebi lacks directional monitor navigation (only cycle-monitor next/prev), so `alt+ctrl+h`=previous, `alt+ctrl+l`=next (not true left/right). `alt+ctrl+j/k` were removed — they silently duplicated h/l on a horizontal setup.

**alt-m differs:** AeroSpace = native macOS fullscreen (window leaves tiling); Komorebi = toggle-monocle (maximised within tiling).

## Layout policy

All workspaces start as **BSP** (binary space partition). Custom per-workspace layouts were removed for consistency — use `alt-x` (cycle-layout) as the escape hatch for temporary changes. Float rules are kept minimal: system dialogs, Bitwarden, Mullvad VPN, Windows Terminal, Flameshot, and (on Windows only) Brave + Obsidian.

## Cinnamon (x13yg2) — greenTile

Linux Mint runs a stock Cinnamon session with the greenTile extension (upstream carsteneu/greenTile v2.4.2, vendored — check.sh pins the version). The session stays stock Cinnamon; nothing replaces the DE.

| Action | Mechanism |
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

**Known asymmetries:** greenTile layouts are column presets, not BSP; workspaces span monitors; there is no workspace back-and-forth; `alt-x` opens a panel rather than cycling; monitor focus cycles forward only; resizing is per-axis continuous rather than the ±50/±200 steps on macOS/Windows.

Hotkeys for columns, auto on/off and vertical resize keep greenTile's upstream defaults. GUI-only settings (gaps, exclusions, panel theme) stay host-local in `~/.config/cinnamon/spices/greenTile@carsteneu/greenTile@carsteneu.json`, which Cinnamon rewrites atomically and must never be stowed. The extension is enabled and the gsettings applied by `apply_greentile_bindings()` on every bootstrap; the first enable needs a Cinnamon restart (`Ctrl+Alt+Esc`) to load it. On a host that already ran a GUI-installed greenTile, bootstrap moves that extension dir and its settings JSON aside to `*.pre-dotfiles-<stamp>` — Cinnamon keeps stored values across a schema upgrade, so the old JSON would otherwise shadow the override defaults.

## Config paths

- macOS: `hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml`
- Windows: `os/wsl/windows/komorebi/` (not stowed; deployed by `os/wsl/up.sh` to `%USERPROFILE%\.config\`)
- Linux (x13yg2): `hosts/x13yg2/greentile/.local/share/cinnamon/extensions/greenTile@carsteneu/` — vendored extension plus `settings-override.json` (greenTile's own hotkey defaults, Cinnamon sibling-key shape: `{"key": {"default": ..., "override-props": true}}`); gsettings live in dconf and are owned by `apply_greentile_bindings()` in `bootstrap.sh`
