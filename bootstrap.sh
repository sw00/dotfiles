#!/usr/bin/env bash
# Bootstrap dotfiles across macOS, WSL2, and Linux.
# Idempotent: safe to re-run. Installs prerequisites if missing,
# then symlinks configs via GNU stow.
#
# Phases:
#   1. Privileged gate — prompts when a terminal is available; skips and
#      records privileged steps when it is not (no tty and no cached ticket)
#   2. Non-interactive — zero prompts; sudo only via phase 1's kept-alive ticket
#   3. Windows-side setup (WSL only)
#   4. Final report

set -euo pipefail

DOTFILES="${DOTFILES:-$HOME/dotfiles}"
# Exported: pi-settings-apply is a fish function that resolves the template from
# the environment, and a plain shell variable would make it fall back to
# $HOME/dotfiles on a checkout living anywhere else.
export DOTFILES

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m==>\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31m==>\033[0m %b\n' "$*" >&2; exit 1; }

# ── Sudo keepalive ─────────────────────────────────────────────────────────────
# Prompts for sudo once (if needed) and keeps the ticket alive for the rest of
# the script via a background sudo -v -n loop. This avoids mid-script password
# prompts on long operations (up.sh → ensure_system_tools, etc.).
# Call ensure_sudo at the start of any path that needs elevation.
#
# A cached ticket gets the same background loop as a freshly entered password:
# bootstrap's privileged phase runs early, but up.sh's Windows-side work can
# outlast the 15-minute ticket, and "it started with a ticket already cached"
# is exactly the run where nobody expects a password prompt to reappear.
# Start time (field 20 of /proc/<pid>/stat, past the comm field) identifies a PID
# *incarnation*: a recycled PID gets a different one.
_proc_start() { awk '{ sub(/.*\) /, ""); print $20 }' "/proc/$1/stat" 2>/dev/null; }
_SUDO_PID=""
_SUDO_OK=0
_PRIV_SKIPPED=()
_cleanup_sudo() {
    [[ -n "$_SUDO_PID" ]] && kill "$_SUDO_PID" 2>/dev/null || true
}
_has_tty() { [[ -t 0 ]] || ( : <>/dev/tty ) 2>/dev/null; }
ensure_sudo() {
    # Returns 0 when privileged work may run (root, cached ticket, or a real
    # terminal answered sudo -v), 1 when this run has no terminal to ask on.
    # A 1 leaves phase 2/3/4 to converge everything unprivileged and names the
    # skipped steps at the end — do NOT abort before stow/apply/daemon steps.
    if [[ $EUID -eq 0 ]]; then _SUDO_OK=1; return 0; fi
    trap _cleanup_sudo EXIT

    if sudo -n true 2>/dev/null; then
        log "sudo ticket already valid — keeping it alive for this run"
    else
        # No ticket, so a password is required.  Skip rather than block on a
        # prompt nobody can answer: sudo reads /dev/tty if it can open it, else
        # stdin — neither means nobody is there to type.
        if ! _has_tty; then
            warn "sudo needs a password but this run has no terminal to prompt on — skipping privileged steps"
            return 1
        fi
        log "sudo required — entering password (will be cached for this session)"
        sudo -v || return 1
    fi
    _SUDO_OK=1

    # Background loop: keep the ticket alive as long as this script runs, and bow
    # out if the script is gone — a SIGKILLed bootstrap leaves no trap to stop it.
    # Liveness is PID *plus* start time, not `kill -0` alone: once a recycled PID
    # belongs to an unrelated process the loop would go on renewing a sudo ticket
    # on this host forever, which is worse than the expiry it exists to prevent.
    # The tick cap bounds it even if that predicate is ever wrong.  (`$$` is the
    # main shell even inside a subshell, and /proc is fine here — ensure_sudo only
    # runs on Linux/WSL.)  Fds are detached on purpose: an orphaned `sleep` must
    # not hold bootstrap's stdout open, or a `bootstrap.sh | tee log` never sees
    # EOF (docs/GOTCHAS.md).
    local _self_start; _self_start="$(_proc_start "$$")"
    (
        _ticks=0
        while (( _ticks < 480 )) \
            && [[ "$(_proc_start "$$")" == "$_self_start" ]] \
            && sudo -v -n 2>/dev/null; do
            _ticks=$((_ticks + 1))
            sleep 60
        done
    ) >/dev/null 2>&1 &
    _SUDO_PID=$!
}

_report_privileged_skips() {
    [[ ${#_PRIV_SKIPPED[@]} -gt 0 ]] || return 0
    warn "bootstrap incomplete — privileged steps skipped:"
    local step
    for step in "${_PRIV_SKIPPED[@]}"; do
        warn "  - $step"
    done
    warn "finish from a terminal: sudo -v, then ./bootstrap.sh"
    return 1
}

detect_platform() {
    case "$(uname -s)" in
        Darwin) echo macos ;;
        Linux)
            if [[ -e /proc/sys/fs/binfmt_misc/WSLInterop ]] || [[ -n "${WSL_DISTRO_NAME:-}" ]]; then
                echo wsl
            else
                echo linux
            fi
            ;;
        *) err "unsupported OS: $(uname -s)" ;;
    esac
}

normalize_hostname() {
    local h
    h="$(hostname)"
    h="${h%%.*}"
    printf '%s' "$h" | tr '[:upper:]' '[:lower:]'
}

# ── git-crypt key resolution ──────────────────────────────────────────────────
# Priority: DOTFILES_KEY env > $1 positional > TTY read > empty (abort).
# Returns the key path on stdout, or empty string if none found.
_resolve_gitcrypt_key() {
    # A set-but-broken DOTFILES_KEY is reported where a human will see it, but it
    # does not veto a valid positional path: the env var is the first PREFERENCE,
    # not the only allowed source (see the priority list above).
    local _bad_env=""
    if [[ -n "${DOTFILES_KEY:-}" ]] && { [[ ! -f "$DOTFILES_KEY" ]] || [[ ! -r "$DOTFILES_KEY" ]]; }; then
        _bad_env="$DOTFILES_KEY"
    fi

    # 1. DOTFILES_KEY environment variable
    if [[ -n "${DOTFILES_KEY:-}" ]] && [[ -f "$DOTFILES_KEY" ]]; then
        echo "$DOTFILES_KEY"
        return 0
    fi

    # 2. First positional argument
    if [[ -n "${1:-}" ]] && [[ -f "$1" ]]; then
        echo "$1"
        return 0
    fi

    # 3. TTY interactive prompt
    if [[ -t 0 ]]; then
        printf 'git-crypt key path: ' >&2
        IFS= read -r _key </dev/tty
        if [[ -n "$_key" ]] && [[ -f "$_key" ]]; then
            echo "$_key"
            return 0
        fi
    fi

    # 4. No key found. A bad DOTFILES_KEY is named here, once, because it is the
    # usual reason a machine that worked yesterday now finds no key at all.
    if [[ -n "$_bad_env" ]]; then
        warn "DOTFILES_KEY is set but is not a readable file: $_bad_env"
    fi
    return 1
}

# ── System package installation ───────────────────────────────────────────────
# Installs all system-level prerequisites in one batch per platform.
# macOS: brew + stow + git-crypt + fish  (non-interactive; no sudo)
# Linux/WSL: one apt/dnf/pacman transaction — stow, git-crypt, fish,
#   plus all tools that mise cannot provide (tig, graphviz, pstree, mosh,
#   wireguard-tools, gcc, make, unzip, xclip, pinentry-tty, ± pinentry-gtk2,
#   ± alacritty).

# Mapping from command name → package name where they differ per manager.
# Key is the command; value is the installable package name.
_pkg_name() {
    local cmd="$1" mgr="$2"
    case "$mgr:$cmd" in
        apt:gcc)      echo build-essential ;; # meta-package: gcc g++ make libc6-dev
        apt:make)     echo build-essential ;; # same meta-package; apt deduplicates
        apt:pstree)   echo psmisc ;;
        pacman:pstree) echo psmisc ;;
        apt:docker)   echo docker.io ;;
        # graphviz, wireguard-tools and wl-clipboard ship no binary of the package's
        # own name: the wanted array checks commands, so these map command → package.
        apt:dot|dnf:dot|pacman:dot) echo graphviz ;;
        apt:wg|dnf:wg|pacman:wg)    echo wireguard-tools ;;
        apt:wl-copy|dnf:wl-copy|pacman:wl-copy) echo wl-clipboard ;;
        pacman:gcc)   echo base-devel ;;
        pacman:make)  echo base-devel ;;
        *)            echo "$cmd" ;;
    esac
}

