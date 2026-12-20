#!/usr/bin/env bash
# os/wsl/up.sh — push dotfiles configs to the Windows side of any WSL2 machine.
# Called automatically by bootstrap.sh on WSL. Safe to re-run.
#
# Generic content lives under os/wsl/windows/.
# Host-specific overrides are read from hosts/<hostname>/ where they exist.

set -euo pipefail

DOTFILES="${DOTFILES:-$HOME/dotfiles}"
HOST="$(hostname -s | tr '[:upper:]' '[:lower:]')"
WINDOWS_SRC="$DOTFILES/os/wsl/windows"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m==>\033[0m %s\n' "$*" >&2; }
_c()   { [[ -t 1 ]] && printf '%b' "$1" || true; }
GRN='\033[0;32m'; YLW='\033[0;33m'; RED='\033[0;31m'; RST='\033[0m'

# ── Require Windows interop ───────────────────────────────────────────────────
if ! command -v cmd.exe >/dev/null 2>&1; then
    warn "cmd.exe not available — skipping Windows-side setup"
    warn "(WSL interop disabled or running outside WSL?)"
    exit 0
fi

# Resolve Windows user paths via cmd.exe (avoids dependency on wslu/wslvar)
WIN_HOME=$(wslpath "$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')")
WIN_APPDATA=$(wslpath "$(cmd.exe /c 'echo %APPDATA%' 2>/dev/null | tr -d '\r')")
WIN_LOCALAPPDATA=$(wslpath "$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r')")

# ── Windows apps (winget) ────────────────────────────────────────────────────
WINGET_LIST="$WINDOWS_SRC/winget.txt"
if [[ -f "$WINGET_LIST" ]] && command -v winget.exe >/dev/null 2>&1; then
    log "installing Windows apps via winget"

    # Probe for --disable-interactivity (added in winget 1.8+).
    # Falls back gracefully on older winget versions.
    winget_extra_flags=""
    if winget.exe --version >/dev/null 2>&1; then
        winget_ver=$(winget.exe --version 2>/dev/null | tr -d '\r')
        IFS='.' read -r major minor _ <<< "${winget_ver#v}"
        if [[ "${major:-0}" -gt 1 ]] || [[ "${major:-0}" -eq 1 && "${minor:-0}" -ge 8 ]]; then
            winget_extra_flags="--disable-interactivity"
        fi
    fi

    installed=() failed=() notfound=()
    while IFS= read -r pkg_id; do
        [[ -z "$pkg_id" || "$pkg_id" =~ ^# ]] && continue
        rc=0
        out=$(winget.exe install --id "$pkg_id" \
            --accept-source-agreements --accept-package-agreements \
            $winget_extra_flags 2>&1) || rc=$?
        if [[ $rc -eq 0 ]]; then
            installed+=("$pkg_id")
        elif grep -qi 'already installed' <<<"$out"; then
            installed+=("$pkg_id")
        elif grep -qiE 'no applicable|not found|no package found' <<<"$out"; then
            notfound+=("$pkg_id")
        else
            failed+=("$pkg_id")
        fi
    done < <(grep -v '^#' "$WINGET_LIST" | grep -v '^$')

    # Summary report
    count_ok=${#installed[@]} count_fail=${#failed[@]} count_nf=${#notfound[@]}
    log "winget: $count_ok installed, $count_fail failed, $count_nf not found"
    for pkg in "${installed[@]}"; do
        printf '  %b✓%b %s\n' "$(_c "$GRN")" "$(_c "$RST")" "$pkg"
    done
    for pkg in "${failed[@]}"; do
        printf '  %b⚠%b %s (install failed)\n' "$(_c "$YLW")" "$(_c "$RST")" "$pkg"
    done
    for pkg in "${notfound[@]}"; do
        printf '  %b✗%b %s (not found in winget)\n' "$(_c "$RED")" "$(_c "$RST")" "$pkg"
    done
else
    warn "winget.exe not found or winget.txt missing — skipping Windows app installation"
fi

# ── ZapFast (Windows app with no winget manifest) ─────────────────────────────
# microsoft/winget-pkgs carries no ZapFast manifest (crmne/zapfast#486 was closed
# without one), so the MSI comes straight from the author's GitHub release:
# pinned version + sha256 verified before install, per-user package (no admin,
# no UAC), and a sentinel on the installed binary so re-runs are no-ops.
# ZapFast's MSI package updates itself — 0.20.0 moved Windows installs onto it —
# so this pin only seeds the FIRST install and may stay stale; a pre-0.20
# install is seeded once because it cannot update itself. "FastsApp" is the
# name used before 0.13.0. A portable zip outside %LOCALAPPDATA%\Programs is
# invisible to the sentinel — worst case the MSI lands beside it, once.
PS_ZAPFAST=$(mktemp --suffix=.ps1)
cat > "$PS_ZAPFAST" << 'EOF'
$ErrorActionPreference = 'Stop'

$version = '0.21.1'

# The installed binary is the truth; the uninstall entry only says where to
# look (a key can outlive the files it describes).
$roots = @(
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
$entry = Get-ItemProperty $roots -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -match 'ZapFast|FastsApp' } |
    Select-Object -First 1
$candidates = @("$env:LOCALAPPDATA\Programs\ZapFast\zapfast.exe")
if ($entry -and $entry.InstallLocation) {
    $candidates += (Join-Path $entry.InstallLocation 'zapfast.exe')
}
$exe = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($exe) {
    # Skip only an install that can update itself; anything older falls through
    # and gets the MSI package seeded over it.
    $installed = $null
    $m = [regex]::Match([string]$entry.DisplayVersion, '\d+(\.\d+){1,3}')
    if ($m.Success) { $installed = [version]$m.Value }
    if ($installed -and $installed -ge [version]'0.20.0') {
        Write-Host "==> ZapFast $($entry.DisplayVersion) already installed ($exe) - skipping"
        exit 0
    }
    Write-Host "==> ZapFast at $exe predates the self-updating package - seeding $version"
}

switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { $arch = 'x86_64';  $sha = '20BC852A8B8EC6666BC46F497F1129031638B8217429709A209622DEF2229374' }
    'ARM64' { $arch = 'aarch64'; $sha = 'D8E327D6F5B2861D2E83D9AD4F819F37D09A8604EFB405A049C8BC4DE3053CFE' }
    default {
        Write-Host "==> unsupported architecture '$env:PROCESSOR_ARCHITECTURE' - install ZapFast by hand"
        exit 1
    }
}

$file = "zapfast-v$version-$arch-pc-windows-msvc.msi"
$url = "https://github.com/crmne/zapfast/releases/download/v$version/$file"
$msi = Join-Path $env:TEMP $file

Write-Host "==> Downloading ZapFast $version ($arch)"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try {
    Invoke-WebRequest $url -OutFile $msi -UseBasicParsing
} catch {
    Write-Host "==> download failed: $($_.Exception.Message)"
    Remove-Item $msi -Force -ErrorAction SilentlyContinue
    exit 1
}

$actual = (Get-FileHash $msi -Algorithm SHA256).Hash
if ($actual -ne $sha) {
    Write-Host "==> sha256 mismatch for $file (expected $sha, got $actual) - not installing"
    Remove-Item $msi -Force -ErrorAction SilentlyContinue
    exit 1
}

Write-Host "==> Installing ZapFast $version"
$p = Start-Process msiexec.exe -ArgumentList '/i', "`"$msi`"", '/qn' -Wait -PassThru -NoNewWindow
Remove-Item $msi -Force -ErrorAction SilentlyContinue
# 3010/1641 mean "installed, reboot to finish" — success, not failure.
if ($p.ExitCode -notin 0, 3010, 1641) {
    Write-Host "==> msiexec failed with exit code $($p.ExitCode)"
    exit 1
}
Write-Host "==> ZapFast $version installed - it updates itself from here"
EOF

log "installing ZapFast on Windows (no winget package — pinned, sha256-verified MSI)"
powershell.exe -NoProfile -ExecutionPolicy Bypass \
    -File "$(wslpath -w "$PS_ZAPFAST")" 2>&1 || \
    warn "ZapFast install failed — install manually from https://zapfast.rocks/download/"
rm -f "$PS_ZAPFAST"

# ── .wslconfig (host-specific hardware tuning) ────────────────────────────────
WSLCONFIG="$DOTFILES/hosts/$HOST/.wslconfig"
if [[ -f "$WSLCONFIG" ]]; then
    if ! diff -q "$WSLCONFIG" "$WIN_HOME/.wslconfig" >/dev/null 2>&1; then
        log "installing .wslconfig → $WIN_HOME/.wslconfig"
        cp -f "$WSLCONFIG" "$WIN_HOME/.wslconfig"
        warn ".wslconfig changed — restart WSL to apply: wsl.exe --shutdown"
    else
        log ".wslconfig unchanged"
    fi
else
    warn "no .wslconfig for host '$HOST' (expected hosts/$HOST/.wslconfig) — skipping"
fi

# ── Alacritty ─────────────────────────────────────────────────────────────────
# base.toml is shared; the platform config (os/wsl/alacritty) imports it and
# adds the WSL shell + hint bindings. A host config, when present, wins over
# the platform default (e.g. font size per display).
ALACRITTY_WIN="$WIN_APPDATA/Alacritty"
ALACRITTY_BASE="$DOTFILES/base/alacritty/.config/alacritty/base.toml"
ALACRITTY_PLATFORM="$DOTFILES/os/wsl/alacritty/.config/alacritty/alacritty.toml"
ALACRITTY_HOST="$DOTFILES/hosts/$HOST/alacritty/.config/alacritty/alacritty.toml"

if [[ -f "$ALACRITTY_BASE" ]]; then
    mkdir -p "$ALACRITTY_WIN"
    if [[ -f "$ALACRITTY_HOST" ]]; then
        log "installing Alacritty config (base + $HOST override)"
        cp -f "$ALACRITTY_BASE" "$ALACRITTY_WIN/base.toml"
        cp -f "$ALACRITTY_HOST" "$ALACRITTY_WIN/alacritty.toml"
    elif [[ -f "$ALACRITTY_PLATFORM" ]]; then
        log "installing Alacritty config (base + WSL platform default)"
        cp -f "$ALACRITTY_BASE" "$ALACRITTY_WIN/base.toml"
        cp -f "$ALACRITTY_PLATFORM" "$ALACRITTY_WIN/alacritty.toml"
    else
        log "installing Alacritty config (base only)"
        cp -f "$ALACRITTY_BASE" "$ALACRITTY_WIN/alacritty.toml"
    fi
fi

# ── Komorebi (Windows tiling WM) ──────────────────────────────────────────────
# Shared default config lives in os/wsl/windows/komorebi/.
# Host-specific overrides go in hosts/<hostname>/komorebi/.
KOMOREBI_SRC="$WINDOWS_SRC/komorebi"
KOMOREBI_WIN="$WIN_HOME/.config/komorebi"
KOMOREBI_HOST="$DOTFILES/hosts/$HOST/komorebi/.config/komorebi/config.json"

if [[ -f "$KOMOREBI_SRC/config.json" ]] || [[ -f "$KOMOREBI_HOST" ]]; then
    mkdir -p "$KOMOREBI_WIN"
    if [[ -f "$KOMOREBI_HOST" ]]; then
        log "installing komorebi config ($HOST override)"
        cp -f "$KOMOREBI_HOST" "$KOMOREBI_WIN/config.json"
    else
        log "installing komorebi config (default)"
        cp -f "$KOMOREBI_SRC/config.json" "$KOMOREBI_WIN/config.json"
    fi
    log "komorebi config installed to $KOMOREBI_WIN/config.json"

    # Install whkdrc (hotkey bindings) to whkd's default search path:
    # %USERPROFILE%\.config\whkdrc (NOT under \komorebi\ — whkd won't find it
    # there without WHKD_CONFIG_HOME set).
    WHKD_WIN_DIR="$WIN_HOME/.config"
    KOMOREBI_WHKD_SRC="$KOMOREBI_SRC/whkdrc"
    KOMOREBI_WHKD_HOST="$DOTFILES/hosts/$HOST/komorebi/.config/komorebi/whkdrc"
    mkdir -p "$WHKD_WIN_DIR"
    if [[ -f "$KOMOREBI_WHKD_HOST" ]]; then
        log "installing whkdrc → $WHKD_WIN_DIR/whkdrc ($HOST override)"
        cp -f "$KOMOREBI_WHKD_HOST" "$WHKD_WIN_DIR/whkdrc"
    elif [[ -f "$KOMOREBI_WHKD_SRC" ]]; then
        log "installing whkdrc → $WHKD_WIN_DIR/whkdrc (default)"
        cp -f "$KOMOREBI_WHKD_SRC" "$WHKD_WIN_DIR/whkdrc"
    fi
    # Clean up stale copy from earlier bootstrap versions that wrote here.
    rm -f "$KOMOREBI_WIN/whkdrc"

    # Register komorebi + whkd to start automatically on Windows login.
    # `komorebic enable-autostart --whkd` writes a .lnk into shell:startup;
    # there is no separate whkd auto-start subcommand. cmd.exe is run from
    # /mnt/c to avoid the "UNC paths not supported" fallback warning.
    if command -v cmd.exe >/dev/null 2>&1; then
        log "registering komorebi + whkd auto-start (shell:startup .lnk)"
        if ! (cd /mnt/c && cmd.exe /c 'komorebic enable-autostart --whkd' 2>&1 \
                | tr -d '\r'); then
            warn "komorebic enable-autostart --whkd failed — run it manually"
        fi
        log "komorebi + whkd will start automatically on next Windows login"
        warn "to start komorebi now without rebooting, run in Windows Terminal:"
        warn "  komorebic start --whkd"
    fi
else
    warn "no komorebi config found -- skipping"
fi

# ── Paseo (Windows desktop settings) ─────────────────────────────────────────
# The Windows app is a GUI client for the WSL daemon (os/linux/paseo, listening on
# 127.0.0.1:6768). Its app settings are file-backed at
# %APPDATA%\Paseo\desktop-settings.json; pushing before first launch sets
# manageBuiltInDaemon=false so no Windows-side daemon starts on port 6767. The
# host registry (which daemon to connect to) is Chromium localStorage, not
# file-backed — add localhost:6768 once in Settings -> Hosts (docs/GOTCHAS.md).
PASEO_DSK_SRC="$WINDOWS_SRC/paseo/desktop-settings.json"
PASEO_DSK_WIN="$WIN_APPDATA/Paseo/desktop-settings.json"
if [[ -f "$PASEO_DSK_SRC" ]]; then
    mkdir -p "$WIN_APPDATA/Paseo"
    if cmp -s "$PASEO_DSK_SRC" "$PASEO_DSK_WIN"; then
        log "paseo desktop settings unchanged"
    else
        if tasklist.exe 2>/dev/null | grep -i 'Paseo.exe' >/dev/null; then
            warn "Paseo is running — an app exit or Settings change may rewrite desktop-settings.json"
        fi
        cp -f "$PASEO_DSK_SRC" "$PASEO_DSK_WIN"
        log "installing Paseo desktop settings → $PASEO_DSK_WIN"
    fi
fi

# ── VSCodium ──────────────────────────────────────────────────────────────────
VSCODIUM_SRC="$WINDOWS_SRC/vscodium"
VSCODIUM_WIN="$WIN_APPDATA/VSCodium/User"

# Install the WSL→git wrapper so VSCodium's git.path can point at it.
# The wrapper lives at %LOCALAPPDATA%\bin\git.cmd and simply calls wsl.exe git.
GIT_WRAPPER_DIR="$WIN_LOCALAPPDATA/bin"
GIT_WRAPPER="$GIT_WRAPPER_DIR/git.cmd"
if [[ -f "$VSCODIUM_SRC/wsl-git.cmd" ]]; then
    log "installing WSL git wrapper → $GIT_WRAPPER"
    mkdir -p "$GIT_WRAPPER_DIR"
    cp -f "$VSCODIUM_SRC/wsl-git.cmd" "$GIT_WRAPPER"
fi

if [[ -f "$VSCODIUM_SRC/settings.json" ]]; then
    log "installing VSCodium settings"
    mkdir -p "$VSCODIUM_WIN"
    # Substitute __WIN_LOCALAPPDATA__ with the real Windows path (backslash-
    # escaped for JSON).  Python is used to avoid bash/sed backslash hell.
    WIN_LOCALAPPDATA_WIN=$(cmd.exe /c 'echo %LOCALAPPDATA%' 2>/dev/null | tr -d '\r')
    # __WSL_DISTRO__ is the terminal profile's wsl.exe -d value.  WSL_DISTRO_NAME
    # is set inside WSL; unset means keep the old hardcoded name loudly rather
    # than shipping an empty -d.
    WSL_DISTRO="${WSL_DISTRO_NAME:-}"
    if [[ -z "$WSL_DISTRO" ]]; then
        warn "WSL_DISTRO_NAME unset — VSCodium terminal profile falls back to Ubuntu-24.04"
        WSL_DISTRO="Ubuntu-24.04"
    fi
    python3 - "$VSCODIUM_SRC/settings.json" "$VSCODIUM_WIN/settings.json" \
              "$WIN_LOCALAPPDATA_WIN" "$WSL_DISTRO" << 'PYEOF'
import sys
src, dst, win_path, distro = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
# JSON requires backslashes doubled; win_path arrives with single backslashes.
json_path = win_path.replace('\\', '\\\\')
with open(src) as f:
    content = f.read()
content = content.replace('__WSL_DISTRO__', distro)
with open(dst, 'w') as f:
    f.write(content.replace('__WIN_LOCALAPPDATA__', json_path))
PYEOF
fi

if [[ -f "$VSCODIUM_SRC/extensions.txt" ]]; then
    # Locate codium.cmd: system install, user install, Scoop, or Windows PATH.
    CODIUM_CMD=""
    # winget installs to Program Files (system) or AppData/Local/Programs (user).
    for candidate in \
        "/mnt/c/Program Files/VSCodium/bin/codium.cmd" \
        "/mnt/c/Users/$USER/AppData/Local/Programs/VSCodium/bin/codium.cmd"
    do
        [[ -f "$candidate" ]] && CODIUM_CMD="$candidate" && break
    done

    # Fallback: ask Windows itself
    if [[ -z "$CODIUM_CMD" ]]; then
        _win_path=$(cmd.exe /c 'where codium.cmd' 2>/dev/null | tr -d '\r' | head -1)
        [[ -n "$_win_path" ]] && CODIUM_CMD=$(wslpath "$_win_path") || true
    fi

    if [[ -n "$CODIUM_CMD" ]] && [[ -f "$CODIUM_CMD" ]]; then
        log "installing VSCodium extensions"
        grep -v '^#' "$VSCODIUM_SRC/extensions.txt" | grep -v '^$' \
        | while read -r ext; do
            # cd /mnt/c: cmd.exe rejects UNC paths (\\wsl.localhost\...) as CWD.
            (cd /mnt/c && cmd.exe /c "$(wslpath -w "$CODIUM_CMD")" --install-extension "$ext" --force) 2>&1 \
                | grep -v 'already installed' || true
        done
    else
        warn "codium.cmd not found — install VSCodium, then re-run bootstrap.sh"
        warn "  winget install VSCodium.VSCodium"
    fi
fi

# ── Git on Windows ───────────────────────────────────────────────────────────
# Push a Windows-adapted git config (os/wsl/windows/git/.gitconfig), sync SSH
# keys+config (best-effort), and export the WSL GPG signing SUBKEY into
# Gpg4win's keyring so Windows-side commits (Obsidian Git, PowerShell,
# scheduled) sign with the same identity as WSL/macOS.  HTTPS auth uses Git
# Credential Manager, already configured system-wide by Git for Windows.
#
# The secret-subkey export copies the encrypted stub (no passphrase needed at
# export time; the first Windows-side commit triggers Gpg4win pinentry).
# Gracefully skips when WSL has no signing subkey yet (fresh bootstrap before
# keys are imported) so up.sh never aborts mid-run.  Idempotent on every run.
WIN_GITCFG_SRC="$WINDOWS_SRC/git/.gitconfig"
WIN_GITCFG_DST="$WIN_HOME/.gitconfig"

if [[ -f "$WIN_GITCFG_SRC" ]]; then
    log "installing Windows .gitconfig → $WIN_GITCFG_DST"
    cp -f "$WIN_GITCFG_SRC" "$WIN_GITCFG_DST"
else
    warn "os/wsl/windows/git/.gitconfig missing — skipping git config install"
fi

# Gpg4win gates these steps.  Probe, don't hard-fail: up.sh is safe to run
# before the user installs Gpg4win (it comes via winget.txt on next bootstrap,
# or `winget install --id GnuPG.Gpg4win` by hand).
GPG4WIN_GPG="/mnt/c/Program Files/GnuPG/bin/gpg.exe"
GPG4WIN_GPGCONF="/mnt/c/Program Files/GnuPG/bin/gpgconf.exe"
WIN_GNUPG_HOME="$WIN_APPDATA/gnupg"   # Gpg4win default GNUPGHOME
SIGNKEY="0xC5DD84D8355A209D"           # subkey that actually signs commits
PRIMARY_FPR="7B85AE48D79E6449BF47375AB3D46D7D68981502"

if [[ -x "$GPG4WIN_GPG" ]]; then
    mkdir -p "$WIN_GNUPG_HOME"

    # Only export when the Windows keyring lacks the secret subkey — keeps
    # pinentry out of routine up.sh runs.
    if "$GPG4WIN_GPG" --homedir "$WIN_GNUPG_HOME" \
            --list-secret-keys "$SIGNKEY" >/dev/null 2>&1; then
        log "Windows GPG keyring already has signing key $SIGNKEY"
    elif ! gpg --list-secret-keys "$SIGNKEY" >/dev/null 2>&1; then
        # Fresh bootstrap before the user has imported their key on WSL.
        # Warn and skip — never abort up.sh (Fonts/Komorebi run after this).
        warn "WSL keyring has no secret subkey $SIGNKEY — skipping GPG export"
        warn "load your keys on WSL first (gpg --import from your backup), then re-run up.sh"
    else
        log "exporting signing subkey from WSL → Windows ($WIN_GNUPG_HOME)"
        log "(stub is exported encrypted; first Windows commit prompts Gpg4win pinentry)"
        PUBKEY=$(mktemp); SUBKEY=$(mktemp); TRUST=$(mktemp)
        # Every gpg call is guarded with `|| true` — a missing pubkey or an
        # empty ownertrust blob must not trip `set -e` and abort up.sh.
        gpg --armor --export "$PRIMARY_FPR" > "$PUBKEY" 2>/dev/null || true
        # Secret SUBKEY only — the primary stays off Windows (compromise
        # isolation).  Exports the encrypted stub; no passphrase at export time.
        gpg --armor --export-secret-subkeys "$SIGNKEY" > "$SUBKEY" 2>/dev/null || true
        gpg --export-ownertrust > "$TRUST" 2>/dev/null || true
        if [[ -s "$SUBKEY" ]]; then
            # Pub first (if present) so the subkey binds to a known primary.
            [[ -s "$PUBKEY" ]] && \
                "$GPG4WIN_GPG" --homedir "$WIN_GNUPG_HOME" \
                    --import "$PUBKEY" >/dev/null 2>&1 || true
            "$GPG4WIN_GPG" --homedir "$WIN_GNUPG_HOME" \
                --import "$SUBKEY" >/dev/null 2>&1 || true
            [[ -s "$TRUST" ]] && \
                "$GPG4WIN_GPG" --homedir "$WIN_GNUPG_HOME" \
                    --import-ownertrust "$TRUST" >/dev/null 2>&1 || true
            # Belt-and-braces: explicitly mark the primary ultimate-trust so
            # `git log --show-signature` reports "Good signature" on Windows.
            printf '%s:6:\n' "$PRIMARY_FPR" \
                | "$GPG4WIN_GPG" --homedir "$WIN_GNUPG_HOME" \
                    --import-ownertrust /dev/stdin >/dev/null 2>&1 || true
        else
            warn "WSL has no secret subkey $SIGNKEY to export — nothing imported"
            warn "load your keys on WSL first (gpg --import), then re-run up.sh"
        fi
        rm -f "$PUBKEY" "$SUBKEY" "$TRUST"
    fi

    # Cache TTLs only.  pinentry-program is intentionally NOT set:
    # Gpg4win's default is its GUI pinentry-qt, and a "Program Files (x86)"
    # path truncates at the first space in gpg-agent.conf's line parser.
    [[ -L "$WIN_GNUPG_HOME/gpg-agent.conf" ]] \
        && rm -f "$WIN_GNUPG_HOME/gpg-agent.conf"
    cat > "$WIN_GNUPG_HOME/gpg-agent.conf" << 'EOF'
# gpg-agent.conf — Windows (Gpg4win).  Written by os/wsl/up.sh.
# pinentry-program is intentionally unset: Gpg4win defaults to its GUI
# pinentry-qt, and a "Program Files (x86)" path would truncate at the
# first space in gpg-agent.conf's parser.
default-cache-ttl 28800
max-cache-ttl 86400
EOF
    "$GPG4WIN_GPGCONF" --homedir "$WIN_GNUPG_HOME" --reload gpg-agent \
        >/dev/null 2>&1 || true
else
    warn "Gpg4win not installed at $GPG4WIN_GPG"
    warn "install it, then re-run:  winget install --id GnuPG.Gpg4win"
fi

# ── SSH keys for Windows-side git over SSH (best-effort) ─────────────────────
# Only required for SSH remotes from Windows; the Obsidian vault uses HTTPS via
# Git Credential Manager (set system-wide by Git for Windows), so this is
# optional parity.  Copies the github identity plus any resolved secrets/*_rsa
# keys, and assembles ~/.ssh/config (+ Include'd config.d/) so the same Host
# mappings resolve as on WSL.  ACLs are locked down so Windows OpenSSH accepts
# the keys (Git for Windows' bundled ssh is more permissive but we tighten
# anyway for safety).
SSH_WIN="$WIN_HOME/.ssh"
if [[ -r "$HOME/.ssh/id_rsa" ]]; then
    log "syncing SSH keys+config → $SSH_WIN (best-effort)"
    mkdir -p "$SSH_WIN"
    cp -f "$DOTFILES/base/ssh/.ssh/config" "$SSH_WIN/config"
    # Keep a hand-added Host file (%USERPROFILE%\.ssh\config.d\<host>): the
    # straight rm -rf below used to destroy it on every re-run.
    SSH_BAK="$SSH_WIN/config.d.bak-$(date +%F)"
    if [[ -d "$SSH_WIN/config.d" ]] && [[ -n "$(ls -A "$SSH_WIN/config.d")" ]]; then
        # cp -rn (no-clobber) into a shared dir: a same-day re-run must not
        # replace the hand-edited original it already rescued with the copy this
        # script installed on the previous run. -R not -a: DrvFS does not keep
        # ownership/xattrs, and the adjacent copies use -R for the same reason.
        mkdir -p "$SSH_BAK"
        cp -Rn "$SSH_WIN/config.d/." "$SSH_BAK/"
        log "kept previous Windows ssh config.d → $SSH_BAK (existing files left alone)"
    fi
    rm -rf "$SSH_WIN/config.d"
    cp -R "$DOTFILES/base/ssh/.ssh/config.d" "$SSH_WIN/config.d"
    # -L follows the secrets/*_rsa symlinks into dotfiles/secrets (git-crypt).
    for k in id_rsa id_rsa.pub known_hosts \
             dokku_rsa lan_rsa uwu_rsa x_rsa \
             bitbucket.org_rsa heroku.com_rsa; do
        [[ -r "$HOME/.ssh/$k" ]] && cp -fL "$HOME/.ssh/$k" "$SSH_WIN/$k"
    done
    PS_ACL=$(mktemp --suffix=.ps1)
    cat > "$PS_ACL" << 'EOF'
$ssh = "$env:USERPROFILE\.ssh"
icacls "$ssh" /inheritance:r /grant:r "$env:USERNAME:(OI)(CI)F" /grant:r "SYSTEM:(OI)(CI)F" | Out-Null
Get-ChildItem "$ssh" -File | ForEach-Object {
    icacls $_.FullName /inheritance:r /grant:r "$env:USERNAME:F" | Out-Null
}
EOF
    powershell.exe -NoProfile -ExecutionPolicy Bypass \
        -File "$(wslpath -w "$PS_ACL")" >/dev/null 2>&1 \
        || warn "SSH ACL lockdown failed — Windows OpenSSH may refuse the keys"
    rm -f "$PS_ACL"
else
    warn "no ~/.ssh/id_rsa on WSL — skipping Windows SSH key sync"
fi

# ── Fonts ───────────────────────────────────────────────────────────────────────
# Write a PowerShell script to a temp file to avoid bash/PS escaping tangles.
# Per-user font dir (%LOCALAPPDATA%\Microsoft\Windows\Fonts) requires explicit
# HKCU registry entries to be visible to all Windows apps.
PS_FONT=$(mktemp --suffix=.ps1)
cat > "$PS_FONT" << 'EOF'
$fontDir = "$env:LOCALAPPDATA\Microsoft\Windows\Fonts"
$sentinel = Join-Path $fontDir "CaskaydiaCoveNerdFontMono-Regular.ttf"

if (Test-Path $sentinel) {
    Write-Host "==> CaskaydiaCove Nerd Font Mono already installed"
    exit 0
}

Write-Host "==> Downloading CaskaydiaCove Nerd Font..."
$tmp = Join-Path $env:TEMP "NerdFonts"
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest `
    "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/CascadiaCode.zip" `
    -OutFile "$tmp\CascadiaCode.zip" -UseBasicParsing

Expand-Archive "$tmp\CascadiaCode.zip" -DestinationPath "$tmp\extracted" -Force
New-Item -ItemType Directory -Force -Path $fontDir | Out-Null

$regPath = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
Get-ChildItem "$tmp\extracted" -Filter "*NerdFontMono*.ttf" | ForEach-Object {
    Copy-Item $_.FullName "$fontDir\" -Force
    Set-ItemProperty -Path $regPath `
        -Name ($_.BaseName + " (TrueType)") `
        -Value "$fontDir\$($_.Name)" `
        -Type String -Force
    Write-Host "    installed $($_.Name)"
}
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "==> Fonts installed - restart Alacritty to apply"
EOF

log "installing CaskaydiaCove Nerd Font on Windows"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$PS_FONT")" 2>&1 || \
    warn "font installation failed — install manually from https://www.nerdfonts.com/font-downloads"
rm -f "$PS_FONT"

log "Windows-side setup complete"
