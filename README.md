# dotfiles

Personal config files for macOS, WSL2, and Linux. Managed with
[GNU stow](https://www.gnu.org/software/stow/) and
[git-crypt](https://github.com/AGWA/git-crypt).

## Layout

Configs are applied in three layers, from most general to most specific:

```
base/           → applied on every platform
os/
  linux/        → native Linux desktop (alacritty, gnupg, paseo, paseo-desktop, tailscale)
  macos/        → macOS (bash, brew, gnupg)
  wsl/          → WSL2 Linux side (git, gnupg, alacritty, paseo, up.sh)
    windows/    → content pushed to Windows FS (wsl.conf, VSCodium, winget list)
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
macOS and WSL use different pinentry wrappers.)

Stow maps each package's directory tree into `~` with symlinks. For example,
`base/nvim/.config/nvim/init.lua` → `~/.config/nvim/init.lua`.

## Package managers

Three tiers, each managed by the appropriate tool:

| Level | Scope | macOS | Linux / WSL2 | Windows |
|---|---|---|---|---|
| 1 — OS packages | Desktop apps, system libs, platform integrations | Homebrew (`brew bundle`) | apt | winget (via `up.sh`) |
| 2 — CLI tools | neovim, tmux, fzf, kubectl, … | mise | mise | mise |
| 3 — Language runtimes | Node, Python, … | mise | mise | mise |

**mise** (`base/mise/.config/mise/config.toml`) is the single source of truth
for levels 2 and 3 across all platforms. See that file for the full tool list.

Tools with no prebuilt binaries and no mise backend (`tig`, `graphviz`) are
installed by the OS package manager instead. `lf` and `sesh` use mise's ubi
backend (prebuilt GitHub release binaries) — see `base/mise`.

Placement rule: **mise first.** Before adding a CLI tool to brew/apt, check
`mise registry <tool>`; for GitHub-release binaries without a registry entry,
use `ubi:org/repo`. OS package managers keep only bootstrap prereqs (stow,
git-crypt, fish, mise itself), tools with no prebuilt binaries, platform
integrations (pinentry, wslu, wireguard), and native libs (libpq, ffmpeg).

Cross-platform desktop apps are listed twice by design — cask in
`os/macos/brew/.Brewfile-base` and winget ID in `os/wsl/windows/winget.txt`.
check.sh asserts the parity mapping; add or remove them as pairs.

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

### Windows (WSL2)

Open a WSL terminal and run:

```bash
git clone git@github.com:sw00/dotfiles.git ~/dotfiles
cd ~/dotfiles
git-crypt unlock
bash bootstrap.sh
```

`bootstrap.sh` on WSL additionally calls `os/wsl/up.sh`, which:
- Installs Windows apps from `os/wsl/windows/winget.txt` via `winget`
- Installs and registers CaskaydiaCove Nerd Font (per-user, no admin needed)
- Copies Alacritty config (`base.toml` + host override, else `os/wsl`
  platform default) to `%APPDATA%\Alacritty\`
- Installs VSCodium settings and extensions
- Copies `.wslconfig` (host-specific hardware tuning) to `%USERPROFILE%\`

`up.sh` is idempotent and can be re-run any time to re-apply Windows-side config.

**WSL is configured with systemd** (`os/wsl/windows/wsl.conf`). After first
run, restart WSL to apply: `wsl.exe --shutdown`.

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
2. Alacritty: the platform layers (`os/linux`, `os/wsl`, `hosts/mbpm3` for
   macOS) already provide a full config importing `base.toml`. Add a host
   override only for display-specific tweaks (e.g. font size):
   ```
   hosts/<hostname>/alacritty/.config/alacritty/alacritty.toml
   ```
   It must start with an import of `base.toml`. On WSL, `up.sh` prefers a
   host config over the `os/wsl` platform default when copying to Windows.
3. For WSL machines, add `.wslconfig` with memory/CPU tuning:
   ```
   hosts/<hostname>/.wslconfig
   ```
   `up.sh` reads this automatically by hostname at runtime.
4. `bootstrap.sh` picks up `hosts/<hostname>/` automatically — no changes
   to the script needed.

The hostname is derived with `hostname -s | tr '[:upper:]' '[:lower:]'`.

### Dual-boot machines (no current host; x1eg2 was WSL2 + Pop!_OS)

Keep the same hostname on both OSes. The `os/` layer separates what differs:
WSL stows `os/wsl/alacritty` (wsl.exe shell), native Linux stows
`os/linux/alacritty` (tmux shell), and only Windows-side files
(`.wslconfig`, komorebi via `up.sh`) are WSL-specific — so the same
`hosts/<hostname>/` is safe on both sides as long as it contains no
platform-specific stow packages. Put those in the `os/` layer instead.
x1eg2 has since dropped Windows and runs Pop!_OS alone, so no current host
dual-boots; the WSL layer stays in the repo for the next one.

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