_install_pkgs() {
    # One package per call on purpose: a single unavailable name (a moved repo, a
    # renamed package) must not abort the whole bootstrap — it is reported and the
    # rest still install.
    local mgr="$1"; shift
    local cmds=("$@")
    local failed=() cmd pkg
    [[ "$mgr" == "apt" ]] && sudo apt-get update -qq || true
    for cmd in "${cmds[@]}"; do
        pkg="$(_pkg_name "$cmd" "$mgr")"
        case "$mgr" in
            apt)    sudo apt-get install -y "$pkg" || failed+=("$cmd") ;;
            dnf)    sudo dnf install -y "$pkg" || failed+=("$cmd") ;;
            pacman) sudo pacman -S --noconfirm "$pkg" || failed+=("$cmd") ;;
        esac
    done
    if [[ ${#failed[@]} -gt 0 ]]; then
        warn "system packages failed to install: ${failed[*]}"
    fi
}

_detect_pkg_mgr() {
    if   command -v apt-get >/dev/null 2>&1; then echo apt
    elif command -v dnf     >/dev/null 2>&1; then echo dnf
    elif command -v pacman  >/dev/null 2>&1; then echo pacman
    else echo ""
    fi
}

_ensure_third_party_apt_repos() {
    # Third-party apt repos, native Linux only (WSL keeps the Windows-side
    # clients, macOS uses brew). Idempotent: an existing source list or an
    # installed command is left alone; a failed fetch warns and skips so the rest
    # of the system tools still install. Two apps need one:
    # - tailscale has no package in the distro repos: its own key + source list.
    # - zapfast has no distro package and no flathub ID, and its GitHub .deb has
    #   no self-updater, so the signed "plenty" repo (shared with Takt) owns the
    #   install and apt/mintupdate owns updates. The key's fingerprint is pinned
    #   and verified before anything is trusted.
    # VSCodium used to have an apt repo here too, but downloads.vscodium.com
    # fails TLS verification — the app now comes from flathub
    # (`ensure_flatpak_apps` + os/linux/flatpak.txt), and the stale source list
    # is removed.
    local codename
    codename="$( . /etc/os-release 2>/dev/null; printf '%s' "${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}" )"

    if ! command -v tailscale >/dev/null 2>&1 \
        && [[ ! -e /etc/apt/sources.list.d/tailscale.list ]]; then
        if [[ -n "$codename" ]] \
            && curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${codename}.noarmor.gpg" \
                | sudo tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null \
            && curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${codename}.tailscale-keyring.list" \
                | sudo tee /etc/apt/sources.list.d/tailscale.list >/dev/null; then
            log "tailscale: added the official apt repo (${codename})"
        else
            warn "tailscale: could not add the official apt repo for '${codename:-unknown}' — skipping"
        fi
    fi

    if ! command -v zapfast >/dev/null 2>&1 \
        && [[ ! -e /etc/apt/sources.list.d/plenty.sources ]]; then
        local fp=B0B95BF2B3E883399AD408210F7B5D50F63E25E8
        local tmp; tmp="$(mktemp -d)" || { warn "zapfast: mktemp failed — skipping"; return 0; }
        mkdir -m 700 "$tmp/gnupg" || { warn "zapfast: could not prepare gpg homedir — skipping"; rm -rf "$tmp"; return 0; }   # gpg --show-keys refuses a missing homedir
        if command -v gpg >/dev/null 2>&1 \
            && curl -fsSL -o "$tmp/plenty.gpg" https://pkgs.plenty.is/apt/plenty.gpg \
            && [[ "$(gpg --homedir "$tmp/gnupg" --batch --show-keys --with-colons \
                    "$tmp/plenty.gpg" 2>/dev/null \
                    | sed -n '/^pub:/{n;s/^fpr:\{9\}\([^:]*\):.*/\1/p;}')" == "$fp" ]]; then
            if sudo install -d -m 0755 /etc/apt/keyrings \
                && sudo install -m 0644 "$tmp/plenty.gpg" /etc/apt/keyrings/plenty.gpg \
                && printf 'Types: deb\nURIs: https://pkgs.plenty.is/apt\nSuites: stable\nComponents: main\nSigned-By: /etc/apt/keyrings/plenty.gpg\n' \
                    | sudo tee /etc/apt/sources.list.d/plenty.sources >/dev/null; then
                log "zapfast: added the signed plenty apt repo"
            else
                warn "zapfast: could not write the plenty apt repo — skipping"
            fi
        else
            warn "zapfast: plenty repo key did not verify (want $fp) — skipping"
        fi
        rm -rf "$tmp"
    fi

    if [[ -e /etc/apt/sources.list.d/vscodium.list ]]; then
        sudo rm -f /etc/apt/sources.list.d/vscodium.list \
            /usr/share/keyrings/vscodium-archive-keyring.gpg
        log "vscodium: removed the retired apt repo (flathub owns the app)"
    fi
}

ensure_flatpak_apps() {
    # Native Linux desktop apps: flathub IDs listed in os/linux/flatpak.txt.
    # Mint and Pop ship the remote configured; add a user remote when missing so a
    # fresh install still provisions without sudo. Flatpak owns updates because the
    # sandbox blocks in-app self-updaters. No-op when already present.
    local platform="${platform:-$(detect_platform)}"
    [[ "$platform" == "linux" ]] || return 0
    command -v flatpak >/dev/null 2>&1 || { warn "flatpak apps: flatpak not on PATH — skipping"; return 0; }
    if ! grep -qx flathub <<<"$(flatpak remotes --columns=name 2>/dev/null)"; then
        flatpak remote-add --if-not-exists --user flathub https://flathub.org/repo/flathub.flatpakrepo 2>/dev/null \
            || warn "flatpak: could not add the flathub remote — installs may fail"
    fi
    local list="$DOTFILES/os/linux/flatpak.txt"
    [[ -f "$list" ]] || { warn "flatpak apps: $list not found — skipping"; return 0; }
    local installed id
    installed="$(flatpak list --app --columns=application 2>/dev/null)"
    while IFS= read -r id; do
        if grep -qxF "$id" <<<"$installed"; then
            log "flatpak: $id already installed"
            continue
        fi
        log "flatpak: installing $id from flathub"
        flatpak install -y flathub "$id" >/dev/null 2>&1 \
            || warn "flatpak: install failed for $id — install by hand: flatpak install flathub $id"
    done < <(grep -vE '^[[:space:]]*(#|$)' "$list")
    # Mint's flatpak.sh puts XDG_DATA_DIRS on PATH but not the exports dir, so the
    # VSCodium CLI (`com.vscodium.codium`) is not reachable as `codium` without a link.
    local cli=/var/lib/flatpak/exports/bin/com.vscodium.codium
    [[ -x "$cli" ]] || cli="$HOME/.local/share/flatpak/exports/bin/com.vscodium.codium"
    if [[ -x "$cli" && ! -e "$HOME/.local/bin/codium" ]]; then
        ln -s "$cli" "$HOME/.local/bin/codium" && log "vscodium: linked ~/.local/bin/codium"
    fi
    return 0
}

_install_system_packages() {
    local platform="$1"

    case "$platform" in
        macos)
            if ! command -v brew >/dev/null 2>&1; then
                log "installing Homebrew"
                NONINTERACTIVE=1 /bin/bash -c \
                    "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
                if   [[ -x /opt/homebrew/bin/brew ]]; then eval "$(/opt/homebrew/bin/brew shellenv)"
                elif [[ -x /usr/local/bin/brew    ]]; then eval "$(/usr/local/bin/brew shellenv)"
                fi
            fi
            local pkg
            for pkg in stow git-crypt fish; do
                if ! command -v "$pkg" >/dev/null 2>&1; then
                    log "brew install $pkg"
                    brew install "$pkg"
                fi
            done
            ;;
        linux|wsl)
            local mgr; mgr="$(_detect_pkg_mgr)"
            [[ -n "$mgr" ]] || err "no known package manager found"

            local wanted=(stow git-crypt fish tig dot pstree mosh wg gcc make unzip xclip pinentry-tty ffmpeg)
            if [[ "$platform" == "wsl" ]]; then
                wanted+=(pinentry-gtk2)   # gtk pinentry for WSLg; xclip for tmux clipboard
            else
                # native Linux: terminal, screenshots (apt beats the flatpak
                # sandbox for Flameshot's save path), containers (macOS uses
                # colima), VPN (tailscale ships a third-party apt repo) and
                # WhatsApp (zapfast from the signed plenty repo above)
                wanted+=(alacritty flameshot docker tailscale zapfast flatpak wl-copy)
                if [[ "$mgr" == "apt" ]]; then
                    _ensure_third_party_apt_repos
                fi
            fi

            local missing=()
            for cmd in "${wanted[@]}"; do
                command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
            done

            if [[ ${#missing[@]} -eq 0 ]]; then
                log "system packages already installed"
            else
                log "installing system packages via $mgr: ${missing[*]}"
                _install_pkgs "$mgr" "${missing[@]}"
            fi

            # docker (apt package docker.io) needs its daemon enabled and the user in
            # the docker group before the CLI works without sudo. Native Linux only.
            if [[ "$platform" == "linux" ]] && command -v docker >/dev/null 2>&1; then
                sudo systemctl enable --now docker >/dev/null 2>&1 \
                    || warn "docker: could not enable the systemd service"
                case " $(id -nG "$USER" 2>/dev/null) " in
                    *" docker "*) ;;
                    *) sudo usermod -aG docker "$USER" \
                        && log "docker: added $USER to the docker group (re-login to use it)" ;;
                esac
            fi
            ;;
        *) err "unsupported platform: $platform" ;;
    esac
}

# ── WSL privileged helpers ────────────────────────────────────────────────────

_ensure_wsl_conf() {
    local src="$DOTFILES/os/wsl/windows/wsl.conf"
    [[ -f "$src" ]] || { warn "wsl.conf not found at $src — skipping"; return 0; }
    if sudo test -f /etc/wsl.conf; then
        if [[ "$(sudo cat /etc/wsl.conf)" == "$(cat "$src")" ]]; then
            log "/etc/wsl.conf unchanged"
            return 0
        fi
        local bak
        bak="/etc/wsl.conf.bak-$(date +%Y-%m-%d)"
        # Keep the FIRST backup of the day: a second differing run would otherwise
        # overwrite the hand-tuned original with the copy this script installed.
        if ! sudo test -e "$bak"; then
            sudo cp -f /etc/wsl.conf "$bak"
            warn "/etc/wsl.conf differed from $src — backed up to $bak"
        else
            warn "/etc/wsl.conf differed from $src — original already saved at $bak"
        fi
    fi
    log "installing /etc/wsl.conf"
    sudo cp -f "$src" /etc/wsl.conf
}

_ensure_wsl_gpg() {
    # gpg-agent does NOT expand ~ in pinentry-program; the path must be absolute.
    # Write gpg-agent.conf with $HOME expanded at install time — same pattern as
    # ensure_macos_gpg.  Moved here from os/wsl/up.sh so the privileged phase
    # owns all gpg-agent config.
    mkdir -p "$HOME/.gnupg"
    chmod 700 "$HOME/.gnupg"
    [ -L "$HOME/.gnupg/gpg-agent.conf" ] && rm -f "$HOME/.gnupg/gpg-agent.conf"
    log "writing ~/.gnupg/gpg-agent.conf (pinentry-wsl, \$HOME expanded)"
    cat > "$HOME/.gnupg/gpg-agent.conf" << EOF
# gpg-agent.conf — WSL2  (written by bootstrap.sh; \$HOME expanded at install time)
#
# pinentry-wsl.sh dispatches to the right pinentry for each context:
#   - VSCodium Remote WSL server (no TTY)  -> pinentry-gtk-2 via WSLg
#   - Alacritty / interactive terminal     -> pinentry-gtk-2 via WSLg
#   - Fallback (no display)                -> pinentry-curses / pinentry-tty
pinentry-program $HOME/.gnupg/pinentry-wsl.sh
default-cache-ttl 28800
max-cache-ttl 86400
EOF
    chmod +x "$HOME/.gnupg/pinentry-wsl.sh" 2>/dev/null || true
    gpg-connect-agent reloadagent /bye >/dev/null 2>&1 || true
}

# ── Non-interactive helpers ───────────────────────────────────────────────────

ensure_fisher() {
    # Install Fisher and plugins. Runs once; fish_plugins file is the manifest.
    if ! command -v fish >/dev/null 2>&1; then
        warn "fish not installed — skipping Fisher setup"
        return 0
    fi

    local plugins="$HOME/.config/fish/fish_plugins"

    if fish -c 'functions -q fisher' 2>/dev/null; then
        log "fisher already installed"
    else
        log "installing fisher"
        fish -c '
            curl -sL https://raw.githubusercontent.com/jorgebucaran/fisher/HEAD/functions/fisher.fish \
                | source && fisher install jorgebucaran/fisher
        ' 2>&1
    fi

    if [[ -f "$plugins" ]]; then
        log "installing fish plugins"
        fish -c 'fisher update' 2>&1
    fi
}

ensure_nerd_font() {
    # Install CaskaydiaCove Nerd Font Mono — the font used in alacritty and VSCodium.
    # macOS: handled by Brewfile-base cask. Windows/WSL: handled by up.sh.
    # This function is for native Linux only.
    if grep -qi 'CaskaydiaCove' <<<"$(fc-list 2>/dev/null)"; then
        log "CaskaydiaCove Nerd Font already installed"
        return 0
    fi

    if ! command -v fc-cache >/dev/null 2>&1; then
        warn "fontconfig not found — skipping font installation"
        return 0
    fi

    log "installing CaskaydiaCove Nerd Font"
    local tmp; tmp=$(mktemp -d)
    curl -fsSL \
        "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/CascadiaCode.zip" \
        -o "$tmp/CascadiaCode.zip"

    local font_dir="$HOME/.local/share/fonts/CaskaydiaCove"
    mkdir -p "$font_dir"

    # Extract Mono variants only — these map to "CaskaydiaCove Nerd Font Mono".
    # Uses Python stdlib zipfile to avoid an unzip dependency.
    python3 - <<PYEOF
import zipfile, os
with zipfile.ZipFile('$tmp/CascadiaCode.zip') as z:
    for name in z.namelist():
        if 'NerdFontMono' in name and name.endswith('.ttf'):
            dest = os.path.join('$font_dir', os.path.basename(name))
            with open(dest, 'wb') as f:
                f.write(z.read(name))
PYEOF

    fc-cache -f "$font_dir"
    rm -rf "$tmp"
    log "CaskaydiaCove Nerd Font installed"
}

migrate_app_trim() {
    # 2026-07 app-trim migration (lean core-apps pass). Uninstalls casks removed
    # from the Brewfiles and finishes the Docker Desktop → colima move.
    # Every step is guarded, so this is a no-op once a machine has migrated.
    # Delete this function (and its call) once all macs have bootstrapped past it.
    #
    # Note: user data is intentionally NOT removed — Zotero's library, Docker
    # Desktop's VM disk (~/Library/Containers/com.docker.docker), and app prefs
    # stay on disk. Delete those by hand if unwanted.
    # appcleaner and dbeaver-community were re-adopted later (Brewfile-base /
    # Brewfile-host, 2026-11 audit) and left this list, like caffeine above.
    local trimmed=(
        gpg-suite httpie-desktop calibre zotero
        mouseless rectangle libreoffice
        megasync docker-desktop
    )
    # caffeine is deliberately absent: it is declared in the host Brewfile again,
    # and a trimmed cask that is also declared is installed by brew bundle and
    # uninstalled here on every run. See hosts/mbpm3/brew/.Brewfile-host.
    local cask
    for cask in "${trimmed[@]}"; do
        if brew list --cask "$cask" >/dev/null 2>&1; then
            log "uninstalling trimmed cask: $cask"
            brew uninstall --cask "$cask" \
                || warn "could not uninstall $cask — remove manually"
        fi
    done

    # megasync: its stow package was deleted, leaving a dangling LaunchAgent
    # symlink that stow cannot unstow. Boot out and remove it.
    local mega_agent="$HOME/Library/LaunchAgents/mega.mac.megaupdater.plist"
    if [[ -L "$mega_agent" ]]; then
        log "removing stale megasync LaunchAgent"
        launchctl bootout "gui/$(id -u)/mega.mac.megaupdater" >/dev/null 2>&1 || true
        rm -f "$mega_agent"
    fi

    # WhatsApp Messenger was superseded by ZapFast (cask in Brewfile-base, MSI on
    # Windows), so its `mas` line left the host Brewfile and nothing updates it
    # any more. Remove the app; its chat data stays on disk (no user data here).
    # `mas list` indents every line (" 310633997 WhatsApp (26.45.75)"), so the id
    # has to be matched as a whole whitespace-delimited field — a line-anchored
    # pattern silently never matches, which is how this migration first shipped
    # as a no-op.
    if command -v mas >/dev/null 2>&1 && grep -qE '(^|[[:space:]])310633997([[:space:]]|$)' <<<"$(mas list 2>/dev/null)"; then
        log "uninstalling superseded WhatsApp Messenger (mas 310633997)"
        mas uninstall 310633997 || warn "could not uninstall WhatsApp — remove it manually"
    fi

    # colima (installed by Brewfile-host just now): finish the Docker Desktop
    # replacement — CLI plugins on ~/.docker/cli-plugins and a running VM.
    if command -v colima >/dev/null 2>&1; then
        local plugins_dir="$HOME/.docker/cli-plugins"
        mkdir -p "$plugins_dir"
        local plugin src
        for plugin in docker-compose docker-buildx; do
            src="$(brew --prefix)/opt/$plugin/bin/$plugin"
            if [[ -x "$src" && ! -e "$plugins_dir/$plugin" ]]; then
                log "linking docker CLI plugin: $plugin"
                ln -sfn "$src" "$plugins_dir/$plugin"
            fi
        done
        if ! colima status >/dev/null 2>&1; then
            log "starting colima VM (first start downloads the image — slow)"
            colima start || warn "colima start failed — run 'colima start' manually"
        fi
    fi
}

