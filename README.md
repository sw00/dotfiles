# dotfiles

Personal config files for macOS and Linux. Managed with
[GNU stow](https://www.gnu.org/software/stow/) and
[git-crypt](https://github.com/AGWA/git-crypt).

## Layout

Configs are applied in three layers, from most general to most specific:

```
base/           → applied on every platform
os/
  linux/        → Linux desktop (alacritty, environment source, gnupg, paseo, paseo-desktop, tailscale)
  macos/        → macOS (bash, brew, gnupg)
hosts/
  mbpm3/        → MacBook Pro M3 (alacritty, Brewfile-host, key remap agents)
  x13yg2/       → ThinkPad X13 Yoga Gen 2 running Linux Mint (magpie overlay, paseo)
  x1eg2/        → ThinkPad X1 Extreme Gen 2 running Pop!_OS (paseo, magpie overlay)
secrets/        → git-crypt encrypted (env.fish, leak patterns, account exports)
```

`base/` packages: `alacritty`, `bash`, `cc-safety-net`, `claude`, `fish`, `git`,
`magpie`, `mise`, `nono`, `nvim`, `paseo`, `pi`, `sesh`, `skills`, `ssh`, `tmux`,
`tokentelemetry`, `worktrunk`. (`bash` is tracked but not stowed — stock `.profile`
boilerplate; PATH is handled by fish. `gnupg` is stowed per-OS instead —
macOS and Linux use different pinentry wrappers, and `base/vscodium` is a
tracked source list, not stowed.)

Stow maps each package's directory tree into `~` with symlinks. For example,
`base/nvim/.config/nvim/init.lua` → `~/.config/nvim/init.lua`.

## Package managers

Three tiers, each managed by the appropriate tool:

| Level | Scope | macOS | Linux |
|---|---|---|---|
| 1 — OS packages | Desktop apps, system libs, platform integrations | Homebrew (`brew bundle`) | apt + flatpak |
| 2 — CLI tools | neovim, tmux, fzf, kubectl, … | mise | mise |
| 3 — Language runtimes | Node, Python, … | mise | mise |

**mise** (`base/mise/.config/mise/config.toml`) is the single source of truth
for levels 2 and 3 across all platforms. See that file for the full tool list.

Tools with no prebuilt binaries and no mise backend (`tig`, `graphviz`) are
installed by the OS package manager instead. `lf` and `sesh` use mise's ubi
backend (prebuilt GitHub release binaries) — see `base/mise`.

Placement rule: **mise first.** Before adding a CLI tool to brew/apt, check
`mise registry <tool>`; for GitHub-release binaries without a registry entry,
use `ubi:org/repo`. OS package managers keep only bootstrap prereqs (stow,
git-crypt, fish, mise itself), tools with no prebuilt binaries, platform
integrations (pinentry, wireguard), and native libs (libpq, ffmpeg).

Cross-platform desktop apps are cask entries in
`os/macos/brew/.Brewfile-base` with a Linux owner in `os/linux/flatpak.txt`
or an APT/DEB/SKIP entry in check.sh's parity table.

## Bootstrap

> **Prerequisite — all platforms:** the repo uses git-crypt. Clone first,
> then unlock before running `bootstrap.sh`, otherwise SSH and GPG configs
> will be skipped (encrypted blobs cannot be stowed safely).
>
> ```bash
> git clone git@github.com:sw00/dotfiles.git ~/dotfiles
> cd ~/dotfiles
> git-crypt unlock          # requires your GPG key to be available
> bash bootstrap.sh
> ```

### macOS

```bash
git clone git@github.com:sw00/dotfiles.git ~/dotfiles
cd ~/dotfiles
git-crypt unlock
bash bootstrap.sh
```

`bootstrap.sh` on macOS:
1. Installs Xcode CLT and Homebrew if absent
2. Stows all config layers
3. Runs `brew bundle` for `~/.Brewfile-base` and `~/.Brewfile-host`
4. Installs Fisher and fish plugins
5. Installs mise tools and language runtimes

### Linux

```bash
git clone git@github.com:sw00/dotfiles.git ~/dotfiles
cd ~/dotfiles
git-crypt unlock
bash bootstrap.sh
```

`bootstrap.sh` on Linux installs system tools via apt, then mise, then
CaskaydiaCove Nerd Font to `~/.local/share/fonts/`.

## Secrets and git-crypt

The following are encrypted at rest and only readable after `git-crypt unlock`:

| Path | Contents |
|---|---|
| `secrets/env.fish` | API tokens, sourced by `config.fish` at shell startup |
| `base/ssh/.ssh/config.d/` | SSH host configs (identity files are per-device, never in the repo) |

SSH private keys are per-device: none live in this repo, and `~/.ssh/config.d`
names the identity file each host expects, so generate a key on the machine that
needs it under that name.

**Unlock** requires your GPG private key. On a new machine, import it first:

```bash
gpg --import <exported-secret-key.asc>
git-crypt unlock
```

**Add a new collaborator** (run once on an unlocked clone):

```bash
git-crypt add-gpg-user <collaborator-gpg-key-id>
git push
```

## Adding a new host

Layering rule of thumb: **platform differences first, host differences last.**
Config that differs because of the OS (shell program, open-URL command,
pinentry) belongs in `os/<platform>/`; only genuine per-machine differences
(display DPI, hardware tuning, monitor layouts) belong in `hosts/<hostname>/`.

1. Create the host directory: `hosts/<hostname>/`
2. Alacritty: the platform layers (`os/linux`, `hosts/mbpm3` for macOS)
   already provide a full config importing `base.toml`. Add a host override
   only for display-specific tweaks (e.g. font size):
   ```
   hosts/<hostname>/alacritty/.config/alacritty/alacritty.toml
   ```
   It must start with an import of `base.toml`.
3. `bootstrap.sh` picks up `hosts/<hostname>/` automatically — no changes
   to the script needed.

The hostname is derived with `hostname -s | tr '[:upper:]' '[:lower:]'`.

## Local overrides (not tracked)

Some machine-specific settings don't belong in the repo:

| File | Purpose |
|---|---|
| `~/.config/tmux/tmux.local.conf` | Font size, status-bar tweaks per monitor |
| `~/.ssh/config.d/wtc.conf` | Work SSH hosts (referenced in `~/.ssh/config`) |

## Testing

```bash
bash check.sh
```

Tests cover shell script syntax, stow integrity across all platform stacks,
config parsability (tmux, git, fish), and structural invariants.
Requires `stow` and `fish`. `shellcheck` (installed via mise) enables
extended linting.

CI runs on every push via `.github/workflows/check.yml`.

AI coding agents: see `AGENTS.md` for design principles, layout invariants,
and operational gotchas.
