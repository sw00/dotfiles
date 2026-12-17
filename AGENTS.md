# AGENTS.md — working notes for AI coding agents

## What this is

Personal dotfiles for macOS, WSL2, and native Linux. GNU stow symlinks
packages into `$HOME`; git-crypt encrypts `secrets/`; mise manages CLI tools
and runtimes. `bootstrap.sh` provisions a machine end-to-end; `check.sh` is
the regression suite (CI runs it on every push).

## Design principles (owner's — apply in this order)

1. One canonical config per application. Terminal experience (fish → tmux →
   alacritty) must be identical everywhere; design inside-out from the shell.
2. Platform-forced differences use the app's own override mechanism
   (alacritty `import`, tmux `if-shell`, fish `conf.d` guards).
3. Platform differences land in `os/<platform>/` first.
4. Host differences (`hosts/<hostname>/`) are the last resort: only genuine
   per-machine facts (hardware tuning, display DPI).

## Layout invariants (check.sh enforces these — keep them true)

- WSL host dirs contain bare files only (`.wslconfig`); never stow packages.
  WSL platform stow packages live in `os/wsl/`; Windows-side app config is
  pushed by `os/wsl/up.sh` (komorebi, VSCodium, winget list, fonts).
- Alacritty chain: `base/alacritty/base.toml` → platform config (shell, hint
  opener) → host config (font size, per-machine keys; macOS has no platform
  layer, so `hosts/mbpm3` carries the shell). `up.sh` copies
  host-else-platform-else-base to `%APPDATA%\Alacritty\`.
- gnupg is stowed per-OS, never from `base/` (pinentry differs per platform);
  `gpg-agent.conf` is written by bootstrap/up.sh with `$HOME` expanded.
- Dual-boot hosts keep one hostname on both OSes; safe because the `os/`
  layers own every platform-specific stow package.
- Hostname scheme: `<model><variant><generation>` (x13yg2, x1eg2, mbpm3).
  WSL hostname follows the Windows machine name; renaming = Rename-Computer
  on Windows + reboot, then rename the matching `hosts/` dir.
- Package placement is mise-first: `mise registry <tool>`, else `github:org/repo`
  for GitHub-release binaries. brew/apt/winget keep only bootstrap prereqs
  (stow, git-crypt, fish, mise itself), tools with no prebuilt binaries
  (tig, graphviz, mosh), platform integrations (pinentry, wslu, wireguard), and
  native libs (libpq, ffmpeg).
- Exception: self-updating apps with their own managed install own themselves.
  Neither pi nor claude is mise-managed — mise only moves them on
  `mise upgrade`, its PATH entries shadow their self-updating entrypoints
  (`~/.local/bin`), and neither updater touches a mise copy (pi refuses installs
  it cannot classify by path; Claude Code only updates `~/.local/share/claude`).
  `ensure_pi()` / `ensure_claude()` in bootstrap.sh run the upstream installers
  through `_ensure_self_managed` and skip an already-self-managed host; check.sh
  fails if either entry reappears in the mise config.
- Upgrading those two is deliberate, never a bootstrap step. An upgrade swaps the
  harness under the prompts this repo ships, so it has to be paired with the
  pi-smoke / PROMPT-EVAL pass, and `agents-update` (base/fish) is that pairing:
  it updates both, reports whether pi's version moved, and names the eval to
  re-run. The subagent extension needs no re-vendor — it loads pi's own example
  from the active release at load time (`base/pi/.pi/agent/extensions/subagent/`).
  check.sh tombstones any forced `pi update` / `claude update` reappearing in
  bootstrap.sh.
- Adding a system-package-only tool (not in mise/aqua/github) requires exactly
  three touch points: (1) `Brewfile-base` for macOS brew, (2) `ensure_system_tools()`
  `wanted` array in `bootstrap.sh` for Linux/WSL apt/dnf/pacman, (3) the parity
  loop in `check.sh` that asserts Brewfile-base ↔ ensure_system_tools consistency.
  Tools that don't run on Windows (mosh, native Linux/macOS-only tools) go to
  those two places only — no winget.txt entry.
- Cross-platform desktop apps are paired entries in `Brewfile-base` ↔
  `winget.txt`; check.sh's parity table enforces the mapping. Role-analogous
  platform apps (aerospace ↔ komorebi/whkd) are NOT parity pairs. An app with no
  winget manifest (ZapFast) is a `winget.txt` comment plus a pinned,
  sha256-verified MSI block in `os/wsl/up.sh`; check.sh guards it.

## Tiling window managers

AeroSpace (macOS) + Komorebi (Windows): 10 workspaces per monitor, 1-5 primary /
6-10 secondary. Keybindings, layout policy, the known asymmetries and both config
paths live in `docs/TILING.md` — read it before changing either config.

## Workflows

- Before committing: `bash check.sh` — commit only when green, and check the
  pass count too; it is the fast tier, `CHECK_FULL=1` the full one. Commits are
  GPG-signed; the signing subkey must be imported. For a
  session that will end in commit+push, inventory the interactive prerequisites
  up front instead of meeting them mid-run: `sudo -n true` (Linux/WSL), the repo
  unlocked (`git-crypt status`), the GPG signing cache, `ssh-add -l`.
- Parallel agent workstreams: `wt switch --create <branch>`, then `creds pi -c` in
  that shell; `wt list` for state, `wt remove` to finish. Read `docs/WT.md`
  before changing wt's config or `~/bin/wt-exclude`.
- Waiting on a status change or long-running process: the always-on rule in
  `base/pi/.pi/agent/AGENTS.md` applies (one blocking call, no `sleep` loop, not on
  an expensive model); measured costs and watcher recipes are in `docs/POLLING.md`.
- Multi-file behaviour changes: `reviewer` on the diff before committing; prove each
  new test fails on the unfixed code; re-read any contract doc against the final diff,
  last. Fixture commits pass `git -c commit.gpgsign=false` — a locked signing agent
  hangs the suite instead of failing.
- Adding a file to a stowed package is not live until
  `stow --restow --no-folding -d base -t ~ <pkg>` (`GOTCHAS`).
- Upgrading the agent harnesses: `agents-update` (see the invariant above).
- pi settings: the repo tracks INTENT only, in the stowed template
  `base/pi/.pi/agent/settings.desired.json` (pi never writes it); the live
  `~/.pi/agent/settings.json` is host-local and untracked. Promote by editing the
  template and committing, then `pi-settings-apply`. Races and merge rules:
  `GOTCHAS`.
- Adding a WSL host: `hosts/<hostname>/.wslconfig` is usually all you need;
  bootstrap discovers it by live hostname. Don't add stow packages there.
- Windows-side changes from WSL: write a `.ps1` to a Windows path, run
  elevated via `powershell.exe Start-Process -Verb RunAs -Wait` (one UAC
  prompt), log to a file, read results back via `/mnt/c`.
- Firmware/boot work: audit first (`bcdedit /enum firmware` + ESP listing +
  BitLocker status), suspend BitLocker protectors before changing boot
  entries, keep Windows Boot Manager first, verify with a re-dump.
- One-time machine migrations (removing/renaming installed software): dated
  `migrate_*()` functions in bootstrap.sh, every step guarded and idempotent,
  plus tombstone checks in check.sh so removed things can't creep back.
  Delete function + checks once all machines have migrated. Never delete
  user data in a migration (`brew uninstall` without `--zap`).
- bootstrap.sh sudo (Linux/WSL only; macOS never calls it): never
  `sudo bash bootstrap.sh` — stow/mise/fish would write root-owned files.
  `ensure_sudo()` runs `sudo -v` once, then a background `sudo -v -n` loop
  (every 60s, killed by the EXIT trap) keeps the 15-min ticket alive so it
  can't expire mid-run — bootstrap's privileged phase (`_ensure_wsl_conf`)
  installs `/etc/wsl.conf` while the ticket is alive, then up.sh's
  winget/fonts/VSCodium can outlast it. No-op if
  `sudo -n true` already succeeds. **Non-TTY (e.g. run from pi, no cached
  ticket): `sudo -v` aborts the whole script** — do the stow steps by hand (no
  sudo) and leave `ensure_system_tools`/`up.sh` for a real terminal.

## Capture tiers

Tier by how much analysis remains before the item is actionable:
`.pi/plans/` (host-local session scratch, gitignored, never commit) < `TODO.md` (analysis done, knock-off). Record at the lowest tier that fits; escalate only when an item outgrows its tier.
A plan's only required header is `> **Status:** draft | in-progress | landed (<commit>) | abandoned (<why>)` — a stale plan reads as ground truth to the next session.

## Reference material

**Gotchas** (things that went wrong, with fixes): `docs/GOTCHAS.md`
**How changes are made here** (principles): `docs/PRINCIPLES.md`
**Tiling WM keybinding table**: `docs/TILING.md`
**Waiting on CI or long-running processes** (measured cache TTLs): `docs/POLLING.md`
**Worktrees and workstreams (`wt`)**: `docs/WT.md`
**Agent skills**: `docs/SKILLS.md`
**Stack contract** (ownership, degradation): `docs/STACK.md`
**Pending work**: `TODO.md`
**Before changing provisioning behaviour** (`bootstrap.sh`, `check.sh`, `os/wsl/up.sh`):
skim `docs/GOTCHAS.md` and `TODO.md` first, then `.pi/plans/` if it exists — the
intended UX of a phase and more than one invariant are written down only there.