_ensure_paseo_config() {
    # Paseo writes its config files on first launch, so on a host that used the
    # app BEFORE this repo shipped the package, stow_dir's plain-file preflight
    # would `rm` the live settings — listen address, allowed Host headers, agent
    # profiles, possibly a bcrypt password hash — and replace them with the tracked
    # copy, silently. Keep the bytes: move the live file aside and say where it
    # went. Idempotent: a stow link, an identical copy, or a host with no tracked
    # package all fall straight through.
    #
    # Platform pairs: macOS uses hosts/<host>/paseo plus the desktop app's own
    # settings (os/macos/paseo). Native Linux uses hosts/<host>/paseo plus
    # os/linux/paseo-desktop; the shared os/linux/paseo package is the systemd
    # unit only. WSL uses the loopback os/wsl/paseo daemon config (the Windows
    # desktop settings live on the Windows side and are pushed by up.sh, not
    # stowed into WSL $HOME). The app writes desktop-settings.json through
    # tempfile+rename without resolving symlinks (0.21.5/0.22.1 bundle,
    # desktop-settings.js), so after an in-app toggle the live path is a plain
    # file again and this must move it aside instead of letting preflight abort.
    local platform="${platform:-$(detect_platform)}"
    local live tracked backup
    local -a pairs=()
    case "$platform" in
        macos)
            pairs+=("$HOME/.paseo/config.json|$DOTFILES/hosts/$host/paseo/.paseo/config.json")
            pairs+=("$HOME/Library/Application Support/Paseo/desktop-settings.json|$DOTFILES/os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json")
            ;;
        wsl)
            pairs+=("$HOME/.paseo/config.json|$DOTFILES/os/wsl/paseo/.paseo/config.json")
            ;;
        *)
            pairs+=("$HOME/.paseo/config.json|$DOTFILES/hosts/$host/paseo/.paseo/config.json")
            pairs+=("$HOME/.config/Paseo/desktop-settings.json|$DOTFILES/os/linux/paseo-desktop/.config/Paseo/desktop-settings.json")
            ;;
    esac
    for pair in "${pairs[@]}"; do
        live="${pair%%|*}"
        tracked="${pair#*|}"
        [[ -f "$tracked" ]] || continue
        [[ -f "$live" && ! -L "$live" ]] || continue
        if cmp -s "$live" "$tracked"; then
            # Identical bytes: nothing can be lost, but a plain file is STILL a fatal
            # _stow_preflight conflict, so drop it and let stow write the link.
            rm -f "$live"
            continue
        fi
        backup="$live.pre-dotfiles-$(date +%Y%m%dT%H%M%S)"
        if mv "$live" "$backup"; then
            warn "paseo: live ${live##*/} differed from $tracked — moved to $backup"
            warn "paseo: merge anything host-local from it into the tracked file, then commit that"
        else
            warn "paseo: could not move $live aside — stow will drop those bytes"
        fi
    done
}

_ensure_greentile_dir() {
    # A GUI install of greenTile copies a plain directory into
    # ~/.local/share/cinnamon/extensions/greenTile@carsteneu; stow cannot replace
    # a non-empty plain directory, so _stow_preflight would abort the run. Move
    # that directory aside and keep the bytes. That install's settings file is
    # moved aside too: Cinnamon keeps stored values across the schema upgrade, so
    # it would otherwise shadow the stowed settings-override.json defaults.
    # Idempotent: an absent host package, a stow link, or an already-stowed dir
    # (extension.js is a symlink) fall straight through.
    [[ -n "${host:-}" && -d "$DOTFILES/hosts/$host/greentile" ]] || return 0
    local live="$HOME/.local/share/cinnamon/extensions/greenTile@carsteneu"
    local spices="${XDG_CONFIG_HOME:-$HOME/.config}/cinnamon/spices/greenTile@carsteneu/greenTile@carsteneu.json"
    local backup stamp
    [[ -d "$live" && ! -L "$live" ]] || return 0
    [[ -L "$live/extension.js" ]] && return 0
    stamp=$(date +%Y%m%dT%H%M%S)
    backup="$live.pre-dotfiles-$stamp"
    if mv "$live" "$backup"; then
        warn "greentile: GUI-installed extension dir moved to $backup — the stowed copy replaces it"
        if [[ -f "$spices" && ! -L "$spices" ]]; then
            if mv "$spices" "$spices.pre-dotfiles-$stamp"; then
                warn "greentile: settings moved to $spices.pre-dotfiles-$stamp — the override defaults apply on next load"
            else
                warn "greentile: could not move $spices aside — merge old hotkeys from it or reset in the GUI"
            fi
        fi
    else
        warn "greentile: could not move $live aside — stow will conflict on the next run"
    fi
}

