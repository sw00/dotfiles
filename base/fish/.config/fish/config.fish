# ── Environment ───────────────────────────────────────────────────────────────
set -gx EDITOR nvim

# ── Secrets ───────────────────────────────────────────────────────────────────
# NOT sourced at startup, on purpose. Every shell exports into tmux, tmux into pi,
# and pi into every shell tool it runs — and `"$VAR"` expands in bash, sh AND fish
# 4.9 (measured), so an exported credential is one prose accident away from a
# published artifact. Nothing forwards them implicitly — a workstream window included —
# so everything asks: `creds <cmd>` for one command, or bare `creds` for this shell.
# Rationale and the incident it comes from: docs/AGENT-SAFETY.md.
function creds --description 'load secrets/env.fish for one command, or into this shell'
    set -l f $HOME/dotfiles/secrets/env.fish
    test -r $f; or begin
        echo 'creds: no readable' $f '(git-crypt locked?)' >&2
        return 1
    end
    # A locked store is readable ciphertext; never hand binary to fish as code.
    if head -c 16 $f 2>/dev/null | grep -aq GITCRYPT
        echo 'creds:' $f 'is git-crypt locked (git-crypt unlock)' >&2
        return 1
    end
    if test (count $argv) -eq 0
        source $f
        echo 'creds: loaded into this shell:' (string match -rg '^\s*set\s+-\w*x\w*\s+([A-Za-z_][A-Za-z0-9_]*)' <$f | string join ' ')
        return 0
    end
    # One-shot: a child fish sets the vars then execs, so nothing lands in this shell
    # and nothing is inherited by anything the command does not itself spawn.
    command fish --no-config -c 'source $argv[1] >/dev/null 2>&1; set -e argv[1]; exec $argv' -- $f $argv
end

# ── Homebrew (macOS only) ─────────────────────────────────────────────────────
# Deliberately FIRST of the PATH blocks: the mise block below needs `mise` on
# PATH, and on a clean shell the only mise is Homebrew's. With this block last
# (as it was until now) `command -q mise` failed and mise never activated at all
# unless Homebrew's vendor_conf.d drop-in had already run — see conf.d/mise.fish.
if test -d /opt/homebrew/bin
    eval (/opt/homebrew/bin/brew shellenv)
end

# ── PATH ──────────────────────────────────────────────────────────────────────
fish_add_path ~/bin
fish_add_path ~/.local/bin

# ── mise (version manager) ────────────────────────────────────────────────────
# --shims mode: prepends ~/.local/share/mise/shims to PATH and exits.
# Shims resolve the correct tool version per-directory at invocation time,
# so per-project .mise.toml still works. Avoids the ~76ms hook-env scan that
# `mise activate fish` (dynamic mode) runs on every shell startup.
#
# LAST of the PATH blocks on purpose: the shims dir must precede
# /opt/homebrew/bin, or brew quietly wins every name collision (it was taking
# d2, lf, websocat, hcl2json and git-lfs — the mise copies never ran).
# ~/.local/bin stays behind the shims so mise keeps owning the tools it declares
# (sesh); pi and claude are unaffected either way because they have no shims —
# _ensure_self_managed in bootstrap.sh keeps it that way.
if command -q mise
    mise activate --shims fish | source
end

# ── Tool integrations ─────────────────────────────────────────────────────────
# zoxide — smart cd (replaces z/autojump)
if command -q zoxide
    zoxide init fish | source
end

# direnv — per-directory environment variables
if command -q direnv
    direnv hook fish | source
end

# ── GPG agent ─────────────────────────────────────────────────────────────────
# GPG_TTY must be exported to all shells (including non-interactive) so that
# gpg can find the terminal for passphrase prompts started by git/scripts.
# Only with a controlling terminal: elsewhere `tty` prints "not a tty", which
# would become the exported value and break pinentry.
if test -t 0
    set -gx GPG_TTY (tty)
end

# ── Interactive shell only ────────────────────────────────────────────────────
status --is-interactive; or return

# Disable the default fish greeting (MOTD)
set -g fish_greeting

# updatestartuptty tells gpg-agent which TTY to use for pinentry.
# Interactive-only: non-interactive shells (VSCodium server, scripts) have
# no meaningful TTY and would just block or error.
if command -q gpg-connect-agent
    gpg-connect-agent updatestartuptty /bye >/dev/null 2>&1
end

# Abbreviations
abbr --add --global -- doco  'docker compose'
abbr --add --global -- ipy   ipython
abbr --add --global -- kc    kubectl
abbr --add --global -- kn    kubens
abbr --add --global -- kx    kubectx

# Aliases
alias vi  nvim
alias vim nvim

# fzf keybindings (patrickf1/fzf.fish)
if functions -q _fzf_search_directory
    bind \ct _fzf_search_directory
end