migrate_pi_settings_desync() {
    # 2026-10 pi-settings desync migration. The old scheme stowed
    # ~/.pi/agent/settings.json as a SYMLINK into base/pi/.pi/agent/settings.json,
    # so every pi session wrote its runtime state straight back into the tracked
    # file: the working tree went dirty on its own and two hosts pulling the same
    # branch fought over settings. The live file is now host-local and untracked;
    # tracked intent lives in settings.desired.json, which pi never reads.
    #
    # This de-references the link IN PLACE: the target's bytes are copied to a
    # temp file in the agent dir first, then moved over the symlink path, so the
    # bytes the link pointed at (including lastChangelogVersion and any host-local
    # `packages` edit) are kept, mode included. `mv` replaces the link, never the
    # repo file behind it. When the target is already gone the link is dropped and
    # pi-settings-apply rebuilds from the template — which is the normal case,
    # because the commit that renamed the tracked file also dangles the link. No
    # state is lost that a pull would not have blocked on: an uncommitted edit to
    # the tracked settings.json refuses the pull.
    #
    # No-op when the live file is already a real file or absent. Idempotent, and
    # never deletes user data. Delete this function (and its call) once all
    # machines have bootstrapped past it.
    local live="$HOME/.pi/agent/settings.json"

    [[ -L "$live" ]] || return 0   # real file, or nothing there: nothing to do

    local target resolved repo_real
    target="$(readlink "$live" 2>/dev/null || true)"
    # stow writes RELATIVE links (../../dotfiles/...), so a raw readlink never
    # starts with the absolute $DOTFILES prefix: resolve both sides first, or
    # every real host reads as "outside the repo" and the migration silently
    # no-ops. realpath is non-strict, so a dangling link resolves too (python3
    # is already a bootstrap dependency, and macOS readlink has no -f).
    resolved="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$live" 2>/dev/null || true)"
    repo_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$DOTFILES" 2>/dev/null || true)"
    [[ -n "$resolved" ]] || resolved="$target"
    [[ -n "$repo_real" ]] || repo_real="$DOTFILES"
    case "$resolved" in
        "$repo_real"/*) ;;   # the old stowed scheme — ours to fix
        *)
            warn "pi settings: $live is a symlink outside the dotfiles repo (→ ${resolved:-?}) — leaving it alone"
            return 0
            ;;
    esac

    local dir tmp
    dir="$(dirname "$live")"

    if [[ ! -f "$live" ]]; then
        # Dangling: the package file was renamed to settings.desired.json, so no
        # bytes are left to preserve — the content lives on as the template.
        # Drop the stale link; pi-settings-apply rebuilds the live file from it.
        log "pi settings: removing dangling symlink ~/.pi/agent/settings.json (→ $target)"
        rm -f "$live"
        return 0
    fi

    if ! tmp="$(mktemp "$dir/.settings.json.migrate.XXXXXX" 2>/dev/null)"; then
        warn "pi settings: cannot create a temp file in $dir — leaving the symlink in place"
        return 0
    fi
    if ! cp -p "$live" "$tmp"; then   # cp follows the symlink: copies the target's bytes AND its mode
        rm -f "$tmp"
        warn "pi settings: cannot read through $live — leaving the symlink in place"
        return 0
    fi

    if [[ -L "$live" ]]; then      # re-check: nothing may have replaced it meanwhile
        if mv -f "$tmp" "$live"; then
            log "pi settings: ~/.pi/agent/settings.json is now host-local (was a stow symlink → $target)"
        else
            rm -f "$tmp"
            warn "pi settings: could not replace the symlink at $live — run 'pi-settings-apply' by hand"
        fi
    else
        rm -f "$tmp"
    fi
    return 0
}

apply_pi_settings() {
    # 2026-10 pi-settings apply hook (companion to migrate_pi_settings_desync).
    # The live file is host-local now, so a fresh host has none at all and an
    # existing host may be behind template edits. Re-sync it from the tracked
    # template once pi is installed. Non-interactive, no sudo, no scheduler —
    # pi reads settings at startup, so this is startup-default hygiene.
    # No-op (never a failure) when the template, fish, or the fish function is
    # missing, so bootstrap still works on a host that has not pulled the change.
    local template="$DOTFILES/base/pi/.pi/agent/settings.desired.json"

    if [[ ! -f "$template" ]]; then
        log "pi settings: no settings.desired.json template yet — skipping apply"
        return 0
    fi
    if ! command -v fish >/dev/null 2>&1; then
        warn "pi settings: fish not on PATH — skipping pi-settings-apply"
        return 0
    fi
    if ! fish -c 'functions -q pi-settings-apply' >/dev/null 2>&1; then
        log "pi settings: pi-settings-apply not installed yet — skipping"
        return 0
    fi

    log "pi settings: syncing ~/.pi/agent/settings.json to the tracked template"
    if ! fish -c 'pi-settings-apply'; then
        warn "pi-settings-apply failed — run it by hand once the cause is clear"
    fi
    return 0
}

apply_magpie() {
    # 2026-12 magpie apply hook (companion to apply_pi_settings).
    # magpie's intent lives in base/magpie/desired.json and is applied by the
    # fish function magpie-apply. magpie owns ~/.config/magpie and its live keys;
    # base/magpie is deliberately NOT a stow package, and the template only
    # references env vars that magpie-apply's Python reads from secrets/env.fish
    # itself, only when a key is needed and not already in the environment.
    # Non-interactive, no sudo, no scheduler — magpie reads providers.json at
    # startup.
    # No-op (never a failure) when the template, magpie, fish, or the fish
    # function is missing, so bootstrap still works on a host without magpie.
    local template="$DOTFILES/base/magpie/desired.json" bin

    if [[ ! -f "$template" ]]; then
        log "magpie: no desired.json template yet — skipping apply"
        return 0
    fi
    if ! command -v magpie >/dev/null 2>&1; then
        warn "magpie: not installed — pi's default provider (magpie on 127.0.0.1:3425) is unreachable until it is; skipping magpie-apply"
        return 0
    fi
    bin="$(command -v magpie)"
    # WSL interop can resolve `magpie` to the Windows binary under /mnt/c; the
    # applier would then get a native Windows data dir and re-add every provider.
    if [[ "$bin" == /mnt/c/* || "$bin" == *"/WindowsApps/"* ]]; then
        warn "magpie: magpie resolves to a Windows binary ($bin) — skipping magpie-apply"
        return 0
    fi
    if ! command -v fish >/dev/null 2>&1; then
        warn "magpie: fish not on PATH — skipping magpie-apply"
        return 0
    fi
    if ! fish -c 'functions -q magpie-apply' >/dev/null 2>&1; then
        log "magpie: magpie-apply not installed yet — skipping"
        return 0
    fi

    log "magpie: syncing the live providers to the tracked template"
    if ! fish -c 'magpie-apply'; then
        warn "magpie-apply failed — run it by hand once the cause is clear"
    fi
    return 0
}

apply_greentile_bindings() {
    # 2026-12 Cinnamon/greenTile apply hook (x13yg2, hosts/x13yg2/greentile).
    # Workspace count, WM/focus hotkeys and the extension enable flag live in
    # dconf, not in stowable files, so converge them here. greenTile's own
    # hotkeys ride the stowed settings-override.json, not this function.
    # Skipped wherever the Cinnamon keybinding schema is absent (GNOME, WSL, CI)
    # or the host has no greentile package.
    [[ -n "${host:-}" && -d "$DOTFILES/hosts/$host/greentile" ]] || return 0
    if ! command -v gsettings >/dev/null 2>&1; then
        return 0
    fi
    if ! grep -qx 'org.cinnamon.desktop.keybindings.wm' < <(gsettings list-schemas 2>/dev/null); then
        return 0
    fi
    local wm=org.cinnamon.desktop.keybindings.wm
    local uuid='greenTile@carsteneu'
    local cur new key i

    set_key() { gsettings set "$1" "$2" "$3" || warn "greentile: gsettings set $2 failed"; }

    log "greentile: applying Cinnamon workspaces and WM keybindings"
    set_key org.cinnamon.desktop.wm.preferences num-workspaces 10

    # Focus directions: greenTile's push-tile-* handlers (lib/runtime/focus.js)
    set_key "$wm" push-tile-left "['<Alt>h']"
    set_key "$wm" push-tile-down "['<Alt>j']"
    set_key "$wm" push-tile-up "['<Alt>k']"
    set_key "$wm" push-tile-right "['<Alt>l']"

    # Workspaces: alt+1..9 and alt+0 for workspace 10
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if [[ $i -eq 10 ]]; then key=0; else key=$i; fi
        set_key "$wm" "switch-to-workspace-$i" "['<Alt>$key']"
        set_key "$wm" "move-to-workspace-$i" "['<Alt><Shift>$key']"
    done

    set_key "$wm" close "['<Alt>q', '<Alt>F4']"
    set_key "$wm" switch-monitor "['<Alt><Control>h', '<Alt><Control>l', '<Super>p', 'XF86Display']"
    set_key "$wm" move-to-monitor-left "['<Alt><Shift><Control>h']"
    set_key "$wm" move-to-monitor-right "['<Alt><Shift><Control>l']"

    cur=$(gsettings get org.cinnamon enabled-extensions 2>/dev/null || true)
    if [[ -n "$cur" && "$cur" != *"$uuid"* ]]; then
        cur="${cur#@as }"
        cur="${cur#[}"
        cur="${cur%]}"
        if [[ -n "$cur" ]]; then
            new="[$cur, '$uuid']"
        else
            new="['$uuid']"
        fi
        gsettings set org.cinnamon enabled-extensions "$new" || warn "greentile: could not enable $uuid"
    fi
    return 0
}

apply_tablet_settings() {
    # 2026-12 Cinnamon tablet/rotation apply hook (x13yg2, hosts/x13yg2/tablet).
    # Auto-rotation is off by default (orientation-lock=true); the pen matrix
    # script rides the stowed autostart entry. Skipped wherever the Cinnamon
    # touchscreen schema is absent (GNOME, WSL, CI) or the host has no tablet package.
    [[ -n "${host:-}" && -d "$DOTFILES/hosts/$host/tablet" ]] || return 0
    if ! command -v gsettings >/dev/null 2>&1; then
        return 0
    fi
    if ! grep -qx 'org.cinnamon.settings-daemon.peripherals.touchscreen' < <(gsettings list-schemas 2>/dev/null); then
        return 0
    fi
    log "tablet: enabling Cinnamon automatic screen rotation"
    gsettings set org.cinnamon.settings-daemon.peripherals.touchscreen orientation-lock false \
        || warn "tablet: gsettings set orientation-lock failed"
    return 0
}

apply_flameshot_bindings() {
    # 2026-01 Cinnamon screenshot → Flameshot hook (runs on any Cinnamon host
    # with flameshot). csd-media-keys hard-codes spawning cinnamon-screenshot
    # for the six screenshot media keys, so clear those and carry the Print
    # combos as custom keybindings instead. Print keeps the whole-screen
    # default, now via `flameshot full`. Skipped wherever the Cinnamon
    # keybinding schema is absent (GNOME, WSL, macOS, CI); warns when flameshot
    # is missing (bindings would point at nothing).
    if ! command -v gsettings >/dev/null 2>&1; then
        return 0
    fi
    if ! grep -qx 'org.cinnamon.desktop.keybindings' < <(gsettings list-schemas 2>/dev/null); then
        return 0
    fi
    if ! command -v flameshot >/dev/null 2>&1; then
        warn "flameshot: not on PATH — skipping screenshot keybindings"
        return 0
    fi
    local kb=org.cinnamon.desktop.keybindings
    local mk=org.cinnamon.desktop.keybindings.media-keys
    local cks=org.cinnamon.desktop.keybindings.custom-keybinding
    local cpath=/org/cinnamon/desktop/keybindings/custom-keybindings
    local key cur id n entry val i dirty=0 new_ids=0

    # 1. Read existing custom-list ids first, preserving unrelated entries.
    #    A failed read must not look like an empty list (that would drop other
    #    shortcuts on the final write). Python parses GVariant string arrays
    #    exactly; the writer below re-encodes them as valid GVariant.
    if ! cur=$(gsettings get "$kb" custom-list 2>/dev/null); then
        warn "flameshot: could not read Cinnamon custom-list — skipping keybindings"
        return 0
    fi
    local ids
    if ! ids=$(python3 -c '
import ast, sys
s = sys.argv[1].strip()
if s.startswith("@as "):
    s = s[4:]
try:
    v = ast.literal_eval(s)
except Exception:
    sys.exit(1)
if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
    sys.exit(1)
sys.stdout.write("\n".join(v))
' "$cur"); then
        warn "flameshot: could not parse Cinnamon custom-list — skipping keybindings"
        return 0
    fi

    # 2. Stop csd-media-keys from spawning cinnamon-screenshot behind our backs
    for key in screenshot screenshot-clip area-screenshot area-screenshot-clip \
        window-screenshot window-screenshot-clip; do
        gsettings set "$mk" "$key" "[]" || warn "flameshot: gsettings set $key failed"
    done

    # 3. Converge the six entries: reuse the id whose name matches, else
    #    allocate the lowest free customN (the GUI's add path assumes that
    #    shape). Print keeps the whole-screen default; Alt falls back to gui
    #    because flameshot has no active-window mode.
    local -a names bindings cmds
    names=(
        'flameshot full screen'
        'flameshot gui'
        'flameshot full to clipboard'
        'flameshot gui to clipboard'
        'flameshot window (gui fallback)'
        'flameshot window to clipboard (gui fallback)'
    )
    bindings=(
        "['Print']"
        "['<Shift>Print']"
        "['<Control>Print']"
        "['<Control><Shift>Print']"
        "['<Alt>Print']"
        "['<Control><Alt>Print']"
    )
    cmds=(
        'flameshot full'
        'flameshot gui'
        'flameshot full -c'
        'flameshot gui -c --accept-on-select'
        'flameshot gui'
        'flameshot gui -c --accept-on-select'
    )
    for i in "${!names[@]}"; do
        id=""
        while read -r entry; do
            [[ -z "$entry" ]] && continue
            if [[ "$(gsettings get "$cks:$cpath/$entry/" name 2>/dev/null | tr -d "'")" == "${names[$i]}" ]]; then
                id="$entry"
                break
            fi
        done <<<"$ids"
        if [[ -z "$id" ]]; then
            n=0
            while grep -qx "custom$n" <<<"$ids"; do
                n=$((n + 1))
            done
            id="custom$n"
            if [[ -n "$ids" ]]; then ids+=$'\n'"$id"; else ids="$id"; fi
            new_ids=1
        fi
        if [[ "$(gsettings get "$cks:$cpath/$id/" name 2>/dev/null || true)" != "'${names[$i]}'" \
            || "$(gsettings get "$cks:$cpath/$id/" binding 2>/dev/null || true)" != "${bindings[$i]}" \
            || "$(gsettings get "$cks:$cpath/$id/" command 2>/dev/null || true)" != "'${cmds[$i]}'" ]]; then
            dirty=1
        fi
        gsettings set "$cks:$cpath/$id/" name "'${names[$i]}'" \
            || warn "flameshot: gsettings set name failed for $id"
        gsettings set "$cks:$cpath/$id/" binding "${bindings[$i]}" \
            || warn "flameshot: gsettings set binding failed for $id"
        gsettings set "$cks:$cpath/$id/" command "'${cmds[$i]}'" \
            || warn "flameshot: gsettings set command failed for $id"
    done

    # 4. All converged: no list write, so an unchanged session is a no-op.
    [[ $dirty -eq 0 && $new_ids -eq 0 ]] && return 0

    # 5. Write the merged list LAST: keybindings.js reloads custom shortcuts on
    #    changed::custom-list only, so every named entry must already have its
    #    keys. If the id list itself did not change, Cinnamon never sees a
    #    signal on a plain rewrite — toggle through empty to force the reload.
    if [[ $new_ids -eq 1 ]]; then
        if ! val=$(printf '%s' "$ids" | python3 -c '
import json, sys
ids = [x for x in sys.stdin.read().splitlines() if x]
sys.stdout.write("[" + ", ".join(json.dumps(x) for x in ids) + "]")
'); then
            warn "flameshot: could not encode Cinnamon custom-list — skipping write"
            return 0
        fi
        gsettings set "$kb" custom-list "$val" || warn "flameshot: gsettings set custom-list failed"
    else
        gsettings set "$kb" custom-list "[]" || warn "flameshot: gsettings clear custom-list failed"
        gsettings set "$kb" custom-list "$cur" || warn "flameshot: gsettings rewrite custom-list failed"
    fi
    return 0
}

ensure_flameshot_autostart() {
    # 2026-01 flameshot tray autostart (companion to apply_flameshot_bindings).
    # flameshot owns ~/.config/autostart/Flameshot.desktop and startupLaunch in
    # ~/.config/flameshot/flameshot.ini — converge through its own command
    # (works with no DISPLAY), never a stowed file (app-written files are
    # foreign). Linux only: macOS has flameshot too but its login-item story is
    # unverified and out of scope.
    [[ "$(detect_platform)" == "linux" ]] || return 0
    command -v flameshot >/dev/null 2>&1 || return 0
    log "flameshot: enabling autostart"
    flameshot config --autostart true \
        || warn "flameshot: 'config --autostart true' failed — run it by hand"
    return 0
}

ensure_magpie_autostart() {
    # 2026-12 magpie autostart hook (companion to apply_magpie).
    # magpie owns its service: bootstrap injects only the intent through
    # magpie's own command, never a stowed plist (load_macos_launch_agents skips
    # plists outside $DOTFILES by design — app-written agents are foreign).
    # The menu-bar app and the headless daemon both serve port 3425, so they
    # must never be installed on the same host: macOS opens the app at login,
    # Linux/WSL installs the systemd --user daemon.
    # Never fails bootstrap; warns and leaves the rest to the next run.
    local bin platform status
    if ! bin="$(command -v magpie 2>/dev/null)"; then
        warn "magpie autostart: magpie not on PATH — pi's default provider stays unreachable; skipping"
        return 0
    fi
    platform="$(detect_platform)"
    if [[ "$platform" == "macos" ]]; then
        if ! magpie autostart on; then
            warn "magpie autostart: 'magpie autostart on' failed — run it by hand"
        fi
        return 0
    fi
    # WSL interop can resolve `magpie` to the Windows binary under /mnt/c;
    # installing the daemon from Linux would install a Windows-side service.
    if [[ "$bin" == /mnt/c/* || "$bin" == *"/WindowsApps/"* ]]; then
        warn "magpie autostart: magpie resolves to a Windows binary ($bin) — skipping daemon install"
        return 0
    fi
    if ! magpie daemon install; then
        warn "magpie daemon: install failed — run 'magpie daemon install' by hand"
        return 0
    fi
    # status exits 0 even when the service is stopped, so key off its output.
    status="$(magpie daemon status 2>&1 || true)"
    if grep -qi 'stopped' <<<"$status"; then
        if ! magpie daemon start; then
            warn "magpie daemon: start failed — run 'magpie daemon start' by hand"
        fi
    fi
    return 0
}

ensure_paseo_desktop_linux() {
    # Native Linux desktop app: no apt repo, so install the pinned GitHub
    # release .deb after sha256 verification. Skip whenever dpkg says the
    # package is installed — the app's electron-updater owns updates (it writes
    # ~/.config/Paseo/.updaterId and app-update-pacing.json), so bootstrap must
    # never pin or downgrade a live install. Warn-only on failure.
    local platform="${platform:-$(detect_platform)}"
    [[ "$platform" == "linux" ]] || return 0
    if [[ "$(dpkg-query -W -f='${Status}' paseo 2>/dev/null)" == "install ok installed" ]]; then
        log "paseo desktop: already installed (self-updating)"
        return 0
    fi
    if [[ "$(uname -m)" != "x86_64" ]]; then
        warn "paseo desktop: release pin is amd64 only — skipping on $(uname -m)"
        return 0
    fi
    if ! command -v curl >/dev/null 2>&1 \
        || ! command -v apt-get >/dev/null 2>&1 \
        || ! command -v sha256sum >/dev/null 2>&1; then
        warn "paseo desktop: curl/apt-get/sha256sum missing — skipping"
        return 0
    fi
    local ver=0.22.1
    local deb="Paseo-${ver}-amd64.deb"
    local sha=1704993893ce8b3cd9d76267cd703e2d7bc80c3b2d3315d3b5e96ac3685855b1
    local url="https://github.com/getpaseo/paseo/releases/download/v${ver}/${deb}"
    if [[ "${_SUDO_OK:-0}" != 1 ]]; then
        warn "paseo desktop: no sudo in this run — skipping $deb install"
        _PRIV_SKIPPED+=("Paseo desktop $deb (sudo apt install ./$deb)")
        return 0
    fi
    local tmp; tmp="$(mktemp -d)" || { warn "paseo desktop: mktemp failed — skipping"; return 0; }
    if ! curl -fsSL -o "$tmp/$deb" "$url"; then
        warn "paseo desktop: download failed — install by hand from $url"
        rm -rf "$tmp"
        return 0
    fi
    if ! printf '%s  %s\n' "$sha" "$tmp/$deb" | sha256sum -c - >/dev/null 2>&1; then
        warn "paseo desktop: checksum mismatch — refusing to install $deb"
        rm -rf "$tmp"
        return 0
    fi
    log "paseo desktop: installing $deb"
    if sudo apt-get install -y "$tmp/$deb" >/dev/null 2>&1; then
        log "paseo desktop: installed"
    else
        warn "paseo desktop: apt install failed — install by hand from $url"
    fi
    rm -rf "$tmp"
}

ensure_paseo_daemon() {
    # Linux and WSL run the Paseo daemon behind a stowed systemd --user unit; the
    # unit is owned by os/linux/paseo (WSL stows the same package), not generated
    # by the CLI (0.21.6 has no `daemon install`). On WSL the Windows desktop app
    # is only a client (its built-in daemon is disabled by up.sh's
    # desktop-settings push). Never fails bootstrap.
    local platform="${platform:-$(detect_platform)}"
    [[ "$platform" == "wsl" || "$platform" == "linux" ]] || return 0
    local unit="$HOME/.config/systemd/user/paseo.service"
    if [[ ! -e "$unit" && ! -L "$unit" ]]; then
        log "paseo daemon: no systemd unit at $unit — skipping"
        return 0
    fi
    local bin
    if bin="$(command -v paseo 2>/dev/null)"; then
        :
    elif [[ -x "$HOME/.local/share/mise/shims/paseo" ]]; then
        # Fresh bootstrap: mise shims are not on PATH until fish activation, but
        # the unit starts the same absolute shim path.
        bin="$HOME/.local/share/mise/shims/paseo"
    else
        log "paseo daemon: paseo not on PATH — skipping"
        return 0
    fi
    # WSL interop can resolve `paseo` to a Windows binary under /mnt/c; enabling
    # a Linux systemd unit from that is not the daemon we want.
    if [[ "$bin" == /mnt/c/* || "$bin" == *"/WindowsApps/"* ]]; then
        warn "paseo daemon: paseo resolves to a Windows binary ($bin) — skipping systemd unit"
        return 0
    fi
    if ! command -v systemctl >/dev/null 2>&1; then
        warn "paseo daemon: systemctl not found — skipping"
        return 0
    fi
    if ! systemctl --user daemon-reload; then
        warn "paseo daemon: systemctl --user daemon-reload failed"
        return 0
    fi
    if ! systemctl --user enable --now paseo.service; then
        warn "paseo daemon: could not enable/start paseo.service — run it by hand"
        return 0
    fi
    if systemctl --user is-active --quiet paseo.service; then
        log "paseo daemon: active (systemd --user)"
    else
        warn "paseo daemon: paseo.service is not active — check 'systemctl --user status paseo.service'"
    fi
    return 0
}

ensure_vscodium_extensions() {
    # Install VSCodium extensions from the canonical list used by all platforms.
    # macOS: called after brew bundle (which installs the VSCodium cask).
    # Linux: the flathub app (`ensure_flatpak_apps`), via its exported CLI.
    # WSL/Windows: handled by up.sh via codium.cmd.
    local ext_file="$DOTFILES/os/wsl/windows/vscodium/extensions.txt"
    [[ -f "$ext_file" ]] || return 0

    local codium_cmd=""
    for candidate in codium codium-oss \
        "/Applications/VSCodium.app/Contents/Resources/app/bin/codium" \
        /var/lib/flatpak/exports/bin/com.vscodium.codium \
        "$HOME/.local/share/flatpak/exports/bin/com.vscodium.codium"; do
        command -v "$candidate" >/dev/null 2>&1 && codium_cmd="$candidate" && break
    done
    if [[ -z "$codium_cmd" ]]; then
        warn "codium not found — skipping VSCodium extension installation"
        return 0
    fi

    log "installing VSCodium extensions from extensions.txt"
    grep -v '^#' "$ext_file" | grep -v '^$' | while read -r ext; do
        "$codium_cmd" --install-extension "$ext" --force 2>&1 \
            | grep -vE 'already installed|DeprecationWarning|trace-deprecation' || true
    done
}

ensure_homebrew_bundle() {
    # Run brew bundle for each Brewfile stowed to ~.
    # Brewfile-base (os/macos) installs shared desktop apps.
    # Brewfile-host (hosts/<host>) installs machine-specific apps and deps.
    for brewfile in ~/.Brewfile-base ~/.Brewfile-host; do
        [[ -f "$brewfile" ]] || continue
        log "brew bundle --file=$brewfile"
        brew bundle --file="$brewfile"
    done
}

migrate_flameshot_tap_cask() {
    # 2026-11: Flameshot moved from the (now disabled) homebrew/cask cask
    # "flameshot" to upstream's tap cask "flameshot-org-flameshot". Both install
    # /Applications/Flameshot.app, so a machine still carrying the old cask would
    # fail the new install — and the stale Caskroom entry owns that app path, so a
    # later `brew uninstall --cask flameshot` would delete the new app. Drop the
    # old cask first. Config under ~/.config/flameshot is untouched: no --zap.
    # Delete this function (and its tombstone in check.sh) once no machine
    # carries the old cask.
    if grep -qx 'flameshot' <<<"$(brew list --cask 2>/dev/null)"; then
        log "migrating: removing the old homebrew/cask flameshot (superseded by the tap cask)"
        brew uninstall --cask flameshot || warn "could not remove the old flameshot cask"
    fi
}

ensure_flameshot_quarantine() {
    # Flameshot's macOS build is ad-hoc signed, not notarized — which is why it
    # comes from flameshot-org/flameshot rather than homebrew/cask (see
    # os/macos/brew/.Brewfile-base). A cask install carries the download's
    # com.apple.quarantine xattr onto the .app, and Gatekeeper then kills the app
    # on launch (`Killed: 9`, exit 137). HOMEBREW_CASK_OPTS=--no-quarantine does
    # NOT strip it (measured 2026-11-13, Homebrew 7.0.14), so strip it here.
    local app="/Applications/Flameshot.app"
    [[ -d "$app" ]] || return 0
    if grep -qx 'com.apple.quarantine' <<<"$(xattr "$app" 2>/dev/null)"; then
        log "stripping com.apple.quarantine from Flameshot.app (unnotarized build)"
        xattr -dr com.apple.quarantine "$app" || warn "could not strip quarantine from $app"
    fi
}

ensure_meeting_reminder() {
    # MeetingReminder (github.com/adamswbrown/meeting-reminder) ships GitHub
    # release DMGs only — no cask, no tap (brew rejects a tap dir that isn't
    # its own git repo, so a dotfiles-hosted tap is out). Same shape as the
    # ZapFast MSI block in os/wsl/up.sh: pinned version, sha256 verified
    # before install, idempotent. Unlike ZapFast there is NO self-updater, so
    # this pin IS the upgrade path: bump version+sha256 together (a check.sh
    # guard asserts the pair). Seed failure warns, never aborts bootstrap.
    local version="3.6.1"
    local sha256="a5fa80a29dc5d28054d489ee4eb684be7e945465c31c33e63eeac8312aa15679"
    local app="/Applications/MeetingReminder.app"
    local installed
    installed=$(defaults read "$app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null)
    if [[ "$installed" == "$version" ]]; then
        log "MeetingReminder $version already installed - skipping"
        return 0
    fi
    [[ -n "$installed" ]] && log "MeetingReminder $installed -> upgrading to $version"

    local dmg="MeetingReminder-$version.dmg"
    local url="https://github.com/adamswbrown/meeting-reminder/releases/download/v$version/$dmg"
    local tmpdir
    tmpdir=$(mktemp -d)
    log "downloading MeetingReminder $version"
    curl -fsSL "$url" -o "$tmpdir/$dmg" \
        || { warn "MeetingReminder download failed - install manually from $url"; rm -rf "$tmpdir"; return 0; }
    echo "$sha256  $tmpdir/$dmg" | shasum -a 256 -c - >/dev/null \
        || { warn "sha256 mismatch for $dmg - not installing"; rm -rf "$tmpdir"; return 0; }

    local mnt
    mnt=$(mktemp -d)
    if ! hdiutil attach "$tmpdir/$dmg" -nobrowse -quiet -mountpoint "$mnt"; then
        warn "could not mount $dmg"
        rm -rf "$tmpdir" "$mnt"
        return 0
    fi
    rm -rf "$app"   # old install is user-owned (DMG drag/cp); rm keeps cp clean
    cp -R "$mnt/MeetingReminder.app" /Applications/ \
        || warn "could not copy MeetingReminder.app into /Applications"
    hdiutil detach "$mnt" -quiet
    rm -rf "$tmpdir"
    xattr -dr com.apple.quarantine "$app" 2>/dev/null   # defensive, Flameshot-style
    log "MeetingReminder $version installed"
}

ensure_tmux_plugins() {
    # Plugins are sourced directly in tmux.conf (no TPM) to avoid TPM's
    # startup overhead (~8 s on WSL from repeated tmux list-keys calls).
    # This function clones each plugin if the directory is missing.
    local plugins_dir="$HOME/.config/tmux/plugins"
    mkdir -p "$plugins_dir"

    # "name url" pairs — indexed array, not associative: stock macOS bash is 3.2
    # and rejects `declare -A`.
    local plugins=(
        "tmux-resurrect https://github.com/tmux-plugins/tmux-resurrect"
        "tmux-window-name https://github.com/ofirgall/tmux-window-name"
    )

    local entry name url dir
    for entry in "${plugins[@]}"; do
        name="${entry%% *}"
        url="${entry#* }"
        dir="$plugins_dir/$name"
        if [[ -d "$dir" ]]; then
            log "tmux plugin already installed: $name"
        else
            log "cloning tmux plugin: $name"
            git clone --depth=1 "$url" "$dir"
        fi
    done
}

ensure_mise() {
    # Install mise if absent, then install all tools from .config/mise/config.toml.
    # macOS: mise is installed by ensure_homebrew_bundle (Brewfile-base) and will
    #        already be in PATH here — the curl block below is skipped entirely.
    # Linux: no Homebrew; install from the official installer into ~/.local/bin.
    if ! command -v mise >/dev/null 2>&1; then
        log "installing mise"
        curl -fsSL https://mise.run | sh
        # Add to PATH for the remainder of this script
        export PATH="$HOME/.local/bin:$PATH"
    else
        log "mise $(mise --version) already installed"
    fi

    if [[ -f "$HOME/.config/mise/config.toml" ]]; then
        log "mise install (CLI tools + runtimes)"
        mise install --yes
    else
        warn "no mise config found at ~/.config/mise/config.toml — skipping"
    fi
}

_ensure_self_managed() {
    # Shared body for the apps that own themselves (pi, claude — see AGENTS.md):
    # installed by upstream's installer, updated by upstream's updater, and
    # deliberately absent from the mise config.
    #
    #   $1 name    — tool name; also its mise shim, install dir and config key
    #   $2 layout  — path only upstream's installer creates (half of "is it
    #                self-managed")
    #   $3 root    — path the entrypoint must resolve inside (the other half)
    #   $4 url     — upstream installer URL, run as `curl -fsSL $4 | $5`
    #   $5 shell   — sh or bash, whichever that installer is written for
    #
    # Skip-when-installed is the whole point: this runs on every bootstrap, and
    # upgrading is NOT a bootstrap concern.  Moving the harness version under
    # the prompts in this repo has to be paired with the smoke
    # eval, so upgrades live in the deliberate `agents-update` function
    # (base/fish) instead.  Bootstrap only converges to "self-managed at all".
    #
    # On a first install pi's installer offers to launch pi ("Start pi now?") —
    # but only when its stdout is a terminal, and answering yes `exec`s pi over
    # the installer's process.  That steals the terminal and leaves bootstrap
    # waiting under the new pi session until pi exits (docs/GOTCHAS.md, "pi");
    # installing is bootstrap's job, launching never is — same split as upgrades
    # above.  claude's installer takes no input.
    local name="$1" layout="$2" root="$3" url="$4" shell="$5"
    local tool_path="" resolved=""
    # realpath both sides: a symlinked component of $HOME would otherwise make
    # the comparison below fail and re-run the installer for nothing.
    local root_real
    root_real="$(realpath "$root" 2>/dev/null || printf '%s' "$root")"

    # Stale artefact of the mise-managed era: `mise uninstall <tool>` leaves the
    # shim behind, and while it exists mise stays first on PATH for that tool —
    # `command -v` reports the shim (so the upstream installer thinks its
    # entrypoint is not on PATH and offers to rewrite shell config), and the
    # shim errors outright if ~/.local/bin ever leaves PATH.  mise only creates
    # shims for tools it manages, so it never comes back on its own.
    # -L as well as -e: a shim whose mise target is gone is dangling, and -e
    # follows the link, so it would otherwise be left behind.
    local shim="$HOME/.local/share/mise/shims/$name"
    if [[ -L "$shim" || -e "$shim" ]] && ! grep -qE "^[[:space:]]*${name}[[:space:]]*=" \
        "$HOME/.config/mise/config.toml" 2>/dev/null; then
        log "removing stale mise shim for $name ($name is not mise-managed)"
        rm -f "$shim"
    fi

    if command -v "$name" >/dev/null 2>&1; then
        tool_path="$(command -v "$name")"
        resolved="$(realpath "$tool_path" 2>/dev/null || printf '%s' "$tool_path")"
    fi

    # "Self-managed" needs both halves: upstream's layout exists AND the tool
    # resolves inside it.  Layout alone is not enough — a stale mise/brew copy
    # elsewhere on PATH would shadow the entrypoint this is meant to verify.
    if [[ -e "$layout" ]] && [[ "$resolved" == "$root_real/"* ]]; then
        log "$name already self-managed ($tool_path) — version left alone (upgrade: agents-update)"
    else
        if [[ -n "$tool_path" ]]; then
            warn "$name resolves to $tool_path (not the upstream install) — running the installer"
        fi
        log "installing $name (upstream installer, latest)"
        # stdout through a pipe, never the terminal: that is what makes pi's
        # tty-based launch offer decline itself (`[ -t 1 ] || return 0`, then
        # `exec pi`, which would steal the terminal — docs/GOTCHAS.md, "pi").
        # `cat >&2` keeps the installer's output visible and streaming rather
        # than buffered, and merging stderr in keeps the two streamed in order.
        # Never redirect the installer's stdin: `$shell` reads its own script
        # from there, so `</dev/null` would feed it an empty script and the
        # install would silently no-op (it exits 0).
        curl -fsSL "$url" | "$shell" 2>&1 | cat >&2 \
            || err "$name: upstream installer failed (see above)"
        # Trusting the pipeline's status is not enough — verify the layout this
        # whole branch is about, so a silent no-op install cannot pass.
        [[ -e "$layout" ]] || err "$name: installer finished but $layout is missing"
    fi

    # mise-era leftovers, pruned only once the upstream install exists: the mise
    # copy is the only fallback if the installer didn't run (no network), so it
    # must never be removed first.  `mise uninstall` also clears the download
    # cache; the rm covers a host where mise isn't on PATH.
    local mise_dir="$HOME/.local/share/mise/installs/$name"
    if [[ -e "$layout" && -d "$mise_dir" ]]; then
        log "pruning the mise-era $name install ($name is not mise-managed)"
        # `mise uninstall` also clears the download cache, but it can exit 0
        # while leaving the version symlinks behind (seen on pi and claude:
        # installs/<name>/{latest,0.82} dangling once the version dir went), so
        # the rm — not the uninstall — is what satisfies check.sh's "no stale
        # mise install directory" guard.
        if command -v mise >/dev/null 2>&1; then
            mise uninstall "$name" >/dev/null 2>&1 || true
        fi
        rm -rf "$mise_dir"
    fi
}

# True when ~/.local/bin/pi honours the recorded pi-use variant $1, using the
# SAME link shapes pi-use writes: bolt is a same-dir relative name (its launcher
# and its release binary both live beside ~/.local/bin/pi-bolt), pig is the pi-pig
# launcher (PiG needs PIG_USE_PI_DIRS=1 set at exec, so it gets a launcher where the
# self-updating variants cannot), and the pre-2026-12 absolute binary path is still
# accepted for a host that has not re-flipped.
_pi_use_link_matches() {
    local want="$1" target
    [[ -L "$HOME/.local/bin/pi" ]] || return 1
    target="$(readlink "$HOME/.local/bin/pi")" || return 1
    case "$want" in
        bolt) [[ "$target" == "pi-bolt" ]] ;;
        pig) [[ "$target" == "pi-pig" || "$target" == "pig" || "$target" == /*/pig ]] ;;
        pi) [[ "$target" == "../../.pi/agent/bin/pi" || "$target" == "$HOME/.pi/agent/bin/pi" ]] ;;
        *) return 1 ;;
    esac
}

ensure_pi() {
    # pi owns itself via its managed installer — the one layout where
    # `pi update` works (see AGENTS.md).  Must run after ensure_mise: the
    # installer installs through npm, which the mise-managed node provides.
    # The marker file, not a version string, is what the updater keys off.
    #
    # pi-use (stowed from base/pi/.local/bin) may deliberately point `pi` at
    # pi-bolt, which shares ~/.pi/agent.  _ensure_self_managed would read that
    # entrypoint as "not self-managed" (it resolves outside ~/.pi/agent), re-run
    # the installer, silently flip the machine back to upstream pi AND move its
    # version with no eval pairing — the thing this repo forbids.  A recorded
    # bolt choice the link still honours is a state to leave alone, not drift.
    local variant=""
    if [[ -r "$HOME/.pi/agent/pi-variant" ]]; then
        IFS= read -r variant <"$HOME/.pi/agent/pi-variant" || true
    fi
    if [[ "$variant" == "bolt" || "$variant" == "pig" ]] && _pi_use_link_matches "$variant"; then
        log "pi is $variant by choice (pi-use $variant) — entrypoint left alone (flip: pi-use pi)"
        return 0
    fi
    _ensure_self_managed pi \
        "$HOME/.pi/agent/install/managed-install.json" \
        "$HOME/.pi/agent" \
        https://pi.dev/install.sh sh
}

ensure_bolt() {
    # pi-bolt is the default `pi` binary: pi 1.4.0 compiled ahead of time, running
    # on the SAME ~/.pi/agent as upstream pi (settings, auth, trust, sessions and
    # the extension stack are shared, which is why no provisioning is needed here).
    # It owns itself like pi and claude: the curl installer puts a release tree in
    # ~/.pi-bolt and links ~/.local/bin/pi-bolt, and `pi update --self` replaces
    # that tree in place. Bootstrap therefore converges "installed at all" only —
    # never a version, which is the deliberate agents-update pairing.
    local link="$HOME/.local/bin/pi-bolt" resolved
    if [[ -e "$link" ]]; then
        resolved="$(realpath "$link" 2>/dev/null || printf '%s' "$link")"
        [[ -x "$resolved" ]] && return 0
    fi
    command -v curl >/dev/null 2>&1 || { warn "pi-bolt: curl not on PATH — skipping"; return 0; }
    log "pi-bolt: installing (the default pi variant; ~/.pi-bolt)"
    # PIBOLT_YES: without it the installer waits for a keypress on a tty, which a
    # bootstrap run must never do (same rule as pi's "Start pi now?" — GOTCHAS).
    if curl -fsSL https://pi-bolt.opensec.in/install.sh | PIBOLT_YES=1 sh; then
        log "pi-bolt: installed"
    else
        warn "pi-bolt: install failed (offline?) — the default stays on upstream pi"
    fi
    return 0
}

ensure_variant_default() {
    # Converge the UNRECORDED case only: a host that has never recorded a pi-use
    # choice runs pi-bolt. A recorded choice (pi, bolt or pig) is deliberate and is
    # never overridden — ensure_pi's guard is what stops bootstrap undoing it, and
    # flipping back is `pi-use pi`. No-ops when either piece is missing, so a host
    # that has not pulled this change keeps working unchanged.
    local variant=""
    if [[ -r "$HOME/.pi/agent/pi-variant" ]]; then
        IFS= read -r variant <"$HOME/.pi/agent/pi-variant" || true
    fi
    if ! command -v pi-use >/dev/null 2>&1; then
        log "pi variant: pi-use is not stowed yet — leaving the pi entrypoint alone"
        return 0
    fi
    if [[ -n "$variant" ]]; then
        log "pi variant: recorded choice ($variant) — leaving the pi entrypoint alone (flip: pi-use pi|bolt|pig)"
        return 0
    fi
    if ! command -v pi-bolt >/dev/null 2>&1; then
        log "pi variant: pi-bolt is not installed — the default stays on upstream pi"
        return 0
    fi
    log "pi variant: no recorded choice — pointing pi at pi-bolt (flip back: pi-use pi)"
    pi-use bolt || warn "pi variant: pi-use bolt failed — run it by hand once the cause is clear"
    return 0
}

ensure_claude() {
    # Claude Code owns itself the same way pi does (see AGENTS.md): its updater
    # only ever touches the native layout under ~/.local/share/claude, and a
    # mise copy both goes stale and shadows the native entrypoint on PATH.  Must
    # run after ensure_mise: the installer shells out to curl and jq.  The
    # versions dir, not a version string, is what the updater keys off.
    _ensure_self_managed claude \
        "$HOME/.local/share/claude/versions" \
        "$HOME/.local/share/claude" \
        https://claude.ai/install.sh bash
}

ensure_magpie() {
    # magpie owns itself like pi and claude: the upstream installer
    # (usemagpie.ai/install.sh, every download sha256-checked) puts the magpie
    # command in ~/.local/bin — the macOS app in /Applications, the Linux desktop
    # or terminal build at the same CLI path. Bootstrap converges "installed at
    # all" only: the tracked template pins auto-update off and `agents-update`
    # pairs the deliberate upgrade.
    local platform="${platform:-$(detect_platform)}"
    if [[ "$platform" == "macos" ]]; then
        _ensure_self_managed magpie \
            "/Applications/magpie.app" \
            "/Applications/magpie.app" \
            https://usemagpie.ai/install.sh sh
    else
        _ensure_self_managed magpie \
            "$HOME/.local/bin/magpie" \
            "$HOME/.local/bin" \
            https://usemagpie.ai/install.sh sh
    fi
}

_prune_dangling_stow_links() {
    # stow cannot unstow a symlink whose target no longer exists (the file was
    # deleted from its package), and --restow leaves it in place. So deleting a
    # dotfile strands a dangling link in $HOME, which can break whatever reads
    # it — a dangling plugin symlink breaks lazy.nvim on every nvim start.
    # A symlink whose missing target sits inside $DOTFILES is stale by
    # definition, so removing it is safe and idempotent; the restow that follows
    # recreates live links.
    # Stow targets beyond ~/.config: deleting a file from base/pi or base/skills
    # strands its link in ~/.pi or ~/.agents (--restow keeps it), which is what the
    # wrap-up skill-to-prompt move did. Depth 0 is recursive; ~/.pi and ~/.pi/agent
    # are walked at depth 1 only, plus the four stowed agent subdirs, because
    # install/, sessions/ and cache/ are runtime state and a recursive find over
    # them takes minutes.
    local roots=("$HOME/.config:0" "$HOME/bin:0" "$HOME/.local/bin:0" "$HOME/.ssh:0"
                 "$HOME/.agents:0" "$HOME/.hypa-pi:0"
                 "$HOME/.pi/agent/skills:0" "$HOME/.pi/agent/prompts:0"
                 "$HOME/.pi/agent/agents:0" "$HOME/.pi/agent/extensions:0"
                 "$HOME/.pi:1" "$HOME/.pi/agent:1")
    local entry root depth l t dir removed=0
    for entry in "${roots[@]}"; do
        root="${entry%:*}"
        depth="${entry##*:}"
        [[ -d "$root" ]] || continue
        while IFS= read -r l; do
            # Portable dangling test. `find -xtype l` would be the natural way,
            # but macOS find does not implement -xtype ("unknown primary"), and
            # with stderr discarded that silently matches nothing.
            [[ -L "$l" && ! -e "$l" ]] || continue
            t="$(readlink "$l")" || continue
            # Resolve lexically: the target's parent directory may be gone too
            # (a deleted directory, not just a file), so `cd` into it would fail
            # before the comparison and strand the link. readlink -f is likewise
            # unreliable for dangling links on macOS; normpath needs no target.
            dir="$(cd "$(dirname "$l")" 2>/dev/null && pwd)" || continue
            dir="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(sys.argv[1], sys.argv[2])))' "$dir" "$t" 2>/dev/null)" || continue
            case "$dir" in
                "$DOTFILES"/*)
                    warn "removing dangling stow link: ~/${l#"$HOME"/}  (→ $t)"
                    rm -f "$l"
                    removed=$((removed + 1))
                    ;;
            esac
        done < <(if [[ $depth == 1 ]]; then
                     find "$root" -maxdepth 1 -type l 2>/dev/null
                 else
                     find "$root" -type l 2>/dev/null
                 fi)
    done
    [[ $removed -gt 0 ]] && log "pruned $removed dangling stow link(s)"
    return 0
}

_ensure_ccsn_config() {
    # cc-safety-net opens its user policy with O_NOFOLLOW, so a stow SYMLINK makes
    # the entire user scope inert: `ccsn doctor` reports "Unable to access user
    # policy filesystem safely", `Effective rules: (none)`, and every rulebook the
    # rule config names never loads. Measured 2026-12 as a controlled pair — the
    # same bytes as a real file read Configured, as a symlink Invalid — so this is
    # not a guess about the 0700 log dir or the compile cache.
    #
    # base/cc-safety-net is therefore tracked SOURCE only: it is not a stow package
    # (see its .stow-local-ignore), and this writes real copies, the same pattern as
    # gpg-agent.conf. The vendored rulebooks ride along, so a fresh host needs no
    # network and `ccsn rule add` is not a bootstrap step. Idempotent: rewrites only
    # a symlink or a byte that differs from the tracked source, which is also the
    # drift signal check.sh asserts.
    local src="$DOTFILES/base/cc-safety-net/.cc-safety-net"
    local dst="$HOME/.cc-safety-net"
    [[ -d "$src" ]] || return 0
    # A symlink at the ROOT is the same trap one level up, and the worst one: a folded
    # `~/.cc-safety-net -> repo` link makes mkdir and cmp succeed through it, so the
    # copies below would land in the tracked tree and the live scope would still be a
    # symlink. Remove it before anything writes.
    if [[ -L "$dst" ]]; then
        rm -f "$dst"
        log "replaced ~/.cc-safety-net (was a symlink into the repo)"
    fi
    mkdir -p "$dst"
    # The same trap one level down: an older `stow cc-safety-net` without --no-folding
    # leaves ~/.cc-safety-net/rules as a symlink into the repo, and `mkdir -p` succeeds
    # through it, so the copies below would land in the tracked tree. Sweep every
    # symlink in the tree first; logs/ and compile-cache/ are ccsn's own runtime state.
    local link
    while IFS= read -r -d '' link; do
        rm -f "$link"
        log "removed symlink under ~/.cc-safety-net: $link"
    done < <(find "$dst" -type l -not -path '*/logs/*' -not -path '*/compile-cache/*' -print0 2>/dev/null)
    local rel
    while IFS= read -r -d '' rel; do
        rel="${rel#"$src"/}"
        mkdir -p "$dst/$(dirname "$rel")"
        if ! cmp -s "$src/$rel" "$dst/$rel" 2>/dev/null; then
            # Swap; don't rm then cp. A failed copy then leaves the previous config in
            # place instead of no config at all, which would take L3 dark.
            cp "$src/$rel" "$dst/$rel.tmp" && mv -f "$dst/$rel.tmp" "$dst/$rel"
            log "wrote ~/.cc-safety-net/$rel (restored from base/cc-safety-net)"
        fi
    done < <(find "$src" -type f -print0)
}

stow_dir() {
    # stow_dir <package-parent-dir> [explicit packages...]
    # Auto-discovers top-level packages if none given. No-ops if dir missing.
    # Before stowing, removes any plain (non-symlink) files in $HOME that
    # conflict with the stow package — these are typically fisher-managed files
    # from a previous fish install that are now tracked in dotfiles.  They will
    # be regenerated by ensure_fisher after stow owns the symlinks.
    local parent="$1"; shift
    [[ -d "$parent" ]] || return 0

    local pkgs=("$@")
    if [[ ${#pkgs[@]} -eq 0 ]]; then
        local d
        while IFS= read -r -d '' d; do
            pkgs+=("$(basename "$d")")
        done < <(find "$parent" -maxdepth 1 -mindepth 1 -type d -print0)
    fi
    [[ ${#pkgs[@]} -eq 0 ]] && return 0

    log "stow $parent -> ~ (${pkgs[*]})"

    # Dry-run: detect and remove blocking targets before the real stow.
    #
    # Two kinds handled:
    #   1. Plain (non-symlink) files — "existing target is neither a link nor a directory"
    #      Typically fisher-managed files from a previous fish install that are now
    #      tracked in dotfiles.  They will be regenerated by ensure_fisher after stow
    #      owns the symlinks.
    #   2. Unowned directory symlinks — "existing target is not owned by stow"
    #      Arise when a directory was previously "folded" (whole-dir symlinked) by a
    #      different stow package (e.g. hosts/mbpm3/alacritty owned ~/.config/alacritty
    #      before base/alacritty was introduced, or during asdf→mise migration where
    #      the old stow state pre-dates --no-folding).  stow --restow refuses to touch
    #      them; we remove the symlink so stow can recreate it with per-file links.
    local _dry_out
    _dry_out=$(stow -n --no-folding -d "$parent" -t "$HOME" "${pkgs[@]}" 2>&1 || true)

    # Which stow versions reach this branch:
    #   stow < 2.4.1 (Debian apt ships 2.3.1) — YES. Its wording is
    #     "existing target is neither a link nor a directory: <target>".
    #   stow >= 2.4.1 — NO. It words the same conflict "cannot stow ... over
    #     existing target ...", which preflight (_sim_stow) treats as fatal and
    #     aborts on before stow_dir ever runs. Both wordings are still parsed
    #     below because older stow keeps this branch live.
    local _plain
    _plain=$(printf '%s\n' "$_dry_out" \
        | grep -oE '(existing target is neither a link nor a directory: |cannot stow .+ over existing target ).+' \
        | sed -E 's/(existing target is neither a link nor a directory: |cannot stow .+ over existing target )//' \
        | sed 's/ since neither a link nor a directory.*//' || true)
    if [[ -n "$_plain" ]]; then
        while IFS= read -r rel; do
            [[ -z "$rel" ]] && continue
            local target="$HOME/$rel"
            if [[ -f "$target" && ! -L "$target" ]]; then
                warn "removing conflicting plain file: ~/$rel"
                rm -f "$target"
            fi
        done <<< "$_plain"
    fi

    local _unowned
    _unowned=$(printf '%s\n' "$_dry_out" \
        | grep -oE 'existing target is not owned by stow: .+' \
        | sed 's/existing target is not owned by stow: //' || true)
    if [[ -n "$_unowned" ]]; then
        while IFS= read -r rel; do
            [[ -z "$rel" ]] && continue
            local target="$HOME/$rel"
            if [[ -L "$target" ]]; then
                warn "removing unowned dir symlink: ~/$rel  (was → $(readlink "$target"))"
                rm -f "$target"
            fi
        done <<< "$_unowned"
    fi

    # Suppress the known stow BUG about absolute/relative mismatch — triggered
    # by WSL cross-filesystem symlinks (e.g. ~/Downloads -> /mnt/c/...) that
    # stow cannot own. Stow still completes correctly; the message is noise.
    stow --restow --no-folding -d "$parent" -t "$HOME" "${pkgs[@]}" \
        2> >(grep -v 'BUG in find_stowed_path' >&2)
}

load_macos_launch_agents() {
    local uid; uid="$(id -u)"
    shopt -s nullglob
    local plist
    for plist in "$HOME/Library/LaunchAgents/"*.plist; do
        # Only reload agents owned by this dotfiles repo. Homebrew-managed
        # agents (e.g., homebrew.mxcl.colima) and other third-party plists
        # are installed and controlled by their own tooling; bootstrapping
        # them here can fail if the service is mid-start or exits quickly,
        # which aborts the whole bootstrap.
        local resolved
        resolved=$(realpath "$plist" 2>/dev/null) || resolved=""
        if [[ -z "$resolved" ]] || [[ "$resolved" != "$DOTFILES"/* ]]; then
            log "skipping launch agent not owned by dotfiles: $(basename "$plist")"
            continue
        fi

        # Extract the service label from the plist so we can check if it is
        # already loaded before stopping and restarting it.
        local label
        label=$(python3 -c "
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    pl = plistlib.load(f)
print(pl.get('Label', ''))
" "$plist" 2>/dev/null)
        if [[ -z "$label" ]]; then
            warn "could not read Label from $(basename "$plist") — skipping"
            continue
        fi
        if launchctl print "gui/$uid/$label" >/dev/null 2>&1; then
            log "reloading launch agent: $label"
            launchctl bootout "gui/$uid/$label" >/dev/null 2>&1 || true
            launchctl bootstrap "gui/$uid" "$plist" || warn "launchctl bootstrap failed for $label"
        else
            log "loading launch agent: $label"
            launchctl bootstrap "gui/$uid" "$plist" || warn "launchctl bootstrap failed for $label"
        fi
    done
    shopt -u nullglob
}

ensure_macos_gpg() {
    # gpg-agent does NOT expand ~ in pinentry-program, so gpg-agent.conf
    # must be written with $HOME expanded at install time — same pattern as
    # the WSL pinentry in _ensure_wsl_gpg.  pinentry-ide.sh is stowed (static,
    # no $HOME in it); only the conf is generated here.
    mkdir -p "$HOME/.gnupg"
    chmod 700 "$HOME/.gnupg"
    [ -L "$HOME/.gnupg/gpg-agent.conf" ] && rm -f "$HOME/.gnupg/gpg-agent.conf"
    log "writing ~/.gnupg/gpg-agent.conf (pinentry-ide, \$HOME expanded)"
    cat > "$HOME/.gnupg/gpg-agent.conf" << EOF
# gpg-agent.conf — macOS  (written by bootstrap.sh; \$HOME expanded at install time)
#
# pinentry-ide.sh dispatches to PyCharm's IDE pinentry when invoked from
# the JetBrains VCS tooling (PINENTRY_USER_DATA=IJ_PINENTRY*); otherwise
# falls through to Homebrew's pinentry-mac for a normal GUI prompt.
pinentry-program $HOME/.gnupg/pinentry-ide.sh
default-cache-ttl 28800
max-cache-ttl 86400
EOF
    chmod +x "$HOME/.gnupg/pinentry-ide.sh" 2>/dev/null || true
    gpg-connect-agent reloadagent /bye >/dev/null 2>&1 || true
}

_stow_preflight() {
    # Dry-run every stow operation against $HOME to surface conflicts before
    # any real change is made. Any conflict aborts here: _ensure_paseo_config has
    # already moved a live paseo plain file aside, and the rest are reviewed and
    # removed rather than silently replaced. Both stow wordings count — 2.3.1
    # says "existing target is neither a link nor a directory", newer releases
    # say "cannot stow ... over existing target".
    local conflicts=0

    _sim_stow() {
        local parent="$1"; shift
        [[ -d "$parent" ]] || return 0
        local pkgs=("$@")
        if [[ ${#pkgs[@]} -eq 0 ]]; then
            local d
            while IFS= read -r -d '' d; do
                pkgs+=("$(basename "$d")")
            done < <(find "$parent" -maxdepth 1 -mindepth 1 -type d -print0)
        fi
        [[ ${#pkgs[@]} -eq 0 ]] && return 0
        local out
        out=$(stow -n --no-folding -d "$parent" -t "$HOME" "${pkgs[@]}" 2>&1 || true)
        local fatal
        fatal=$(echo "$out" | grep -E 'cannot stow|existing target is (not a symlink|neither a link nor a directory)' || true)
        if [[ -n "$fatal" ]]; then
            echo "$fatal" >&2
            conflicts=$((conflicts + 1))
        fi
    }

    # Phase 1a guarantees git-crypt is unlocked (or we aborted), so ssh is
    # always safe to preflight here.
    _sim_stow "$DOTFILES/base" git nvim ssh fish pi tmux alacritty mise sesh tokentelemetry skills paseo

    case "$platform" in
        macos) _sim_stow "$DOTFILES/os/macos" ;;
        linux) _sim_stow "$DOTFILES/os/linux" ;;
        wsl)
            _sim_stow "$DOTFILES/os/wsl" git gnupg alacritty paseo
            _sim_stow "$DOTFILES/os/linux" paseo
            ;;
    esac

    [[ -d "$DOTFILES/hosts/$host" ]] && _sim_stow "$DOTFILES/hosts/$host"

    unset -f _sim_stow

    if [[ $conflicts -gt 0 ]]; then
        err "stow conflicts detected (see above).\n  Back up or remove the conflicting files, then re-run bootstrap.sh."
    fi
}

_repo_is_locked() {
    # Detect whether git-crypt has not yet been unlocked on this clone.
    # Encrypted blobs start with a 10-byte magic header: \x00GITCRYPT\x00
    local sentinel="$DOTFILES/secrets/env.fish"
    [[ -f "$sentinel" ]] || return 1  # no secrets file — assume unlocked
    python3 -c "
import sys
with open(sys.argv[1], 'rb') as f:
    sys.exit(0 if f.read(10) == b'\x00GITCRYPT\x00' else 1)
" "$sentinel" 2>/dev/null
}

# ── git-crypt filters that survive a linked worktree ─────────────────────────
# git-crypt resolves its key at <git-dir>/git-crypt/keys, and a linked worktree's
# git dir (.git/worktrees/<n>) has none — so the worktree's own checkout dies at
# the smudge filter and `git worktree add` exits 128. base/git/bin/git-crypt-filter
# redirects the filter to the main repo's key through commondir; point BOTH
# directions at it (smudge-only lets the add succeed and then breaks `git status`
# in the new tree). Idempotent and UNCONDITIONAL: a clone unlocked in an earlier
# run skips 1a's unlock entirely and is exactly the one that needs repairing,
# since a bare `git-crypt unlock` writes the plain "git-crypt" values back.
# Primary wiring for every OTHER repo is the ~/bin/git-crypt PATH wrapper
# (base/git/bin/git-crypt): it rewires whichever repo it is init'ed/unlocked in,
# so dotfiles carries no repo list. This function stays as the repair path for
# THIS clone unlocked by a process whose PATH skipped ~/bin (e.g. a daemon), and
# for a clone unlocked before the wrapper existed.
_ensure_worktree_git_crypt_filters() {
    local gd shim
    # --git-common-dir, not --absolute-git-dir: DOTFILES could itself be a linked
    # worktree, and the key lives in the main repo's git dir.
    gd="$(git -C "$DOTFILES" rev-parse --git-common-dir 2>/dev/null)" || return 0
    [[ -d "$gd/git-crypt/keys" ]] || return 0   # not a git-crypt repo — nothing to wire
    shim="$DOTFILES/base/git/bin/git-crypt-filter"
    if [[ ! -x "$shim" ]]; then
        warn "$shim missing or not executable — worktrees will fail at the smudge filter"
        return 0
    fi
    # Quoted inside the value the way git-crypt configures it itself, so a
    # $DOTFILES path containing a space still runs (git passes the value to sh -c).
    git -C "$DOTFILES" config --local filter.git-crypt.smudge "\"$shim\" smudge" \
        && git -C "$DOTFILES" config --local filter.git-crypt.clean "\"$shim\" clean" \
        || { warn "could not wire the git-crypt worktree filters"; return 0; }
    log "git-crypt filters: linked worktrees decrypt (via commondir)"
}

# ═══════════════════════════════════════════════════════════════════════════════
# MAIN
# ═══════════════════════════════════════════════════════════════════════════════

main() {
    [[ -d "$DOTFILES" ]] || err "dotfiles not at $DOTFILES (override with DOTFILES=...)"

    local platform host
    platform="$(detect_platform)"
    host="$(normalize_hostname)"
    log "platform=$platform host=$host"

    # ═══════════════════════════════════════════════════════════════════════
    # PHASE 1: PRIVILEGED GATE — all interactive steps frontloaded (fail fast)
    # ═══════════════════════════════════════════════════════════════════════

    # 1a. git-crypt unlock
    if _repo_is_locked; then
        local key
        if key="$(_resolve_gitcrypt_key "$@")" && [[ -n "$key" ]]; then
            log "unlocking git-crypt with key: $key"
            git-crypt unlock "$key" || err "git-crypt unlock failed"
            if _repo_is_locked; then
                err "git-crypt still locked after unlock attempt — wrong key?"
            fi
            log "git-crypt unlocked"
        else
            err "git-crypt is locked and no key provided.\n\n  Provide the key via one of:\n    DOTFILES_KEY=/path/to/key ./bootstrap.sh\n    ./bootstrap.sh /path/to/key\n    (interactive) enter path at the prompt\n\n  See README for git-crypt setup instructions."
        fi
    fi

    # 1a-b. Make git-crypt's filters worktree-safe (idempotent; also repairs a
    # clone that was unlocked before the shim existed).
    _ensure_worktree_git_crypt_filters

    # 1b. Platform-specific privileged phase
    case "$platform" in
        macos)
            # macOS: Xcode CLT is the only interactive blocker (GUI dialog).
            # Everything else (brew, stow, git-crypt) is non-interactive.
            if ! xcode-select -p >/dev/null 2>&1; then
                log "Xcode Command Line Tools required — starting install (GUI dialog)"
                xcode-select --install || true
                err "Rerun bootstrap.sh after Xcode Command Line Tools installation completes."
            fi
            # Brew + stow + git-crypt are non-interactive; install them now.
            _install_system_packages "$platform"
            ;;
        linux|wsl)
            if ensure_sudo; then
                # Single batched install: stow, git-crypt, fish, and all system tools
                # that mise cannot provide.
                _install_system_packages "$platform"
                # WSL: install /etc/wsl.conf (moved here from up.sh so up.sh runs
                # root-free, and so wsl.conf is in place before the rest of bootstrap).
                if [[ "$platform" == "wsl" ]]; then
                    _ensure_wsl_conf
                fi
            else
                _PRIV_SKIPPED+=("system packages (apt/dnf/pacman), third-party apt repos, docker group")
                if [[ "$platform" == "wsl" ]]; then
                    _PRIV_SKIPPED+=("/etc/wsl.conf")
                fi
                # Without stow nothing in phase 2 can converge — stop clearly.
                command -v stow >/dev/null 2>&1 \
                    || err "stow is not installed and sudo was skipped — run 'sudo -v' in a terminal, then ./bootstrap.sh"
            fi
            ;;
    esac

    # ═══════════════════════════════════════════════════════════════════════
    # PHASE 2: NON-INTERACTIVE — zero sudo, zero prompts
    # ═══════════════════════════════════════════════════════════════════════

    # 2a. Pre-flight stow conflict check
    # A hand-installed Paseo writes ~/.paseo/config.json on first launch, and this
    # preflight counts that plain file as FATAL — so the backup has to run before
    # it, not before the stow. stow_dir's own plain-file handling never gets the
    # chance, because the run has already aborted.
    _ensure_paseo_config
    _ensure_greentile_dir
    _stow_preflight

    # 2a-bis. Clear dangling links left by dotfiles deleted since the last run
    # (stow cannot unstow them), so the restow below can recreate live links.
    _prune_dangling_stow_links

    # 2a-ter. Install the repo's git hooks. Pointing core.hooksPath at the tracked
    # .githooks/ means every clone gets the leak guard with no `pre-commit
    # install` step. The guard has to be local: CI checks out a LOCKED clone, so
    # it cannot decrypt secrets/leak-patterns and cannot run the identifier scan.
    if [[ -d "$DOTFILES/.githooks" ]]; then
        git -C "$DOTFILES" config core.hooksPath .githooks
        log "git hooks: core.hooksPath -> .githooks"
    fi

    # 2b. Stow configs
    # git-crypt was unlocked in phase 1a (or we aborted), so ssh is always
    # safe to stow here.
    log "stowing base configs"
    stow_dir "$DOTFILES/base" git nvim ssh fish pi tmux alacritty mise sesh tokentelemetry claude worktrunk nono skills paseo

    # gnupg is stowed per-OS, not from base: macOS uses pinentry-ide,
    # Linux/WSL use pinentry-tty. Both sources target the same file
    # (gpg-agent.conf) so base/gnupg would cause a stow conflict.
    case "$platform" in
        macos) stow_dir "$DOTFILES/os/macos" ;;
        linux) stow_dir "$DOTFILES/os/linux" ;;
        wsl)
            # Explicit package list: os/wsl/windows/ is not a stow package.
            # gnupg: WSL-specific config pointing to pinentry-wsl.sh.
            # alacritty: WSL platform variant (wsl.exe shell); up.sh copies it
            #            to Windows. Stowing keeps the WSL-side tree complete
            #            and matches the os/linux layout on native Linux.
            # paseo: os/linux/paseo is the systemd unit only; the loopback
            #        daemon config lives in os/wsl/paseo (the Windows app needs
            #        127.0.0.1:6768 via WSL2 localhost forwarding).
            stow_dir "$DOTFILES/os/wsl" git gnupg alacritty paseo
            stow_dir "$DOTFILES/os/linux" paseo
            ;;
    esac

    if [[ -d "$DOTFILES/hosts/$host" ]]; then
        stow_dir "$DOTFILES/hosts/$host"
    else
        warn "no host-specific configs for '$host' (expected $DOTFILES/hosts/$host)"
    fi

    # 2b-ter. L3's user policy must be REAL files, not stow links: cc-safety-net
    # opens it with O_NOFOLLOW and silently drops the whole user scope otherwise.
    _ensure_ccsn_config

    # 2b-bis. pi settings: the live file must be host-local. This is a FALLBACK,
    # not the main path: stow -R already drops a dangling legacy link (the commit
    # that lands this renames the tracked file, so the link dangles), and the apply
    # step below then rebuilds the live file from the template. It still matters
    # when a live link survived the restow — converting it here keeps every later
    # write out of the repo, which is the whole point of the split.
    migrate_pi_settings_desync

    # 2c. Per-platform post-stow setup
    if [[ "$platform" == "macos" ]]; then
        load_macos_launch_agents
        ensure_macos_gpg
    fi

    # WSL: write gpg-agent.conf with $HOME expanded (moved out of up.sh so
    # the privileged gate owns all gpg-agent config).
    if [[ "$platform" == "wsl" ]]; then
        _ensure_wsl_gpg
    fi
    # Linux native: gpg-agent.conf is stowed statically from os/linux/gnupg
    # (pinentry-tty path is absolute: /usr/bin/pinentry-tty).

    # 2d. Install tools after configs are stowed so first-launch config is ready.
    # System tools were already installed in phase 1b.
    case "$platform" in
        linux|wsl)
            ensure_fisher
            ensure_mise
            ensure_pi
            ensure_claude
            ensure_magpie
            ensure_paseo_desktop_linux
            ensure_flatpak_apps
            ensure_vscodium_extensions
            ensure_tmux_plugins
            ;;
        macos)
            migrate_flameshot_tap_cask
            ensure_homebrew_bundle
            migrate_app_trim
            ensure_flameshot_quarantine
            ensure_meeting_reminder
            ensure_vscodium_extensions
            ensure_fisher
            ensure_mise
            ensure_pi
            ensure_claude
            ensure_magpie
            ensure_tmux_plugins
            ;;
    esac

    # 2d-bis. Re-sync the host-local pi settings from the tracked template — runs
    # on every platform, after ensure_pi in both branches above. pi-bolt is the
    # default `pi` binary and shares ~/.pi/agent, so it needs no separate store:
    # ensure_bolt only converges "installed", and ensure_variant_default only the
    # never-recorded variant choice.
    ensure_bolt
    ensure_variant_default
    apply_pi_settings
    apply_magpie
    ensure_magpie_autostart
    apply_greentile_bindings
    apply_tablet_settings
    apply_flameshot_bindings
    ensure_flameshot_autostart
    ensure_paseo_daemon

    if [[ "$platform" == "linux" ]]; then
        ensure_nerd_font
    fi

    # ═══════════════════════════════════════════════════════════════════════
    # PHASE 3: WINDOWS-SIDE SETUP — WSL only, root-free
    # ═══════════════════════════════════════════════════════════════════════
    if [[ "$platform" == "wsl" ]]; then
        log "running Windows-side setup (up.sh)"
        bash "$DOTFILES/os/wsl/up.sh"
    fi

    # ═══════════════════════════════════════════════════════════════════════
    # PHASE 4: FINAL REPORT
    # ═══════════════════════════════════════════════════════════════════════
    if ! _report_privileged_skips; then
        log "bootstrap incomplete — non-privileged phases finished (see skipped steps above)"
        exit 1
    fi
    log "bootstrap complete"
    log "next steps:"
    log "  1. Start a new shell (or: exec fish) to pick up Fish config"
    if [[ "$platform" == "wsl" ]]; then
        log "  2. Check the winget report above — install failures are listed"
        log "  3. Import GPG/SSH keys if not yet on this machine"
    fi
    if [[ "$platform" == "linux" ]]; then
        log "  2. Import GPG/SSH keys if not yet on this machine"
    fi
}

main "$@"
