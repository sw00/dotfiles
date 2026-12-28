#!/usr/bin/env bash
# =============================================================================
# check.sh — dotfiles test suite
#
# Usage:  ./check.sh              fast: static/pin/parsability checks only (~8s)
#         CHECK_FULL=1 ./check.sh  full: + behavioural fixtures, node suites, lint
#         CI=1 ./check.sh          full too (CI sets CI, so pushes gate on everything)
# Exit:   0 = all tests passed, 1 = one or more failures
#
# The default run DEFERS the behavioural half — tmux/git/fish fixtures, the
# `node --test` suites, shellcheck over every script, host probes — and says how
# many checks it deferred in the summary (`○ N behavioural checks deferred`).
# Rationale, in the owner's words: this is a dotfiles repo of config and glue, not a
# complex application, so a fast feedback loop is worth less coverage. Everything
# static — every pin, every parsability check, every "the file says X" assertion —
# still runs in both modes. A deferred check never prints ✓ and is never counted as
# passed; only a CHECK_FULL/CI run's pass count means anything.
#
# Measured on mbpm3 (2026-12): 561 checks in the fast tier, 55 deferred to full.
# The 2026-11 timings (~48s full, ~8s fast) still describe the same work. Do not
# trust a number you have not measured — run it in the foreground, or poll for
# "── Results".
#
# While iterating on one behavioural block, extract it into a scratch script with a
# `check()` stub instead of re-running everything:
#   sed -n '/<start marker>/,/<end marker>/p' check.sh > /tmp/block.sh
# That turns the loop into seconds, and a block that hangs shows up as a hang in one
# place rather than as a suite that "took longer than usual". A filtered or extracted
# run is NEVER a gate: only a full run's pass count means anything (a harness bug once
# hid skipped tests behind a green summary).
#
# All tests are regression guards — labelled [GREEN].
# =============================================================================

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# A fixture that rewrites $HOME also breaks every MISE SHIM on PATH: mise re-derives
# its config/state/trust from HOME, decides the user config is untrusted, and exits
# non-zero — or silently falls back to a system binary. Measured 2026-11-05: from this
# repo's cwd `tmux list-panes` and `python3 os.path.realpath` returned NOTHING under a
# throwaway HOME, failing two assertions for reasons unrelated to the code under test
# (and, from another cwd, passing — a cwd-dependence that made it read as a flake).
# Resolve the real tool dirs ONCE, with the real HOME, and let those fixtures put them
# ahead of the shims. Empty where mise is absent (CI), which changes nothing there.
_MISE_REAL_BINS=""
if command -v mise >/dev/null 2>&1; then
    # Resolved from $DOTFILES, not the invoking cwd: mise answers per directory.
    _MISE_REAL_BINS="$(cd "$DOTFILES" && mise bin-paths 2>/dev/null | tr '\n' ':' | sed 's/:$//')"
fi
# The value must never be interpolated bare: an empty `$_MISE_REAL_BINS` would make
# `PATH=":$PATH"`, whose leading empty element is the CWD — a fake `python3` in the
# working directory would then answer for the real one. CI installs no mise, so that
# is the NORMAL case there, not a corner.
# Exported because the fixtures below are CHILD processes (`bash -c '…'`), where a
# plain shell variable reads as empty and puts the shims back in front — which is how
# this fix first looked like it had not worked.
export _MISE_REAL_BINS
PASS=0; FAIL=0; SKIP=0; DEFERRED=0
FAILED=()

# ── Fast by default, full on demand ────────────────────────────────────────
# This repo is config and glue, so the owner's steer is a sub-12s feedback loop at
# the cost of coverage: the BEHAVIOURAL half of the suite (tmux/git/fish fixtures,
# node --test suites, shellcheck, host probes) is DEFERRED unless CHECK_FULL=1 or
# CI is set. Every static/pin/parsability assertion still runs in both modes, so
# the default run still proves the config is what it says it is; what it stops
# proving is that the helpers BEHAVE. CI sets CI, so pushes gate on everything.
_full() { [[ ${CHECK_FULL:-0} == 1 || -n ${CI:-} ]]; }
# Deferred checks are their own bucket: they are neither passed nor skipped-with-
# needs, and they never print a ✓. N is the number of runner calls in the block.
_defer() { DEFERRED=$((DEFERRED + ${1:-1})); }

# Opt-in timing. `CHECK_PROFILE=1 bash check.sh` collects each check's wall time
# and prints the slowest at the end, so "the suite is slow" turns into a ranked
# list instead of a guess. Off by default: the guard below is one string compare.
PROFILE_ROWS=()
_profile() {  # <name> <start-epochrealtime>
    [[ ${CHECK_PROFILE:-0} == 1 ]] || return 0
    # [.,] on purpose: EPOCHREALTIME uses the LOCALE's decimal point, so a
    # comma-locale host stripped nothing and every row failed `value too great for
    # base` — the profiler printed nothing at all on such a host.
    local now=${EPOCHREALTIME//[.,]/} t0=${2//[.,]/}
    PROFILE_ROWS+=("$(( now - t0 ))"$'\t'"${SECTION}"$'\t'"$1")
}
_profile_report() {
    [[ ${CHECK_PROFILE:-0} == 1 && ${#PROFILE_ROWS[@]} -gt 0 ]] || return 0
    printf '\n%bSlowest checks:%b\n' "$(_c "$BLD")" "$(_c "$RST")"
    printf '%s\n' "${PROFILE_ROWS[@]}" | sort -t$'\t' -k1,1 -gr | head -10 |
        while IFS=$'\t' read -r us name; do
            printf '  %6d ms  %s\n' "$(( us / 1000 ))" "$name"
        done
    printf '\n%bWall time by section:%b\n' "$(_c "$BLD")" "$(_c "$RST")"
    printf '%s\n' "${PROFILE_ROWS[@]}" | awk -F'\t' '{ s[$2] += $1; n[$2]++ }
        END { for (k in s) printf "%8d ms  %4d checks  %s\n", s[k]/1000, n[k], k }' | sort -gr | head -12
}
SECTION=""

# ── Colour output (suppressed when not a tty) ──────────────────────────────
_c() { [[ -t 1 ]] && printf '%b' "$1" || true; }
GRN='\033[0;32m'; RED='\033[0;31m'; YLW='\033[0;33m'
BLD='\033[1m';    RST='\033[0m'

# ── Test runner primitives ─────────────────────────────────────────────────
section() {
    SECTION="$*"
    printf '\n%b%s%b\n' "$(_c "$BLD")" "── $*" "$(_c "$RST")"
}

# Colour is resolved ONCE into variables: `$(_c …)` forks a subshell per call, and
# these three primitives run on every check (~800 forks a run, ~1ms each, for a
# string that never changes). `_c` stays for the handful of non-hot call sites.
if [[ -t 1 ]]; then
    C_GRN=$GRN; C_RED=$RED; C_YLW=$YLW; C_RST=$RST
else
    C_GRN=; C_RED=; C_YLW=; C_RST=
fi

_ok()   { printf '  %b✓%b %s\n' "$C_GRN" "$C_RST" "$1"; PASS=$((PASS+1)); }
_fail() { printf '  %b✗%b %s\n' "$C_RED" "$C_RST" "$1"; FAIL=$((FAIL+1)); FAILED+=("[$SECTION] $1"); }
_skip() { printf '  %b○%b %s  (needs: %s)\n' "$C_YLW" "$C_RST" "$1" "$2"; SKIP=$((SKIP+1)); }

# Run a test: pass if the command exits 0, fail otherwise.
# Both stdout and stderr from the command are suppressed.
check() {
    local name="$1"; shift
    local _t0=""
    [[ ${CHECK_PROFILE:-0} == 1 ]] && _t0=${EPOCHREALTIME//[.,]/}
    if "$@" >/dev/null 2>&1; then _ok "$name"; else _fail "$name"; fi
    _profile "$name" "$_t0"
}

# One BEHAVIOURAL check: runs in full mode (CHECK_FULL=1 / CI), counted as deferred
# otherwise and never printed. Used where the fixture around it is cheap and only
# the check itself is expensive; a block whose SETUP is expensive is gated whole.
check_full() {
    if _full; then check "$@"; else _defer 1; fi
}

# Pass if an ERE pattern IS found in a file.
# The `--` is load-bearing: without it a pattern beginning with "-" (e.g.
# '--session-id "…"') is parsed as a grep OPTION, grep errors, and 2>/dev/null
# turns that into a silent failure that looks like a genuine mismatch.
check_has() {
    local name="$1" pattern="$2" file="$3"
    if grep -qE -- "$pattern" "$file" 2>/dev/null; then _ok "$name"; else _fail "$name"; fi
}

# Pass if an ERE pattern is NOT found in a file. (`--` as in check_has.)
check_not() {
    local name="$1" pattern="$2" file="$3"
    if ! grep -qE -- "$pattern" "$file" 2>/dev/null; then _ok "$name"; else _fail "$name"; fi
}

# ── Stow helpers ───────────────────────────────────────────────────────────
# For cross-layer conflict detection we need a persistent scratch $HOME.
# stow_layer: actually stow packages so later layers see a realistic state.
# check_stow: simulate the layer under test and report pass/fail.

STOW_TMP=""
stow_begin() { STOW_TMP=$(mktemp -d); }
stow_end()   { [[ -n "${STOW_TMP:-}" ]] && rm -rf "$STOW_TMP"; STOW_TMP=""; }

stow_layer() {
    # Lay down a prerequisite layer for real (not simulated).
    # --no-folding prevents directory-level symlinks so subsequent layers
    # from different stow dirs can target the same directories.
    local parent="$1"; shift
    [[ -d "$parent" ]] || return 0
    stow --no-folding -d "$parent" -t "$STOW_TMP" "$@" 2>/dev/null
}

check_stow() {
    # Simulate stowing packages from parent into STOW_TMP; fail on conflicts
    local name="$1" parent="$2"; shift 2
    local pkgs=("$@")

    if [[ ${#pkgs[@]} -eq 0 ]]; then
        mapfile -t pkgs < <(
            find "$parent" -maxdepth 1 -mindepth 1 -type d \
                -printf '%f\n' 2>/dev/null | sort
        )
    fi

    if [[ ${#pkgs[@]} -eq 0 ]]; then
        _skip "$name" "no packages in $parent"
        return
    fi

    local out rc
    out=$(stow -n -d "$parent" -t "$STOW_TMP" "${pkgs[@]}" 2>&1)
    rc=$?

    if [[ $rc -ne 0 ]] || \
       echo "$out" | grep -qE 'existing target is neither|cannot stow'; then
        _fail "$name"
    else
        _ok "$name"
    fi
}

# =============================================================================
# 1. SHELL SCRIPT SYNTAX  [GREEN]
# =============================================================================
section "Shell script syntax  [GREEN]"

# Fixtures that make commits must disable signing. With a locked GPG agent the suite
# would sit at a pinentry prompt instead of failing, and nothing would say why — the
# failure mode is a run that never finishes. Every fixture here passes
# `-c commit.gpgsign=false`; this keeps it that way. The pattern spells the space as a
# class so this line cannot match itself.
check_not "check.sh: fixture commits never sign (a locked agent hangs the suite)" \
    'git[ ]commit' "$DOTFILES/check.sh"
# ...and a sandboxed-HOME fixture must run REAL tools, never mise shims (see
# _MISE_REAL_BINS above): under a throwaway HOME a shim exits non-zero or silently
# substitutes a system binary, which cost two false failures on 2026-11-05.
check_has "check.sh: the real tool dirs are resolved once (mise bin-paths)" \
    'mise bin-paths' "$DOTFILES/check.sh"
# The pins require the ${VAR:+…} form specifically: `${VAR:-}` with an empty value
# yields `PATH=":…"`, whose leading empty element is the CWD — a planted `sh` would
# then answer for the real one. (A pin on the bare variable would accept that.)
check_has "check.sh: the pi-settings migration fixture guards an empty value" \
    'env HOME="\$d" PATH="\$\{_MISE_REAL_BINS:\+' "$DOTFILES/check.sh"
# Behavioural and HOST-INDEPENDENT, because CI is exactly where the value is EMPTY
# (no mise, so no shims): build the production expression with an empty value, plant
# a fake `sh` in the cwd, and require the real one to answer. A `${VAR:-…}` form or a
# bare interpolation fails here; so does a value that never reaches the expression.
check "check.sh: an empty real-tool value never puts the CWD on PATH" bash -c '
    d=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
    printf "#!/bin/sh\necho FAKE\n" >"$d/sh"; chmod +x "$d/sh"
    bins=
    got=$(cd "$d" && PATH="${bins:+$bins:}/bin:/usr/bin" command -v sh)
    case "$got" in /bin/sh|/usr/bin/sh) ;; *) exit 1 ;; esac'
# The two fixtures above are the mechanism guard: if the bin list ever comes back
# empty, shimmy or unexported, they fail again by name — a dedicated "is the value
# usable" assertion would only make the diagnosis read faster.

mapfile -t ALL_SCRIPTS < <(
    find "$DOTFILES" \
        -not -path '*/.git/*' \
        -not -path '*/tmux/plugins/*' \
        -not -path '*/secrets/*' \
        \( -name '*.sh' -o -name '*.bash' \) \
        -type f | sort
)

# Lint repo content, not whatever happens to be lying in the working tree: a
# scratch clone under $DOTFILES (an ignored src/, say) is not part of the repo,
# and CI — which runs this suite on a fresh clone — never sees it.  Only the
# repo rooted at $DOTFILES counts (an enclosing repo's rules must not decide
# what this suite lints), untracked-but-not-ignored scripts are still linted so
# a new script is checked before it is committed, and an empty result is fatal
# rather than a silent green run.
if [[ "$(git -C "$DOTFILES" rev-parse --show-toplevel 2>/dev/null)" == "$(realpath "$DOTFILES")" ]]; then
    _lintable=()
    for s in "${ALL_SCRIPTS[@]}"; do
        git -C "$DOTFILES" check-ignore -q -- "$s" || _lintable+=("$s")
    done
    ALL_SCRIPTS=("${_lintable[@]}")
fi

# Unconditional on purpose: without a repo the list falls back to the bare find,
# where an empty result means the same thing — stop rather than report a green
# run that linted nothing.
if [[ ${#ALL_SCRIPTS[@]} -eq 0 ]]; then
    printf '==> check.sh: no lintable scripts under %s — wrong DOTFILES?\n' "$DOTFILES" >&2
    exit 1
fi

for s in "${ALL_SCRIPTS[@]}"; do
    rel="${s#"$DOTFILES/"}"
    check "bash -n: $rel" bash -n "$s"
done

# Linting is the one EXPENSIVE static check (a real analyser, ~100ms+ per script).
# The per-script `bash -n` run above already proves parsability in BOTH modes, so the
# lint pass is deferred to full mode rather than deleted: it catches semantics, not
# syntax, and a push still runs it.
if command -v shellcheck >/dev/null 2>&1; then
    if _full; then
        for s in "${ALL_SCRIPTS[@]}"; do
            rel="${s#"$DOTFILES/"}"
            check "shellcheck: $rel" shellcheck -S warning "$s"
        done
    else
        _defer "${#ALL_SCRIPTS[@]}"
    fi
else
    _skip "shellcheck (all scripts)" "shellcheck not installed"
fi

# Node --experimental-strip-types needs a build compiled with TypeScript
# support (always present on v23+; absent on many v22 builds). Probe with a
# trivial .ts load rather than a version string, so the guard tracks the
# actual capability.
_CAN_STRIP_TS=0
if command -v node >/dev/null 2>&1; then
    _ts_probe_dir=$(mktemp -d)
    printf 'const _x: number = 1\n' > "$_ts_probe_dir/probe.ts"
    if node --experimental-strip-types "$_ts_probe_dir/probe.ts" >/dev/null 2>&1; then
        _CAN_STRIP_TS=1
    fi
    rm -rf "$_ts_probe_dir"
fi


# =============================================================================
# 2. STOW INTEGRITY  [GREEN]
# =============================================================================
section "Stow integrity — base packages  [GREEN]"

stow_begin
# base/gnupg removed: stowing it alongside os/*/gnupg causes a conflict on
# the same target file (gpg-agent.conf). gnupg is now stowed per-OS only.
# base/bash removed: .profile is stock Ubuntu boilerplate; PATH additions
# are handled by fish_add_path. Not stowing avoids conflicts on fresh machines.
check_stow "base: git nvim ssh fish pi tmux alacritty mise sesh tokentelemetry claude worktrunk nono skills paseo" \
    "$DOTFILES/base" git nvim ssh fish pi tmux alacritty mise sesh tokentelemetry claude worktrunk nono skills paseo
stow_end

# Claude Code's defaults are the origin of the "🤖 Generated with [Claude Code]"
# PR footer and the `Co-Authored-By: <model>` commit trailer. Both are hidden by
# empty strings here; the object form is deliberate — `"attribution": false`
# hides the same things but older releases reject the whole settings file that
# holds it (docs: v2.1.281+), and this file is stowed to every host.
check_has "claude: PR footer attribution disabled" \
    '"pr": ""' "$DOTFILES/base/claude/.claude/settings.json"
check_has "claude: commit trailer attribution disabled" \
    '"commit": ""' "$DOTFILES/base/claude/.claude/settings.json"
check_has "claude: cloud/Remote-Control session URL omitted" \
    '"sessionUrl": false' "$DOTFILES/base/claude/.claude/settings.json"
check_has "bootstrap: base stow list includes claude" \
    'stow_dir.*DOTFILES/base.*claude' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: base stow list includes paseo (agent launcher + daemon CLI)" \
    'stow_dir.*DOTFILES/base.*paseo' "$DOTFILES/bootstrap.sh"
# A runtime notice flag is per-machine state, not config: the dotfile sets
# provider.plan, which suppressed the first-run notice that bridge releases before
# 0.13.0 wrote, and
# askClaudeDeprecationShown is written when the extension shows a deprecation notice
# (one was committed this way on 2026-10-21 and reverted). Committing either makes the
# next host inherit "already seen" for a notice it never saw, and tests nothing — the
# keys that DO belong here are asserted above. Which stowed files can be dirtied, and
# why only a stowed file can be, is in docs/GOTCHAS.md ("stow lifecycle").
# NOT "git show -- :path": with the -- it is a PATHSPEC and git prints the commit that
# last touched the file, so a staged flag passed the check. `git show :path` is the
# staged blob, and a path absent from the index must FAIL (rc=128) rather than pass
# vacuously through a silenced error.
check "pi: no runtime notice flag is staged in claude-bridge.json" \
    bash -c 'blob=$(git -C "$1" show ":base/pi/.pi/agent/claude-bridge.json") || exit 1
             ! grep -qE "(startupNoticeShown|askClaudeDeprecationShown)" <<<"$blob"' \
    _ "$DOTFILES"

# ── Linux stack: base → os/linux ───
section "Stow integrity — Linux stack  [GREEN]"

stow_begin
stow_layer "$DOTFILES/base" git nvim ssh fish tmux alacritty mise pi sesh worktrunk
check_stow "os/linux: alacritty paseo tailscale paseo-desktop" \
    "$DOTFILES/os/linux" alacritty paseo tailscale paseo-desktop
check_stow "hosts/x13yg2: paseo greentile tablet" \
    "$DOTFILES/hosts/x13yg2" paseo greentile tablet
check_stow "hosts/x1eg2: paseo" "$DOTFILES/hosts/x1eg2" paseo
stow_end

# ── macOS stack: base → os/macos → hosts/mbpm3 ───
section "Stow integrity — macOS stack  [GREEN]"

stow_begin
stow_layer "$DOTFILES/base" git nvim ssh fish tmux pi sesh worktrunk
check_stow "os/macos: brew gnupg paseo" \
    "$DOTFILES/os/macos" brew gnupg paseo

stow_layer "$DOTFILES/os/macos" brew gnupg paseo
# No `fish` in this layer: hosts/mbpm3/fish held nothing but the retired work
# tooling (2026-11-25), so the package went with it and mbpm3 now inherits base
# fish alone. Stow errors with "does not contain package fish" if it is listed.
check_stow "hosts/mbpm3: alacritty brew key_remap mise aerospace paseo" \
    "$DOTFILES/hosts/mbpm3" alacritty brew key_remap mise aerospace paseo
stow_end

# ── WSL stack: base → os/linux (paseo) → os/wsl ───
# os/wsl/windows/ holds content for the Windows side (pushed by up.sh, not stowed).
# Stow packages are listed explicitly in bootstrap.sh: os/wsl git gnupg alacritty,
# plus os/linux paseo (generic Linux daemon config + systemd unit).
section "Stow integrity — WSL stack  [GREEN]"

stow_begin
stow_layer "$DOTFILES/base" git nvim ssh fish tmux alacritty mise pi sesh worktrunk paseo
check_stow "os/wsl: git gnupg alacritty paseo" "$DOTFILES/os/wsl" git gnupg alacritty paseo
check_stow "os/linux (WSL layer): paseo" "$DOTFILES/os/linux" paseo
stow_end

check "os/wsl/up.sh exists" \
    test -f "$DOTFILES/os/wsl/up.sh"

check "os/wsl/gnupg: pinentry-wsl.sh exists" \
    test -f "$DOTFILES/os/wsl/gnupg/.gnupg/pinentry-wsl.sh"

check "os/linux: awesome/ removed (dead native-Linux WM)" \
    bash -c "! test -d '$DOTFILES/os/linux/awesome'"

# ── Cinnamon / greenTile (x13yg2) ───
_GREENTILE="$DOTFILES/hosts/x13yg2/greentile/.local/share/cinnamon/extensions/greenTile@carsteneu"
check "greentile: vendored extension.js exists" test -f "$_GREENTILE/extension.js"
check "greentile: vendored metadata.json exists" test -f "$_GREENTILE/metadata.json"
check "greentile: vendored settings-schema.json exists" test -f "$_GREENTILE/settings-schema.json"
check "greentile: vendored settings-override.json exists" test -f "$_GREENTILE/settings-override.json"
check "greentile: vendored lib/ tree exists" test -d "$_GREENTILE/lib"
check_has "greentile: metadata pins upstream version 2.4.2" '"version": "2.4.2"' "$_GREENTILE/metadata.json"
check_has "bootstrap: greentile hooks guard on the host package" 'hosts/\$host/greentile' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: greentile migration moves the old settings file aside" 'spices.pre-dotfiles-' "$DOTFILES/bootstrap.sh"
check "greentile: settings-override.json maps the 8 contract hotkeys (Cinnamon sibling-key shape)" \
    python3 -c '
import json, sys
o = json.load(open(sys.argv[1]))
want = {"swapLeftHotkey": "<Alt><Shift>h", "swapDownHotkey": "<Alt><Shift>j",
        "swapUpHotkey": "<Alt><Shift>k", "swapRightHotkey": "<Alt><Shift>l",
        "resizeWiderHotkey": "<Alt>equal", "resizeNarrowerHotkey": "<Alt>minus",
        "presetHotkey": "<Alt>x", "excludeHotkey": "<Alt>f"}
for k, v in want.items():
    e = o.get(k) or {}
    if e.get("default") != v or e.get("override-props") is not True:
        sys.exit("%s: %r" % (k, e))
' "$_GREENTILE/settings-override.json"
check_has "bootstrap: defines apply_greentile_bindings" '^apply_greentile_bindings\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: calls apply_greentile_bindings" '^[[:space:]]+apply_greentile_bindings$' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: defines _ensure_greentile_dir" '^_ensure_greentile_dir\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: calls _ensure_greentile_dir" '^[[:space:]]+_ensure_greentile_dir$' "$DOTFILES/bootstrap.sh"
check "bootstrap: _ensure_greentile_dir call precedes _stow_preflight" \
    bash -c 'a=$(grep -n "^[[:space:]]*_ensure_greentile_dir$" "$1" | head -1 | cut -d: -f1)
             b=$(grep -n "^[[:space:]]*_stow_preflight$" "$1" | head -1 | cut -d: -f1)
             [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]' _ "$DOTFILES/bootstrap.sh"
if [[ -z "${CI:-}" ]] && command -v gsettings >/dev/null 2>&1 \
    && gsettings list-schemas 2>/dev/null | grep -qx 'org.cinnamon.desktop.keybindings.wm'; then
    check "greentile live: Cinnamon bindings, workspaces and enable flag match the contract" \
        python3 -c '
import ast, subprocess, sys
wm = "org.cinnamon.desktop.keybindings.wm"
def get(schema, key):
    return subprocess.run(["gsettings", "get", schema, key], check=True,
                          capture_output=True, text=True).stdout.strip()
want = {
    "push-tile-left": ["<Alt>h"], "push-tile-down": ["<Alt>j"],
    "push-tile-up": ["<Alt>k"], "push-tile-right": ["<Alt>l"],
    "close": ["<Alt>q", "<Alt>F4"],
    "switch-monitor": ["<Alt><Control>h", "<Alt><Control>l", "<Super>p", "XF86Display"],
    "move-to-monitor-left": ["<Alt><Shift><Control>h"],
    "move-to-monitor-right": ["<Alt><Shift><Control>l"],
}
for i in range(1, 11):
    key = 0 if i == 10 else i
    want["switch-to-workspace-%d" % i] = ["<Alt>%s" % key]
    want["move-to-workspace-%d" % i] = ["<Alt><Shift>%s" % key]
bad = []
for k, v in want.items():
    got = ast.literal_eval(get(wm, k))
    if got != v:
        bad.append("%s: %r != %r" % (k, got, v))
if bad:
    sys.exit("; ".join(bad))
if get("org.cinnamon.desktop.wm.preferences", "num-workspaces") != "10":
    sys.exit("num-workspaces != 10")
if "greenTile@carsteneu" not in ast.literal_eval(get("org.cinnamon", "enabled-extensions")):
    sys.exit("greenTile@carsteneu not enabled")
'
else
    _skip "greentile live: Cinnamon workspaces + keybindings applied" "no Cinnamon session"
fi

# ── Cinnamon tablet/rotation (x13yg2) ───
_TABLET="$DOTFILES/hosts/x13yg2/tablet"
check "tablet: pen rotation script exists" test -x "$_TABLET/.local/bin/x13-pen-rotate"
check "tablet: pen rotation script parses (sh -n)" \
    sh -n "$_TABLET/.local/bin/x13-pen-rotate"
check_full "tablet: pen rotation script shellcheck clean as POSIX sh" \
    shellcheck -S warning -s sh "$_TABLET/.local/bin/x13-pen-rotate"
check "tablet: pen rotation maps orientations and follows the lock" bash -c '
    s="$1"; d=$(mktemp -d); trap "rm -rf \"$d\"" EXIT; mkdir "$d/bin"
    printf "#!/bin/sh\necho \"=== Has accelerometer (orientation: left-up, tilt: vertical)\"\necho \"    Accelerometer orientation changed: bottom-up\"\necho \"    Accelerometer orientation changed: right-up\"\necho \"    Accelerometer orientation changed: normal\"\n" > "$d/mon-all"
    printf "#!/bin/sh\necho \"=== Has accelerometer (orientation: right-up, tilt: vertical)\"\nsleep 0.4\n" > "$d/mon-one"
    printf "#!/bin/sh\ncase \"\$1\" in\n  get) echo \"\${LOCK_STATE-false}\" ;;\n  monitor) [ -n \"\$LOCK_DELAY\" ] && { sleep \"\$LOCK_DELAY\"; echo \"orientation-lock: \${LOCK_STATE-false}\"; }; exit 0 ;;\nesac\n" > "$d/bin/gsettings"
    printf "#!/bin/sh\necho \"\$2|\$4 \$5 \$6 \$7 \$8 \$9 \${10} \${11} \${12}\" >> \"\$XLOG\"\n" > "$d/bin/xinput"
    chmod +x "$d/bin/"* "$d/mon-all" "$d/mon-one"
    # (a) one matrix per orientation change, pen then eraser
    cp "$d/mon-all" "$d/bin/monitor-sensor"; : > "$d/log"
    XLOG="$d/log" PATH="$d/bin:$PATH" "$s"
    want="Wacom HID 5286 Pen stylus|0 -1 1 1 0 0 0 0 1
Wacom HID 5286 Pen eraser|0 -1 1 1 0 0 0 0 1
Wacom HID 5286 Pen stylus|-1 0 1 0 -1 1 0 0 1
Wacom HID 5286 Pen eraser|-1 0 1 0 -1 1 0 0 1
Wacom HID 5286 Pen stylus|0 1 0 -1 0 1 0 0 1
Wacom HID 5286 Pen eraser|0 1 0 -1 0 1 0 0 1
Wacom HID 5286 Pen stylus|1 0 0 0 1 0 0 0 1
Wacom HID 5286 Pen eraser|1 0 0 0 1 0 0 0 1"
    [ "$(cat "$d/log")" = "$want" ] || exit 1
    # (b) an orientation-lock line re-applies the cached orientation
    cp "$d/mon-one" "$d/bin/monitor-sensor"; : > "$d/log"
    XLOG="$d/log" LOCK_DELAY=0.2 LOCK_STATE=false PATH="$d/bin:$PATH" "$s"
    [ "$(wc -l < "$d/log")" -eq 4 ] || exit 1
    [ "$(grep -c "|0 1 0 -1 0 1 0 0 1\$" "$d/log")" -eq 4 ] || exit 1
    # (c) an unreadable lock counts as locked (fail closed)
    : > "$d/log"
    XLOG="$d/log" LOCK_DELAY=0.1 LOCK_STATE= PATH="$d/bin:$PATH" "$s"
    [ ! -s "$d/log" ]
' _ "$_TABLET/.local/bin/x13-pen-rotate"
check "tablet: pen rotation autostart entry exists" \
    test -f "$_TABLET/.config/autostart/x13-pen-rotate.desktop"
check_has "bootstrap: defines apply_tablet_settings" '^apply_tablet_settings\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: calls apply_tablet_settings" '^[[:space:]]+apply_tablet_settings$' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: tablet hook enables Cinnamon auto-rotation" 'orientation-lock false' "$DOTFILES/bootstrap.sh"

# ── Cinnamon screenshot → Flameshot (x13yg2) ───
check_has "bootstrap: defines apply_flameshot_bindings" \
    '^apply_flameshot_bindings\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: calls apply_flameshot_bindings" \
    '^[[:space:]]+apply_flameshot_bindings$' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: defines ensure_flameshot_autostart" \
    '^ensure_flameshot_autostart\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: calls ensure_flameshot_autostart" \
    '^[[:space:]]+ensure_flameshot_autostart$' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: flameshot hook clears the six Cinnamon screenshot media keys" \
    'window-screenshot-clip' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: flameshot gui clipboard mode pins --accept-on-select" \
    'flameshot gui -c --accept-on-select' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: flameshot autostart converges via flameshot's own command" \
    'flameshot config --autostart true' "$DOTFILES/bootstrap.sh"
check "flameshot: bindings converge, preserve unrelated customs and stay idempotent" bash -c '
    d=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
    mkdir -p "$d/bin" "$d/state"
    printf "#!/bin/sh\nexit 0\n" > "$d/bin/flameshot"; chmod +x "$d/bin/flameshot"
    cat > "$d/bin/gsettings" <<"STUB"
#!/bin/bash
set -e
if [ "$1" = list-schemas ]; then
    printf "%s\n" org.cinnamon.desktop.keybindings org.cinnamon.desktop.keybindings.media-keys org.cinnamon.desktop.keybindings.custom-keybinding
    exit 0
fi
action=$1; target=$2; key=$3; value=${4-}
case "$target" in
    *:*) schema=${target%%:*}; path=${target#*:} ;;
    *) schema=$target; path= ;;
esac
f="$STATE/$(printf "%s|%s|%s" "$schema" "$path" "$key" | tr "/:|" "___")"
case "$action" in
    get)
        if [ -f "$f" ]; then cat "$f"; else
            case "$key" in
                custom-list) printf "@as []" ;;
                binding) printf "[]" ;;
                *) printf "\047\047" ;;
            esac
        fi
        ;;
    set)
        printf "%s|%s|%s\n" "$schema" "$path" "$key" >> "$STATE/writes"
        printf "%s" "$value" > "$f"
        ;;
esac
STUB
    chmod +x "$d/bin/gsettings"
    sf() { printf "%s/state/%s" "$d" "$(printf "%s|%s|%s" "$1" "$2" "$3" | tr "/:|" "___")"; }
    q=$(printf "\047")
    ck=org.cinnamon.desktop.keybindings.custom-keybinding
    mk=org.cinnamon.desktop.keybindings.media-keys
    printf "[${q}custom0${q}]" > "$(sf org.cinnamon.desktop.keybindings "" custom-list)"
    p0=/org/cinnamon/desktop/keybindings/custom-keybindings/custom0/
    printf "${q}User thing${q}" > "$(sf "$ck" "$p0" name)"
    printf "[${q}<Super>t${q}]" > "$(sf "$ck" "$p0" binding)"
    printf "${q}true${q}" > "$(sf "$ck" "$p0" command)"
    warn() { printf "WARN: %s\n" "$*" >&2; }
    eval "$(sed -n "/^apply_flameshot_bindings()/,/^}/p" "$1")"
    STATE="$d/state" PATH="$d/bin:$PATH" apply_flameshot_bindings
    first=$(cat "$(sf org.cinnamon.desktop.keybindings "" custom-list)")
    STATE="$d/state" PATH="$d/bin:$PATH" apply_flameshot_bindings
    second=$(cat "$(sf org.cinnamon.desktop.keybindings "" custom-list)")
    want="[\"custom0\", \"custom1\", \"custom2\", \"custom3\", \"custom4\", \"custom5\", \"custom6\"]"
    [ "$first" = "$want" ] || { echo "first list: $first"; exit 1; }
    [ "$second" = "$want" ] || { echo "second list: $second"; exit 1; }
    [ "$(cat "$(sf "$ck" "$p0" name)")" = "${q}User thing${q}" ] || exit 1
    [ "$(cat "$(sf "$ck" "$p0" binding)")" = "[${q}<Super>t${q}]" ] || exit 1
    [ "$(cat "$(sf "$ck" "$p0" command)")" = "${q}true${q}" ] || exit 1
    i=1
    for spec in "Print|flameshot full|flameshot full screen" \
        "<Shift>Print|flameshot gui|flameshot gui" \
        "<Control>Print|flameshot full -c|flameshot full to clipboard" \
        "<Control><Shift>Print|flameshot gui -c --accept-on-select|flameshot gui to clipboard" \
        "<Alt>Print|flameshot gui|flameshot window (gui fallback)" \
        "<Control><Alt>Print|flameshot gui -c --accept-on-select|flameshot window to clipboard (gui fallback)"; do
        IFS="|" read -r bind cmd name <<< "$spec"
        p="/org/cinnamon/desktop/keybindings/custom-keybindings/custom$i/"
        [ "$(cat "$(sf "$ck" "$p" name)")" = "${q}${name}${q}" ] || exit 1
        [ "$(cat "$(sf "$ck" "$p" binding)")" = "[${q}${bind}${q}]" ] || exit 1
        [ "$(cat "$(sf "$ck" "$p" command)")" = "${q}${cmd}${q}" ] || exit 1
        i=$((i + 1))
    done
    for key in screenshot screenshot-clip area-screenshot area-screenshot-clip window-screenshot window-screenshot-clip; do
        [ "$(cat "$(sf "$mk" "" "$key")")" = "[]" ] || exit 1
    done
    # Drift repair: the list is unchanged but a binding changed, so Cinnamon
    # only hears about it if custom-list is toggled through empty.
    : > "$d/state/writes"
    p1=/org/cinnamon/desktop/keybindings/custom-keybindings/custom1/
    printf "[]" > "$(sf "$ck" "$p1" binding)"
    STATE="$d/state" PATH="$d/bin:$PATH" apply_flameshot_bindings
    [ "$(cat "$(sf "$ck" "$p1" binding)")" = "[${q}Print${q}]" ] || exit 1
    [ "$(cat "$(sf org.cinnamon.desktop.keybindings "" custom-list)")" = "$want" ] || exit 1
    [ "$(grep -c "|custom-list$" "$d/state/writes")" -eq 2 ] || exit 1
' _ "$DOTFILES/bootstrap.sh"
if [[ -z "${CI:-}" ]] && command -v gsettings >/dev/null 2>&1 \
    && command -v flameshot >/dev/null 2>&1 \
    && gsettings list-schemas 2>/dev/null | grep -qx 'org.cinnamon.desktop.keybindings'; then
    check "flameshot live: screenshot media keys cleared and Print combos map to flameshot" \
        python3 -c '
import ast, subprocess, sys
mk = "org.cinnamon.desktop.keybindings.media-keys"
kb = "org.cinnamon.desktop.keybindings"
ck = "org.cinnamon.desktop.keybindings.custom-keybinding"
path = "/org/cinnamon/desktop/keybindings/custom-keybindings/%s/"
def get(*args):
    return subprocess.run(["gsettings", "get", *args], check=True,
                          capture_output=True, text=True).stdout.strip()
def arr(v):  # gsettings prints empty arrays as "@as []", not valid Python
    return ast.literal_eval(v[4:] if v.startswith("@as ") else v)
for k in ["screenshot", "screenshot-clip", "area-screenshot", "area-screenshot-clip",
          "window-screenshot", "window-screenshot-clip"]:
    if arr(get(mk, k)) != []:
        sys.exit("media key %s not cleared: %s" % (k, get(mk, k)))
want = {
    "flameshot full screen": (["Print"], "flameshot full"),
    "flameshot gui": (["<Shift>Print"], "flameshot gui"),
    "flameshot full to clipboard": (["<Control>Print"], "flameshot full -c"),
    "flameshot gui to clipboard": (["<Control><Shift>Print"], "flameshot gui -c --accept-on-select"),
    "flameshot window (gui fallback)": (["<Alt>Print"], "flameshot gui"),
    "flameshot window to clipboard (gui fallback)": (["<Control><Alt>Print"], "flameshot gui -c --accept-on-select"),
}
got = {}
for i in arr(get(kb, "custom-list")):
    p = ck + ":" + (path % i)
    got[ast.literal_eval(get(p, "name"))] = (
        ast.literal_eval(get(p, "binding")), ast.literal_eval(get(p, "command")))
for name, expect in want.items():
    if got.get(name) != expect:
        sys.exit("%s: %r != %r" % (name, got.get(name), expect))
'
else
    _skip "flameshot live: Cinnamon screenshot keybindings applied" \
        "no Cinnamon session with flameshot"
fi

if [[ -z "${CI:-}" ]] && [[ "$(uname -s)" == "Linux" ]] && command -v flameshot >/dev/null 2>&1; then
    check "flameshot live: autostart entry written by flameshot itself" \
        test -f "$HOME/.config/autostart/Flameshot.desktop"
else
    _skip "flameshot live: autostart entry present" "no Linux flameshot install"
fi

_TAILSCALE_SYSTRAY="$DOTFILES/os/linux/tailscale/.config/autostart/tailscale-systray.desktop"
check "os/linux: tailscale systray autostart entry exists" \
    test -f "$_TAILSCALE_SYSTRAY"
check_has "os/linux: tailscale systray autostart runs 'tailscale systray'" \
    '^Exec=/usr/bin/tailscale systray$' "$_TAILSCALE_SYSTRAY"
check_has "os/linux: tailscale systray autostart enabled" \
    '^X-GNOME-Autostart-enabled=true$' "$_TAILSCALE_SYSTRAY"

check "os/wsl/gnupg: pinentry-wsl.sh is executable" \
    test -x "$DOTFILES/os/wsl/gnupg/.gnupg/pinentry-wsl.sh"

check "os/wsl/windows/wsl.conf exists" \
    test -f "$DOTFILES/os/wsl/windows/wsl.conf"

check_has "bootstrap: WSL calls os/wsl/up.sh" \
    'os/wsl/up.sh' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: os/wsl stow is explicit (git gnupg alacritty paseo)" \
    'stow_dir.*os/wsl.*git gnupg alacritty paseo' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: WSL stows paseo from os/linux" \
    'stow_dir.*os/linux.*paseo' "$DOTFILES/bootstrap.sh"
# The update path on every machine is "run bootstrap": so it must RESTOW (a file
# added to a package is otherwise never linked) and dry-run first (an existing target
# is then reported instead of leaving a half-applied layer). Both were load-bearing
# the week a completion and a bin script landed in already-stowed packages.
check_has "bootstrap: stows with --restow, so new package files get linked" \
    'stow --restow --no-folding' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: dry-runs stow to catch conflicts before touching \$HOME" \
    'stow -n --no-folding' "$DOTFILES/bootstrap.sh"

# WSL host dirs hold only bare files (.wslconfig). Stow packages for the WSL
# platform live in os/wsl (alacritty); Windows-side app configs live in
# os/wsl/windows (komorebi, pushed by up.sh). No current host is WSL (x1eg2
# moved to native Pop!_OS), so this stays vacuous-green until one returns.
check "hosts with .wslconfig hold no stow packages (WSL platform configs live in os/wsl)" \
    bash -c 'for f in "$1"/hosts/*/.wslconfig; do [ -e "$f" ] || continue; d=${f%/.wslconfig}; find "$d" -mindepth 1 -maxdepth 1 -type d | grep -q . && exit 1; done; exit 0' _ "$DOTFILES"


# =============================================================================
# 3. CONFIG PARSABILITY  [GREEN]
# =============================================================================
section "Config parsability  [GREEN]"

# tmux: start a server against the config in an isolated socket, then kill it.
# Parse with both the PATH tmux and (when present) the system tmux — WSL's apt
# tmux 3.4 predates extended-keys-format, so the config must stay valid there.
# Cleanup uses the same binary that started the server (client/server protocol
# versions must match, or kill-server silently fails and strands the socket).
for _tm in tmux /usr/bin/tmux; do
    if command -v "$_tm" >/dev/null 2>&1; then
        _label="$_tm"
        [ "$_tm" = tmux ] && _label="tmux (PATH)"
        check "tmux: config parses without errors [$_label]" bash -c "
            '$_tm' -L dotfiles_check \
                 -f '$DOTFILES/base/tmux/.config/tmux/tmux.conf' \
                 start-server 2>/dev/null
            rc=\$?
            '$_tm' -L dotfiles_check kill-server 2>/dev/null || true
            exit \$rc
        "
    fi
done
unset _tm _label

# git: 'config -l' exits 128 on malformed files
check "git: .gitconfig is parseable" \
    git config --file "$DOTFILES/base/git/.gitconfig" -l

# fish: parse-only check (skipped if fish is not installed)
FISH_CFG="$DOTFILES/base/fish/.config/fish/config.fish"
if command -v fish >/dev/null 2>&1; then
    check "fish: config.fish parses" fish --no-execute "$FISH_CFG"
    while IFS= read -r -d '' _cf; do
        check "fish: ${_cf#"$DOTFILES/"} parses" fish --no-execute "$_cf"
    done < <(find "$DOTFILES/base/fish" "$DOTFILES/hosts" -path '*conf.d*' -name '*.fish' -print0 2>/dev/null)
else
    _skip "fish: config.fish parses" "fish not installed"
fi

# fish's own embedded scripts execute `true`/`false` BY NAME — `if $flag`, where
# $flag holds the string "false" — so a host-local definition of either inverts fish's
# internals: `~/.config/fish/functions/false.fish` (return 0) broke theme application
# and blanked every fish_color_* (docs/GOTCHAS.md → fish). Only those two names are
# checked; wrapping a builtin such as `cd` is a legitimate thing for a user to do.
# Machine-only: CI has no live ~/.config/fish.
if [[ -z "${CI:-}" ]] && command -v fish >/dev/null 2>&1; then
    _shadowed=
    for _fn in true false; do
        for _dir in "$HOME/.config/fish/functions" "$HOME/.config/fish/conf.d"; do
            if [[ -e "$_dir/$_fn.fish" ]]; then
                _shadowed="$_shadowed $_dir/$_fn.fish"
            fi
        done
        if [[ -f "$HOME/.config/fish/config.fish" ]] \
            && grep -qEs "^(function|alias)[[:space:]]+$_fn([[:space:]]|$)" \
                "$HOME/.config/fish/config.fish"; then
            _shadowed="$_shadowed ~/.config/fish/config.fish($_fn)"
        fi
    done
    check "fish: no host-local override of true/false${_shadowed:+ — found:$_shadowed}" \
        test -z "$_shadowed"
else
    _skip "fish: no host-local override of true/false" "CI environment or fish not installed"
fi


# =============================================================================
# 4. REPOSITORY STRUCTURE
# =============================================================================
section "Repository structure  [GREEN]"

# Every platform needs its os/ directory
check "os/wsl/ directory exists" \
    test -d "$DOTFILES/os/wsl"

# The machine running check.sh must have a matching host directory.
# Skipped in CI: the runner hostname is ephemeral and has no host config.
HOST="$(hostname -s | tr '[:upper:]' '[:lower:]')"
if [[ -z "${CI:-}" ]]; then
    check "hosts/$HOST/ exists for current machine ($HOST)" \
        test -d "$DOTFILES/hosts/$HOST"
else
    _skip "hosts/$HOST/ exists for current machine ($HOST)" "CI environment"
fi

# =============================================================================
# ── dangling stow links ──────────────────────────────────────────────────────
# stow cannot unstow a symlink whose target was deleted from its package, so a
# removed dotfile strands a dangling link in $HOME — and a dangling plugin
# symlink breaks lazy.nvim on every nvim start. bootstrap prunes these; this
# asserts the machine is clean. Machine-only: CI has no stowed $HOME.
section "Dangling stow links"

# <repo> <root[:depth]>… — print "<link>\t<target>" for each dangling symlink
# under those roots whose target lands inside <repo>. A parameterised function so
# the fixture below drives the SAME resolution over a throwaway tree.
_dangling_links() {
    local repo="$1" _entry _root _l _t _dir
    local -a _find
    shift
    for _entry in "$@"; do
        _root="${_entry%:*}"
        [[ -d "$_root" ]] || continue
        if [[ "${_entry##*:}" == 1 ]]; then
            _find=(find "$_root" -maxdepth 1 -type l)
        else
            _find=(find "$_root" -type l)
        fi
        while IFS= read -r _l; do
            # Portable dangling test: macOS find has no -xtype (and with stderr
            # discarded it silently matches nothing, i.e. a false negative).
            [[ -L "$_l" && ! -e "$_l" ]] || continue
            _t="$(readlink "$_l")" || continue
            # Resolve the target LEXICALLY against the link's real directory.
            # Following it with `cd` failed whenever the target's directory was
            # gone too — which is the usual shape after a package move (nothing
            # keeps an empty dir alive), so such a link read as "not our link".
            _dir="$(cd "$(dirname "$_l")" 2>/dev/null && pwd)" || continue
            _dir="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(sys.argv[1], sys.argv[2])))' \
                "$_dir" "$_t")" || continue
            [[ "$_dir" == "$repo"/* ]] && printf '%s\t%s\n' "$_l" "$_t"
        done < <("${_find[@]}" 2>/dev/null)
    done
}

if [[ -n "${CI:-}" ]]; then
    _skip "no dangling symlinks into the repo" "CI environment"
else
    _dangling=0
    # <root>:<depth> — depth 0 is recursive. ~/.pi and ~/.agents are stow targets
    # too: deleting a file from base/pi or base/skills strands its link there
    # (stow --restow keeps it), which is what the wrap-up skill-to-prompt move did.
    # ~/.pi is walked at depth 1 plus its four stowed agent subdirs because
    # install/, sessions/ and cache/ are runtime state and a recursive find over
    # them takes minutes.
    while IFS=$'\t' read -r _l _t; do
        [[ -n "$_l" ]] || continue
        _dangling=$((_dangling + 1))
        printf '      %s -> %s\n' "${_l#"$HOME"/}" "$_t"
    done < <(_dangling_links "$DOTFILES" "$HOME/.config:0" "$HOME/bin:0" "$HOME/.local/bin:0" \
                 "$HOME/.ssh:0" "$HOME/.agents:0" "$HOME/.hypa-pi:0" \
                 "$HOME/.pi/agent/skills:0" "$HOME/.pi/agent/prompts:0" \
                 "$HOME/.pi/agent/agents:0" "$HOME/.pi/agent/extensions:0" \
                 "$HOME/.pi:1" "$HOME/.pi/agent:1")
    if [[ $_dangling -eq 0 ]]; then
        _ok "no dangling symlinks into the repo"
    else
        _fail "no dangling symlinks into the repo ($_dangling found — bootstrap prunes these)"
    fi
fi

# The scan is only as good as that resolution step, and the case it exists for is
# exactly the one `cd`-ing into the target skips: a moved package leaves no target
# directory behind, so resolution fails before anything is compared and the link
# goes unreported. Throwaway tree, plus a dangling link OUTSIDE the repo that must
# not count — a blind spot and an over-eager rewrite are both red.
_dl_tmp="$(mktemp -d)"
mkdir -p "$_dl_tmp/home/.pi/agent/extensions/modes" "$_dl_tmp/repo/base"
# Relative target, the shape stow itself writes.
ln -s "../../../../../repo/base/pi/.pi/agent/extensions/modes/index.ts" \
    "$_dl_tmp/home/.pi/agent/extensions/modes/index.ts"
ln -s "$_dl_tmp/outside/still-gone.ts" "$_dl_tmp/home/.pi/agent/extensions/outside.ts"
export -f _dangling_links
check "dangling stow links: a link counts when its target directory is gone (and only inside the repo)" \
    bash -c 'out=$(_dangling_links "$2" "$1/.pi/agent/extensions:0")
             [ -n "$out" ] && [ "$(printf "%s\n" "$out" | grep -c .)" = 1 ] &&
                 grep -q "extensions/modes/index.ts" <<<"$out"' \
    _ "$_dl_tmp/home" "$_dl_tmp/repo"
rm -rf "$_dl_tmp"

# Bootstrap's own pruner had the same blind spot in the opposite direction: it
# resolved the target's PARENT with `cd`, so a deleted directory left the link
# behind instead of removing it. Extract the function (bootstrap runs main on
# source) and run it on a throwaway tree.
_PRUNE_FN=$(mktemp)
_PRUNE_TMP=$(mktemp -d)
awk '/^_prune_dangling_stow_links\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_PRUNE_FN"
check_full "bootstrap: _prune_dangling_stow_links removes links whose target directory is gone" bash -c '
    fn="$1"; tmp="$2"
    log() { :; }; warn() { :; }
    . "$fn"
    HOME="$tmp/home"; DOTFILES="$tmp/repo"
    PATH="${_MISE_REAL_BINS:+$_MISE_REAL_BINS:}$PATH"
    export HOME DOTFILES PATH
    mkdir -p "$HOME/.config" "$DOTFILES/base"
    ln -s "../../repo/base/gone-dir/x.fish" "$HOME/.config/stale-dir.fish"
    ln -s "../../repo/base/gone-file.fish" "$HOME/.config/stale-file.fish"
    ln -s "$tmp/outside/missing/keep.fish" "$HOME/.config/outside.fish"
    _prune_dangling_stow_links
    [ ! -L "$HOME/.config/stale-dir.fish" ] || exit 1
    [ ! -L "$HOME/.config/stale-file.fish" ] || exit 2
    [ -L "$HOME/.config/outside.fish" ] || exit 3
' _ "$_PRUNE_FN" "$_PRUNE_TMP"
rm -rf "$_PRUNE_FN" "$_PRUNE_TMP"

# 5. FISH CONFIG
# =============================================================================
section "Fish config  [GREEN]"

check_not \
    "config.fish: Fisher URL is not the deprecated git.io shortlink" \
    'git\.io/fisher' \
    "$FISH_CFG"

check_not \
    "config.fish: gpg-connect-agent not called before interactive guard" \
    'gpg-connect-agent' \
    <(awk '/is-interactive/{exit} {print}' "$FISH_CFG")

check_has \
    "config.fish: mise activate is present" \
    'mise activate' \
    "$FISH_CFG"

# ssh-agent conf.d: one shared agent on a fixed socket, skipped when the
# platform already provides one (macOS launchd).
AGENT_CFG="$DOTFILES/base/fish/.config/fish/conf.d/ssh-agent.fish"

check "fish: ssh-agent conf.d exists" \
    test -f "$AGENT_CFG"

check_has \
    "ssh-agent.fish: skipped when platform provides an agent" \
    'not set -q SSH_AUTH_SOCK' \
    "$AGENT_CFG"

check_has \
    "ssh-agent.fish: fixed socket path enables cross-shell reuse" \
    'agent\.sock' \
    "$AGENT_CFG"

check_has \
    "ssh-agent.fish: alive-but-empty agent is adopted (probe != 2)" \
    'probe -ne 2' \
    "$AGENT_CFG"

check_has \
    "ssh-agent.fish: started agent is disowned so fish does not warn on exit" \
    'disown' \
    "$AGENT_CFG"

# PiG reaches pi's state dir only through this one shell-local export, so it is
# asserted as CONTENT rather than "a file exists": any other value (0, true, the
# empty string) leaves PiG on its own ~/.pig/agent — different settings, an unseeded
# trust store, and none of the extensions this repo ships — with nothing reporting
# an error. Deliberately in conf.d/ and never in ~/.pi/agent/settings.json: settings
# travel with the shared dir, so a value there would follow the rollback binary too.
_PIG_CONFD="$DOTFILES/base/fish/.config/fish/conf.d/pig.fish"
check "pig.fish: exactly one line, set -gx PIG_USE_PI_DIRS 1" \
    bash -c 'test "$(grep -cE "^set -gx PIG_USE_PI_DIRS 1$" "$1")" = 1 &&
             test "$(grep -cE "PIG_USE_PI_DIRS" "$1")" = 1' _ "$_PIG_CONFD"
# conf.d/* is an ALLOWLIST in .gitignore, so the file is invisible (and never
# committed) unless it is re-included — the trap that cost a conf.d/mise.fish.
check_has "gitignore: conf.d/pig.fish is re-included (conf.d/* is an allowlist)" \
    '^!base/fish/\.config/fish/conf\.d/pig\.fish$' "$DOTFILES/.gitignore"


# =============================================================================
# 6. TMUX CONFIG
# =============================================================================
section "Tmux config  [GREEN]"

TMUX_CFG="$DOTFILES/base/tmux/.config/tmux/tmux.conf"

check_has \
    "tmux: clipboard has platform guard (if-shell Darwin)" \
    'if-shell.*Darwin' \
    "$TMUX_CFG"
check_has "tmux: clipboard tests Wayland per copy (sh -c, literal \$WAYLAND_DISPLAY)" \
    'sh -c "if \[ -n \\"\$WAYLAND_DISPLAY\\" \].*exec wl-copy' "$TMUX_CFG"

# Tombstone: extended-keys-format only exists in tmux >= 3.5 (WSL's apt tmux
# 3.4 predates it). It was removed in 5f629b2 ("fix(tmux): invalid option") and
# re-added bare in cff3f3a — twice bitten. The set must stay gated behind the
# option-table probe: no bare set, probe present.
check_not "tmux: extended-keys-format NOT set bare (must be version-gated)" \
    '^set -g extended-keys-format' \
    "$TMUX_CFG"
check_has "tmux: extended-keys-format gated behind option probe (>= 3.5)" \
    'show-options -s extended-keys-format' \
    "$TMUX_CFG"


# =============================================================================
# 7. GIT CONFIG
# =============================================================================
section "Git config  [GREEN]"

# The GCM helper path contains a space; unquoted it splits at runtime
# ('/mnt/c/Program: No such file or directory'). Must use ! + \" quoting.
check_has \
    'gitconfig-wsl: credential helper is shell-quoted (space in Program Files)' \
    'helper = !\\"' \
    "$DOTFILES/os/wsl/git/.gitconfig-wsl"

# Windows-side git config (os/wsl/windows/git/.gitconfig) — pushed to
# %USERPROFILE%\.gitconfig by up.sh.  Must stay in lockstep with base for
# the identity / signing blocks; the WSL-only and Linux-only blocks from
# base are dropped here (asserted absent so they can't creep back).
WIN_GITCFG="$DOTFILES/os/wsl/windows/git/.gitconfig"
check "win-git: .gitconfig exists and is parseable" \
    test -f "$WIN_GITCFG" && \
    git config --file "$WIN_GITCFG" -l
check_has \
    'win-git: user.signingkey matches base (GPG key parity)' \
    'signingkey = 0xC5DD84D8355A209D' \
    "$WIN_GITCFG"
check_has \
    'win-git: commit.gpgSign = true (parity with base)' \
    'gpgSign = true' \
    "$WIN_GITCFG"
check_has \
    'win-git: gpg.program is absolute (Windows has no /usr/bin on PATH)' \
    'program = C:/Program Files/GnuPG/bin/gpg.exe' \
    "$WIN_GITCFG"
check_not \
    'win-git: no WSL-only [include] path = ~/.gitconfig-wsl' \
    '^path = ~/\.gitconfig-wsl' \
    "$WIN_GITCFG"
check_not \
    'win-git: no Linux-only etckeeper includeIf' \
    '^gitdir:/etc/' \
    "$WIN_GITCFG"
check_not \
    'win-git: no delta pager (delta not installed on Windows)' \
    '^pager = delta' \
    "$WIN_GITCFG"
check_not \
    'win-git: no LFS filter (git-lfs not installed on Windows; required=true breaks clones)' \
    '^\[filter "lfs"\]' \
    "$WIN_GITCFG"
check_has \
    'up.sh: Windows .gitconfig install present' \
    'WIN_GITCFG_SRC' \
    "$DOTFILES/os/wsl/up.sh"
check_has \
    'up.sh: GPG signing subkey exported from WSL to Windows' \
    'export-secret-subkeys' \
    "$DOTFILES/os/wsl/up.sh"
check_has \
    'winget.txt: Gpg4win present (Windows-side GPG GUI for commit signing)' \
    'GnuPG.Gpg4win' \
    "$DOTFILES/os/wsl/windows/winget.txt"

# SSH private keys are per-device: the repo ships ~/.ssh/config.d only. The old
# secrets/ssh/ tree was defunct and removed — keep key material out of the repo.
check "ssh: no private key tree tracked in the repo" \
    test ! -e "$DOTFILES/secrets/ssh"

# SSH config must not contain duplicate Host stanzas
check "ssh/config.d/lan.conf: no duplicate Host entries" bash -c "
    dupes=\$(grep -hE '^Host ' '$DOTFILES/base/ssh/.ssh/config.d/lan.conf' \
        | awk '{print \$2}' | sort | uniq -d)
    [[ -z \"\$dupes\" ]]
"


# =============================================================================
# 8. NEOVIM
# =============================================================================
section "Neovim  [GREEN]"

LSPCFG="$DOTFILES/base/nvim/.config/nvim/lua/plugins/lspconfig.lua"

check_has \
    "nvim: lazydev.nvim is referenced in lspconfig" \
    'lazydev' \
    "$LSPCFG"


# =============================================================================
# 9. ALACRITTY
# =============================================================================
section "Alacritty  [GREEN]"

check_has \
    "alacritty (linux): config uses 'import' for shared base" \
    '^import' \
    "$DOTFILES/os/linux/alacritty/.config/alacritty/alacritty.toml"

check_has \
    "alacritty (mbpm3): config uses 'import' for shared base" \
    '^import' \
    "$DOTFILES/hosts/mbpm3/alacritty/.config/alacritty/alacritty.toml"

check_has \
    "alacritty (wsl platform): config uses 'import' for shared base" \
    '^import' \
    "$DOTFILES/os/wsl/alacritty/.config/alacritty/alacritty.toml"

check "alacritty (wsl platform): stow package exists" \
    test -d "$DOTFILES/os/wsl/alacritty"

check_has "up.sh: alacritty falls back to os/wsl platform config" \
    'ALACRITTY_PLATFORM' "$DOTFILES/os/wsl/up.sh"

check "komorebi: default config exists in os/wsl/windows" \
    test -f "$DOTFILES/os/wsl/windows/komorebi/config.json"

check "komorebi: default config is valid JSON" \
    python3 -m json.tool "$DOTFILES/os/wsl/windows/komorebi/config.json"

check "x1eg2: no .wslconfig (Windows wiped; Pop!_OS native Linux)" \
    test ! -e "$DOTFILES/hosts/x1eg2/.wslconfig"

check "komorebi: default whkdrc exists in os/wsl/windows" \
    test -f "$DOTFILES/os/wsl/windows/komorebi/whkdrc"


check_has "up.sh: komorebi config installation present" \
    'KOMOREBI' "$DOTFILES/os/wsl/up.sh"

check_has "up.sh: whkdrc installation present" \
    'whkdrc' "$DOTFILES/os/wsl/up.sh"

check "alacritty: base.toml exists in base/alacritty" \
    test -f "$DOTFILES/base/alacritty/.config/alacritty/base.toml"

# ── AeroSpace (macOS tiling WM, komorebi counterpart) ────────────────────
check "aerospace: config exists" \
    test -f "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: start-at-login enabled" \
    'start-at-login = true' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: alt-q close (aligned with komorebi)" \
    'alt-q = .close.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: alt-h/j/k/l focus (consistent with komorebi)" \
    'alt-h = .focus left.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: alt-shift-h/j/k/l move (consistent with komorebi)" \
    'alt-shift-h = .move left.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: alt-1-0 workspace (consistent with komorebi)" \
    'alt-1 = .workspace 1.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: alt-shift-1-0 move-to-workspace (consistent with komorebi)" \
    'alt-shift-1 = .move-node-to-workspace 1.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: alt-minus/equal resize (consistent with komorebi)" \
    'alt-minus = .resize smart' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "whkdrc: alt-minus resize (aligned with aerospace)" \
    'komorebic resize \-50' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

check_has "whkdrc: alt-equal resize (aligned with aerospace)" \
    'komorebic resize \+50' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

# alt-tab: both platforms do workspace back-and-forth
check_has "aerospace: alt-tab = workspace-back-and-forth" \
    'alt-tab = .workspace-back-and-forth.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "whkdrc: alt-tab = focus-last-workspace (aligned with AeroSpace back-and-forth)" \
    'focus-last-workspace' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

check_has "aerospace: alt-shift-tab move-workspace-to-monitor" \
    'alt-shift-tab' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

# Workspace 8-10 reachable on both platforms
check_has "aerospace: alt-8 workspace 8" \
    'alt-8 = .workspace 8.' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "whkdrc: alt-8 = focus-workspace 7" \
    'alt \+ 8.*focus-workspace 7' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

# No redundant j/k monitor bindings in whkdrc (they duplicated h/l on horizontal setup)
check_not "whkdrc: no alt-ctrl-j/k monitor bindings (removed as redundant)" \
    'alt \+ ctrl \+ [jk].*cycle-monitor' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

# move-to-monitor is directional (not all-same-no-args)
check_has "whkdrc: alt-shift-ctrl-h sends to monitor 0" \
    'move-to-monitor 0' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

check_has "whkdrc: alt-shift-ctrl-l sends to monitor 1" \
    'move-to-monitor 1' "$DOTFILES/os/wsl/windows/komorebi/whkdrc"

# No duplicate layout bindings in AeroSpace
check_not "aerospace: no duplicate alt-slash layout binding" \
    'alt-slash' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_not "aerospace: no duplicate alt-comma layout binding" \
    'alt-comma' "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: workspace 1-5 → U2722DE / LS27C31x / main" \
    "'U2722DE', 'LS27C31x'" "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

check_has "aerospace: workspace 6-10 → S2421HN / built-in / main" \
    "'S2421HN', 'built-in'" "$DOTFILES/hosts/mbpm3/aerospace/.config/aerospace/aerospace.toml"

# Komorebi OS default: consistent BSP layout, no per-workspace layout variety
check_not "komorebi (os/wsl): no per-workspace layout variety (all BSP)" \
    'VerticalStack\|HorizontalStack\|Rows\|Grid\|UltrawideVerticalStack\|RightMainVerticalStack' \
    "$DOTFILES/os/wsl/windows/komorebi/config.json"

# Float rules: brave/obsidian float on Windows (kept from host config promotion; AeroSpace
# on macOS does not have explicit float rules for these, so they tile there by default).
check_has "komorebi (os/wsl): brave.exe in float_rules (upstream promoted from host)" \
    'brave\.exe' "$DOTFILES/os/wsl/windows/komorebi/config.json"

check_has "komorebi (os/wsl): obsidian.exe in float_rules (upstream promoted from host)" \
    'obsidian\.exe' "$DOTFILES/os/wsl/windows/komorebi/config.json"

# Flameshot casing consistent
check_has "komorebi (os/wsl): Flameshot.exe uppercase F (correct Windows exe name)" \
    'Flameshot\.exe' "$DOTFILES/os/wsl/windows/komorebi/config.json"


# =============================================================================
# 10. MISE  [GREEN]
# =============================================================================
section "Mise config  [GREEN]"

MISE_CFG="$DOTFILES/base/mise/.config/mise/config.toml"

check "mise: config.toml exists in base/mise stow package" \
    test -f "$MISE_CFG"

# The non-comment assignment lines of one tool's table. A key written after a
# table header belongs to THAT table in TOML, so this is the whole entry — which
# is what lets the assertions below tell "python sets a postinstall" from "some
# postinstall sits somewhere in the file".
_table_block() {
    awk -v hdr="$1" '/^\[/ { tbl = ($0 == hdr); next }
         tbl && !/^[[:space:]]*(#|$)/' "$MISE_CFG"
}

check_has "mise: neovim is managed by mise (not snap/apt)" \
    'neovim' "$MISE_CFG"

check_has "mise: fzf is managed by mise" \
    'fzf' "$MISE_CFG"

check_has "mise: node runtime is declared" \
    'node' "$MISE_CFG"

# The declaration SITE is what is asserted, not the string: a broken pin or an
# entry moved under another tool's table header still greps. python is a table (not
# `python = "3.12.13"`) because it carries a postinstall, so its keys are matched
# inside that table — a `postinstall` floating under some other tool is not one.
check_has "mise: python runtime is declared as a tool table" \
    '^\[tools\.python\]$' "$MISE_CFG"
check_has "mise: python is pinned to an exact x.y.z" \
    '^version[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"$' <(_table_block '[tools.python]')
# That postinstall is the only thing installing the interpreter's shared package
# list (libtmux, for tmux-window-name), so it must not vanish silently.
check_has "mise: python carries the postinstall that installs its package list" \
    '^postinstall[[:space:]]*=[[:space:]]*"python -m pip install -r ~/\.config/mise/default-python-packages"$' \
    <(_table_block '[tools.python]')

# mise deprecates `{python,node}.default_packages_file` (warned from 2026.11,
# removed in 2027.11.0): python carries a tool-level postinstall, node needs no
# package list (every global npm tool is an npm: entry). Tombstoned in the global
# config AND in every host layer (~/.mise.toml is a live mise config too).
# `grep -q` must answer "no match" (1) and nothing else: 0 is the setting coming
# back, 2 an unreadable file that would otherwise read as clean.
_mise_configs=("$MISE_CFG")
for _f in "$DOTFILES"/hosts/*/mise/.mise.toml; do
    [[ -e "$_f" ]] && _mise_configs+=("$_f")
done
check "mise: the deprecated default_packages_file settings never come back" \
    bash -c 'for f; do grep -q "default_packages_file" "$f"; [ $? -eq 1 ] || exit 1; done' \
    _ "${_mise_configs[@]}"

check_has "mise: tmux is managed by mise (not apt/brew)" \
    '^tmux ' "$MISE_CFG"

check_has "mise: sesh managed by mise (github backend)" \
    'github:joshmedeski/sesh' "$MISE_CFG"

check_has "mise: lf managed by mise (github backend)" \
    'github:gokcehan/lf' "$MISE_CFG"

# DeepFilterNet's release asset is a bare binary named `deep-filter-<version>`, so
# without `bin` the shim itself carries the version and dies on every upgrade.
check_has "mise: DeepFilterNet's binary is named deep-filter, not deep-filter-<version>" \
    'bin[[:space:]]*=[[:space:]]*"deep-filter"' "$MISE_CFG"

# mise removed the `ubi` backend in 2026.11.14+; a config naming a ubi: tool fails
# every `mise install` with "the ubi backend was removed from mise" and warns on
# every shell prompt. All four tools moved to `github:` (same owner/repo, no
# options needed), so the backend name must never come back.
check_not "mise: the removed ubi backend is tombstoned" \
    'ubi:' "$MISE_CFG"

# ── PiG (the harness this repo provisions) ────────────────────────────────
# PiG is the ONE harness mise owns, and unlike every neighbour it is pinned to an
# exact version: an upgrade swaps the harness under the prompts this repo ships, so
# the pin may only move in a reviewable commit paired with the pi-smoke /
# PROMPT-EVAL pass (`agents-update` runs `mise upgrade --bump` and the diff IS the
# review). `latest` here would move it silently on the next `mise upgrade`, which is
# why the pin is matched as x.y.z specifically rather than as "a version string".
_pig_table_block() {
    _table_block '[tools."github:MichaelKinsy/PiG"]'
}
check_has "mise: PiG is declared as a github table entry" \
    '^\[tools\."github:MichaelKinsy/PiG"\]$' "$MISE_CFG"
# The entry's own assignment lines. A key written after a table header belongs to
# THAT table in TOML, so this block is the whole entry — which is what makes the
# assertions below precise (the pin is the only key, and nothing else nested in).
check_has "mise: the PiG pin is an exact x.y.z" \
    '^version[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"$' <(_pig_table_block)
check_not "mise: the PiG pin never floats on latest" \
    'latest' <(_pig_table_block)
# No `exe` option: the github backend extracts the whole archive and puts every
# executable on PATH, so it finds `pig` without being told the name (the option
# only existed because ubi looked for an archive member named like the repo).
check "mise: the PiG entry holds exactly one key, the version pin" \
    test "$(_pig_table_block | wc -l | tr -d ' ')" = 1
check_not "mise: the PiG pin never reappears in the floating key form" \
    '"github:MichaelKinsy/PiG"[[:space:]]*=[[:space:]]*"latest"' "$MISE_CFG"

# ── nono (§8-admitted kernel FS boundary) ───────────────────────────────────
# Admitted 2026-11-21 with one condition: the telemetry opt-outs stay declared
# (docs/AGENT-SAFETY.md §8, §3 probe H). `ubi:` is deprecated in mise 2027.1.0, so
# the registry's `github:` backend owns it. An exact pin is load-bearing: a version
# move under the boundary is a safety change, not a tool refresh.
_nono_table_block() {
    _table_block '[tools."github:nolabs-ai/nono"]'
}
check_has "mise: nono declared as a github table entry" \
    '^\[tools\."github:nolabs-ai/nono"\]$' "$MISE_CFG"
check_has "mise: the nono pin is an exact x.y.z" \
    '^version[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"$' <(_nono_table_block)
check_not "mise: the nono pin never floats on latest" \
    'latest' <(_nono_table_block)
check_not "mise: ubi:nolabs-ai/nono is tombstoned (deprecated backend)" \
    'ubi:nolabs-ai/nono' "$MISE_CFG"

_NCFG="$DOTFILES/base/nono/.config/nono/config.toml"
_NPROF="$DOTFILES/base/nono/.config/nono/profiles/agent.json"
check "nono: telemetry opt-out config exists" test -f "$_NCFG"
check_has "nono: update checks and pack hints opt-out declared (check = false)" \
    '^check[[:space:]]*=[[:space:]]*false$' "$_NCFG"
check_not "nono: update check never re-enabled in the tracked config" \
    '^check[[:space:]]*=[[:space:]]*true' "$_NCFG"
check "nono: profile exists" test -f "$_NPROF"
check_has "nono: profile extends default" \
    '"extends"[[:space:]]*:[[:space:]]*"default"' "$_NPROF"
check "nono: profile denies the MAIN personal secret store path in filesystem.deny" \
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if any("dotfiles/secrets" in p for p in d.get("filesystem",{}).get("deny",[])) else 1)' "$_NPROF"
check_has "bootstrap: stow_dir includes nono" \
    'stow_dir.*DOTFILES/base.*nono' "$DOTFILES/bootstrap.sh"
if command -v nono >/dev/null 2>&1; then
    # --strict pins the canonical schema (no legacy keys). NONO_NO_UPDATE_CHECK=1
    # keeps the suite's own probe from writing update-check.json on a host whose
    # base/nono package has not been stowed yet — the check must not cause the
    # telemetry it guards.
    check "nono: the tracked profile validates (strict)" \
        env NONO_NO_UPDATE_CHECK=1 nono profile validate "$_NPROF" --strict
    check "nono: sandbox support is live on this host" \
        env NONO_NO_UPDATE_CHECK=1 nono setup --check-only
else
    _skip "nono: the tracked profile validates" \
        "nono is not on PATH (mise install; pin is github:nolabs-ai/nono)"
    _skip "nono: sandbox support is live on this host" \
        "nono is not on PATH (mise install; pin is github:nolabs-ai/nono)"
fi

# ── curl-impersonate (fetch_content's browser-TLS transport) ────────────────
# pi-web-access' fetchContent.curl names the upstream wrapper `curl_chrome146`
# (base/pi/.pi/web-search.json), and that name embeds the browser version: a
# floating `latest` can rename the shim on the next `mise upgrade`, then every
# direct fetch hard-fails with `fetchContent.curl command not found` and no
# provider fallback runs. So this pin is exact like PiG's, and moving it means
# renaming the JSON string in the same commit (README "Web search").
_ci_table_block() {
    _table_block '[tools."github:lexiforest/curl-impersonate"]'
}
check_has "mise: curl-impersonate is declared as a github table entry" \
    '^\[tools\."github:lexiforest/curl-impersonate"\]$' "$MISE_CFG"
check_has "mise: the curl-impersonate pin is an exact x.y.z" \
    '^version[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"$' <(_ci_table_block)
check_not "mise: the curl-impersonate pin never floats on latest" \
    'latest' <(_ci_table_block)
check "mise: the curl-impersonate entry holds exactly one key, the version pin" \
    test "$(_ci_table_block | wc -l | tr -d ' ')" = 1
# One owner: the 2026-12-16 trial's brew bottle is not part of the bundle — mise
# installs curl-impersonate on every host, and a brew copy would be a second one.
check_not "Brewfile-base: curl-impersonate never reappears (mise owns it)" \
    'curl-impersonate' "$DOTFILES/os/macos/brew/.Brewfile-base"

# gitleaks backs the publish guard (class c: a credential riding out inside a
# `gh pr create --body`). The guard fails CLOSED when it cannot find a scanner, so
# this declaration is what keeps every publish and web call from blocking — and the
# DECLARATION SITE is what is asserted, not the string: a tool written under another
# tool's table header is an unknown key on that tool, not a declared tool, so mise
# would never install it while `grep` still found the line.
check "mise: gitleaks is declared in [tools] (not nested in another tool's table)" \
    bash -c 'awk "/^\[/ { table = \$0; next }
        table == \"[tools]\" && /^\"aqua:gitleaks\/gitleaks\"[ \t]*=/ { found = 1 }
        END { exit(found ? 0 : 1) }" "$1"' _ "$MISE_CFG"

# navi cannot come from mise on macOS: aqua:denisidoro/navi publishes linux and
# windows/amd64 only, so `mise install navi` fails outright on Apple Silicon. That
# is why it sat declared-but-missing for so long. It now carries the same os
# restriction as btop, and brew owns it on macOS.
check_has "mise: navi declared with an os restriction (aqua is linux/windows only)" \
    '^\[tools\.navi\]' "$MISE_CFG"

check_has "Brewfile-base: navi present (no aqua build for macOS)" \
    'brew "navi"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "mise: git-lfs managed by mise" \
    'git-lfs' "$MISE_CFG"

check_has "mise: devops tools declared (kubectl, helm, k9s)" \
    'kubectl' "$MISE_CFG"

check_has "mise: mise itself in macOS Brewfile-base (Homebrew install beats curl on macOS)" \
    'brew "mise"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "mbpm3 mise: d2 declared (was Homebrew)" \
    'd2' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "mbpm3 mise: websocat declared (was Homebrew)" \
    'websocat' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

# Notion CLI: no mise registry entry and no GitHub releases (binaries come from
# ntn.dev), so the npm package is the only mise-ownable channel. Pin the spec so
# a rewrite to the self-managing `curl ntn.dev | bash` install can't slip in —
# that copy updates itself and mise would silently keep serving the stale one.
check_has "mbpm3 mise: notion cli declared via npm backend" \
    '"npm:ntn"' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check "bootstrap: macOS calls ensure_homebrew_bundle" \
    grep -q 'ensure_homebrew_bundle' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: app-trim migration defined (2026-07 lean pass)" \
    'migrate_app_trim()' "$DOTFILES/bootstrap.sh"

check "bootstrap: app-trim migration called on macOS after brew bundle" bash -c "
    grep -A1 '^            ensure_homebrew_bundle\$' '$DOTFILES/bootstrap.sh' \
        | grep -q 'migrate_app_trim'
"

# ── Post-refactor invariants ──────────────────────────────────────────────────
check_has "up.sh: winget summary report present (✓ installed / ⚠ failed / ✗ not found)" \
    'installed,.*failed,.*not found' "$DOTFILES/os/wsl/up.sh"

# Reverse guards for the privileged-gate refactor (cf09392): bootstrap now owns
# wsl.conf and the WSL gpg-agent.conf in _ensure_wsl_conf / _ensure_wsl_gpg;
# up.sh must stay root-free. These are NOT migration tombstones — they prevent
# future edits from slipping sudo or a privileged gpg-agent write back into
# up.sh. (Stripped once by a7c953c's "strip tombstones" pass; restored.)
check_not "up.sh: contains no sudo (wsl.conf moved to bootstrap privileged gate)" \
    '\bsudo\b' "$DOTFILES/os/wsl/up.sh"
check_not "up.sh: no WSL gpg-agent.conf pinentry-wsl write (moved to bootstrap _ensure_wsl_gpg)" \
    'pinentry-program.*pinentry-wsl' "$DOTFILES/os/wsl/up.sh"

# Tombstone: 31cf793 stripped `local` from up.sh's top-level declarations but
# left the bare declaration lines (winget_ver, major minor, out, pkg) behind.
# bash executes those as commands and `set -e` aborts up.sh mid-run; shellcheck
# does not flag bare words (they look like command invocations), so guard
# explicitly: any line of bare identifier(s) in up.sh must be a shell keyword.
# awk skips heredoc bodies so embedded content (e.g. python's `import sys`,
# `EOF`/`PYEOF` terminators) can't false-positive.
check "up.sh: no bare-word leftovers (stripped-local tombstone)" bash -c "
    awk '
        /<<[[:space:]]+.(EOF|PYEOF)./ { in_hd=1; next }
        in_hd && /^(EOF|PYEOF)[[:space:]]*$/ { in_hd=0; next }
        !in_hd && /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*([[:space:]]+[A-Za-z_][A-Za-z0-9_]*)*[[:space:]]*$/ { print NR\": \"\$0 }
    ' '$DOTFILES/os/wsl/up.sh' \
    | grep -vE ':[[:space:]]*(fi|done|else|do|then|esac|in|;;|break|continue|return|exit)[[:space:]]*$' \
    | grep -q . && exit 1 || exit 0
"

check_has "bootstrap: privileged gate does git-crypt unlock before stow" \
    'git-crypt unlock' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _repo_is_locked guard at phase 1a gate" \
    '_repo_is_locked' "$DOTFILES/bootstrap.sh"

check "os/wsl/windows/winget.txt exists" \
    test -f "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Alacritty entry present" \
    'Alacritty.Alacritty' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: VSCodium entry present" \
    'VSCodium.VSCodium' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "bootstrap: WSL stows os/wsl gnupg (pinentry-wsl)" \
    'stow_dir.*os/wsl.*gnupg' \
    "$DOTFILES/bootstrap.sh"

# os/macos/gnupg stows only pinentry-ide.sh (static, no $HOME).
# gpg-agent.conf is written by bootstrap.sh ensure_macos_gpg() with $HOME
# expanded — same pattern as the WSL pinentry in up.sh.
check "os/macos/gnupg: pinentry-ide.sh exists (stowed)" \
    test -f "$DOTFILES/os/macos/gnupg/.gnupg/pinentry-ide.sh"

check "os/macos/gnupg: gpg-agent.conf NOT stow-managed (written by bootstrap)" \
    bash -c "! test -f '$DOTFILES/os/macos/gnupg/.gnupg/gpg-agent.conf'"

check_has "bootstrap: ensure_macos_gpg writes gpg-agent.conf with \$HOME pinentry-ide" \
    'pinentry-program.*HOME.*pinentry-ide' "$DOTFILES/bootstrap.sh"

check "base/gnupg removed (conflict source)" \
    bash -c "! test -d '$DOTFILES/base/gnupg'"

check_has "bootstrap: git-crypt lock guard present" \
    '_repo_is_locked' "$DOTFILES/bootstrap.sh"

# tig is kept as a fallback git-history browser, so this asserts presence, not
# absence. The pattern matches both the wanted=(...) initialiser and a
# wanted+=(tig) append, which is how the per-platform branch adds packages.
check_has "bootstrap: tig in _install_system_packages (merged prereqs + system tools)" \
    'wanted\+?=.*tig' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: pinentry-gtk2 in WSL system packages" \
    'pinentry-gtk2' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _install_system_packages merges prereqs + system tools" \
    '_install_system_packages' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _resolve_gitcrypt_key (env > arg > TTY resolution)" \
    '_resolve_gitcrypt_key' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _ensure_wsl_conf (privileged gate, moved from up.sh)" \
    '_ensure_wsl_conf' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _ensure_wsl_gpg reloads gpg-agent (moved from up.sh)" \
    'gpg-connect-agent reloadagent' "$DOTFILES/bootstrap.sh"

# gpg-agent does not expand ~ in pinentry-program, so up.sh must write
# gpg-agent.conf with $HOME expanded — not stow-managed.
check "os/wsl/gnupg: gpg-agent.conf NOT stow-managed (written by up.sh)" \
    bash -c "! test -f '$DOTFILES/os/wsl/gnupg/.gnupg/gpg-agent.conf'"

check_has "bootstrap: _ensure_wsl_gpg writes gpg-agent.conf (moved from up.sh)" \
    'pinentry-program.*HOME.*pinentry-wsl' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _ensure_wsl_gpg defined" \
    '_ensure_wsl_gpg' "$DOTFILES/bootstrap.sh"

# Non-sudo bootstrap split: an unattended run (no tty, no cached ticket) skips
# privileged work visibly, still runs phase 2, and exits non-zero instead of
# aborting before stow/apply/daemon steps.
_SUDO_FN=$(mktemp)
awk '/^ensure_sudo\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_SUDO_FN"
if [[ $EUID -eq 0 ]]; then
    _skip "bootstrap: ensure_sudo skips privileged work with no tty and no ticket" "running as root"
else
    check_full "bootstrap: ensure_sudo skips privileged work with no tty and no ticket" bash -c '
        fn="$1"
        _has_tty() { return 1; }
        _proc_start() { echo 1; }
        _cleanup_sudo() { :; }
        _warns=""
        warn() { _warns+="$*"; }
        log() { :; }
        err() { echo "err called: $*" >&2; exit 99; }
        sudo() { return 1; }
        _SUDO_OK=0; _SUDO_PID=""
        . "$fn"
        if ensure_sudo; then exit 1; fi
        [ "${_SUDO_OK:-x}" = 0 ] || exit 2
        [ -z "$_SUDO_PID" ] || exit 3
        case "$_warns" in *"no terminal"*) ;; *) exit 4 ;; esac
    ' _ "$_SUDO_FN"
fi
if [[ $EUID -eq 0 ]]; then
    _skip "bootstrap: ensure_sudo succeeds with a tty and a sudo -v password" "running as root"
else
    check_full "bootstrap: ensure_sudo succeeds with a tty and a sudo -v password" bash -c '
        fn="$1"
        _has_tty() { return 0; }
        _proc_start() { echo 1; }
        _cleanup_sudo() { :; }
        warn() { :; }
        log() { :; }
        err() { echo "err called: $*" >&2; exit 99; }
        sudo() {
            case "$*" in
                "-n true") return 1 ;;
                "-v") return 0 ;;
                "-v -n") return 1 ;;
            esac
            return 1
        }
        _SUDO_OK=0; _SUDO_PID=""
        . "$fn"
        ensure_sudo || exit 1
        [ "${_SUDO_OK:-x}" = 1 ] || exit 2
        kill "$_SUDO_PID" 2>/dev/null || true
    ' _ "$_SUDO_FN"
fi
rm -f "$_SUDO_FN"

_REPORT_FN=$(mktemp)
awk '/^_report_privileged_skips\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_REPORT_FN"
check_full "bootstrap: _report_privileged_skips names skipped steps and returns 1" bash -c '
    fn="$1"
    _warns=""
    warn() { _warns+="$*|"; }
    log() { :; }
    . "$fn"
    _PRIV_SKIPPED=()
    _report_privileged_skips || exit 1
    [ -z "$_warns" ] || exit 2
    _PRIV_SKIPPED=("system packages" "Paseo desktop .deb")
    if _report_privileged_skips; then exit 3; fi
    case "$_warns" in *"system packages"*) ;; *) exit 4 ;; esac
    case "$_warns" in *"Paseo desktop .deb"*) ;; *) exit 5 ;; esac
' _ "$_REPORT_FN"
rm -f "$_REPORT_FN"

# End-to-end on main(): privileged steps are skipped and listed with a
# non-zero exit when ensure_sudo fails, and run normally when it succeeds.
_SUDO_MAIN=$(mktemp)
_SUDO_MAIN_TMP=$(mktemp -d)
sed '/^main "\$@"$/d' "$DOTFILES/bootstrap.sh" > "$_SUDO_MAIN"
check_full "bootstrap: main gates system packages on ensure_sudo and reports skips" bash -c '
    fn="$1"; d="$2"
    mkdir -p "$d/dotfiles"
    export HOME="$d" DOTFILES="$d/dotfiles"
    . "$fn"
    detect_platform() { echo linux; }
    normalize_hostname() { echo h; }
    _repo_is_locked() { return 1; }
    _ensure_worktree_git_crypt_filters() { :; }
    _install_system_packages() { echo ran >> "$d/calls"; }
    stow() { :; }
    _ensure_paseo_config() { :; }; _ensure_greentile_dir() { :; }
    _stow_preflight() { :; }; _prune_dangling_stow_links() { :; }
    stow_dir() { :; }; _ensure_ccsn_config() { :; }
    migrate_pi_settings_desync() { :; }
    ensure_fisher() { :; }; ensure_mise() { :; }; ensure_pi() { :; }
    ensure_claude() { :; }; ensure_magpie() { :; }
    ensure_paseo_desktop_linux() { :; }; ensure_flatpak_apps() { :; }
    ensure_vscodium_extensions() { :; }; ensure_tmux_plugins() { :; }
    ensure_bolt() { :; }; ensure_variant_default() { :; }
    apply_pi_settings() { :; }; apply_magpie() { :; }
    ensure_magpie_autostart() { :; }; apply_greentile_bindings() { :; }
    apply_tablet_settings() { :; }; apply_flameshot_bindings() { :; }
    ensure_flameshot_autostart() { :; }; ensure_paseo_daemon() { :; }
    ensure_nerd_font() { :; }
    ensure_sudo() { _SUDO_OK=0; return 1; }
    rc=0
    ( main >"$d/out1" 2>"$d/err1" ) || rc=$?
    [ "$rc" -ne 0 ] || { echo "expected non-zero exit, got $rc"; cat "$d/out1" "$d/err1"; exit 1; }
    [ ! -e "$d/calls" ] || { echo "system packages ran without sudo"; exit 2; }
    grep -qi "skipped" "$d/err1" || { echo "no skipped report"; cat "$d/err1"; exit 3; }
    grep -q "bootstrap complete" "$d/out1" && { echo "claimed complete"; exit 4; }
    ensure_sudo() { _SUDO_OK=1; return 0; }
    rc=0
    ( main >"$d/out2" 2>"$d/err2" ) || rc=$?
    [ "$rc" -eq 0 ] || { echo "control run exited $rc"; cat "$d/out2" "$d/err2"; exit 5; }
    grep -qx "ran" "$d/calls" || { echo "system packages did not run with sudo"; exit 6; }
    grep -q "bootstrap complete" "$d/out2" || { echo "missing completion line"; exit 7; }
    grep -qi "skipped" "$d/err2" && { echo "reported skips on a full run"; exit 8; }
    exit 0
' _ "$_SUDO_MAIN" "$_SUDO_MAIN_TMP"
rm -rf "$_SUDO_MAIN" "$_SUDO_MAIN_TMP"

_PASEO_DESK_FN=$(mktemp)
_PASEO_DESK_TMP=$(mktemp -d)
awk '/^ensure_paseo_desktop_linux\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_PASEO_DESK_FN"
check_full "bootstrap: ensure_paseo_desktop_linux skips without sudo and records it" bash -c '
    fn="$1"; d="$2"
    . "$fn"
    platform=linux
    _SUDO_OK=0
    _PRIV_SKIPPED=()
    _warns=""
    warn() { _warns+="$*|"; }
    log() { :; }
    dpkg-query() { return 1; }
    uname() { echo x86_64; }
    curl() { touch "$d/curl-called"; return 42; }
    apt-get() { :; }
    sha256sum() { :; }
    ensure_paseo_desktop_linux || exit 1
    [ "${#_PRIV_SKIPPED[@]}" -ge 1 ] || exit 2
    case "$_warns" in *[Ss]udo*) ;; *) exit 3 ;; esac
    [ ! -e "$d/curl-called" ] || exit 4
' _ "$_PASEO_DESK_FN" "$_PASEO_DESK_TMP"
rm -rf "$_PASEO_DESK_FN" "$_PASEO_DESK_TMP"

check "bootstrap: main gates linux system-package install behind ensure_sudo" bash -c '
    awk "
        /^main\(\)/ { m=1 }
        m && /linux\|wsl\)/ { b=1 }
        b && /if ensure_sudo; then/ { g=1 }
        b && /_install_system_packages/ { f=(g?1:0); exit }
        b && /;;/ { exit }
        END { exit (f?0:1) }
    " "$1"
' _ "$DOTFILES/bootstrap.sh"
check "bootstrap: ensure_paseo_desktop_linux checks _SUDO_OK before sudo apt-get" bash -c '
    awk "/^ensure_paseo_desktop_linux\(\)/,/^}$/" "$1" | awk "
        /_SUDO_OK/ { g=1 }
        /sudo apt-get install/ { f=g; exit }
        END { exit (f?0:1) }
    "
' _ "$DOTFILES/bootstrap.sh"
check "bootstrap: ensure_sudo does not call err (skips instead of aborting)" bash -c '
    ! awk "/^ensure_sudo\(\)/,/^}$/" "$1" | grep -qE "(^|[^[:alnum:]_])err "
' _ "$DOTFILES/bootstrap.sh"

check_has "mise: shellcheck declared" \
    'shellcheck' "$MISE_CFG"

# Paseo CLI: macOS gets it inside the self-updating desktop app; Linux/WSL needs
# the npm CLI/daemon via mise, restricted to linux and floating on latest.
check_has "mise: Paseo CLI declared as a linux-only npm tool table" \
    '^\[tools\."npm:@getpaseo/cli"\]$' "$MISE_CFG"
check_has "mise: Paseo CLI table floats on latest" \
    '^version[[:space:]]*=[[:space:]]*"latest"$' <(_table_block '[tools."npm:@getpaseo/cli"]')
check_has "mise: Paseo CLI table restricts install to linux" \
    '^os[[:space:]]*=[[:space:]]*\["linux"\]$' <(_table_block '[tools."npm:@getpaseo/cli"]')
check_not "bootstrap: does not npm-install Paseo globally (mise owns it)" \
    'npm[[:space:]]+(install|i)[[:space:]].*(-g|--global).*(paseo|@getpaseo)' "$DOTFILES/bootstrap.sh"

# ── Tools / desktop audit ───────────────────────────────────────────────────────────
check_not "mise: work-specific tools not in global config" \
    'kubeseal\|kustomize\|argocd\|opentofu\|^helm\|crane' "$MISE_CFG"

check "hosts/mbpm3: work mise tools declared" \
    test -f "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "hosts/mbpm3: mise work tools include helm" \
    'helm' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "Brewfile-host: monokle tracked" \
    'monokle' "$DOTFILES/hosts/mbpm3/brew/.Brewfile-host"

check_has "Brewfile-base: aerospace present (primary WM on all macs)" \
    'cask "aerospace"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "Brewfile-base: vscodium present (core desktop app, cf. winget.txt)" \
    'cask "vscodium"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "hosts/mbpm3: stern in work mise tools (was asdf)" \
    'stern' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "hosts/mbpm3: k3d in work mise tools (was asdf)" \
    'k3d' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "hosts/mbpm3: awscli in work mise tools (was asdf)" \
    'awscli' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "hosts/mbpm3: crane in work mise tools" \
    'crane' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "bootstrap: stow_dir handles unowned dir symlinks (asdf→mise migration)" \
    'existing target is not owned by stow' "$DOTFILES/bootstrap.sh"



check_has "Brewfile-base: tig present (moved from host)" \
    'brew "tig"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "Brewfile-base: graphviz present (moved from host)" \
    'brew "graphviz"' "$DOTFILES/os/macos/brew/.Brewfile-base"

# Declared for gmake, not make: the brew formula is keg-only for `make`, so
# /usr/bin/make still wins and only `gmake` is reachable from it. The consumer is
# the FLEET, not this repo: the IaC repo's Makefile uses $(abspath) and two work
# repos use .ONESHELL. Both are 4.x-only and both degrade SILENTLY on 3.81, which
# is why this is asserted rather than left to whoever notices a broken build.
# Repo names stay out of this public tree — the workbench records which ones.
# (The workbench itself no longer needs gmake; its Makefile was verified on 3.81.)
check_has "Brewfile-base: make present (provides gmake; macOS make is 3.81)" \
    'brew "make"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "Brewfile-base: obsidian present" \
    'obsidian' "$DOTFILES/os/macos/brew/.Brewfile-base"

# Flameshot is a tap cask, not a homebrew/cask one: the canonical cask was
# disabled 2026-09-01 (`because: :fails_gatekeeper_check`), so bootstrap must
# declare the tap, the tap-qualified cask name AND `trusted: true` — Homebrew 7
# refuses to load a cask from an untrusted third-party tap, and trust otherwise
# lives in host-local ~/.homebrew/trust.json, which a fresh machine lacks. The
# quarantine strip is the other half of that gap: a cask install leaves the
# download's xattr on the .app and Gatekeeper kills it on launch (Killed: 9,
# exit 137).
check_has "Brewfile-base: flameshot present (core desktop app, upstream tap)" \
    'cask "flameshot-org-flameshot"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "Brewfile-base: flameshot cask trusted (third-party tap, no host trust.json)" \
    'cask "flameshot-org-flameshot", trusted: true' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "Brewfile-base: flameshot-org/flameshot tap declared (source of the flameshot cask)" \
    'tap "flameshot-org/flameshot"' "$DOTFILES/os/macos/brew/.Brewfile-base"

# Tombstone: the disabled core cask must not return. It cannot install at all,
# and its Caskroom entry would own — and could later delete — the tap cask's app.
# check_not + an ERE that tolerates quote style and any separator after the name:
# a plain `! grep "cask \"flameshot\""` silently passes on `cask 'flameshot'`.
check_not "Brewfile-base: no homebrew/cask flameshot (disabled; tap cask only)" \
    "^cask[[:space:]]+[\"']flameshot[\"']([[:space:],]|$)" \
    "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "bootstrap.sh: strips the Flameshot quarantine (notarization gap)" \
    'xattr -dr com.apple.quarantine "\$app"' "$DOTFILES/bootstrap.sh"

check "bootstrap.sh: quarantine strip called in the macOS branch (after app trim)" bash -c \
    "grep -A4 '^            migrate_app_trim\$' '$DOTFILES/bootstrap.sh' \
        | grep -q '^            ensure_flameshot_quarantine\$'"

# The rename needs a migration, not just a Brewfile edit: the old cask owns
# /Applications/Flameshot.app, so the new cask cannot install over it and the
# stale entry would later delete the new app.
check_has "bootstrap.sh: old flameshot cask migration defined (2026-11 tap move)" \
    'migrate_flameshot_tap_cask()' "$DOTFILES/bootstrap.sh"

check "bootstrap.sh: flameshot migration runs on macOS before brew bundle" bash -c \
    "grep -B1 '^            ensure_homebrew_bundle\$' '$DOTFILES/bootstrap.sh' \
        | grep -q 'migrate_flameshot_tap_cask'"

# Behavioural, not a grep pin: the migration must actually uninstall the old cask,
# and must not touch brew when it is absent. bootstrap.sh runs main on source, so
# the function is extracted; `brew` is a shell function, so this needs no Homebrew
# and runs on the Linux CI runner too.
_FS_MIG=$(mktemp)
awk '/^migrate_flameshot_tap_cask\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_FS_MIG"
check_full "bootstrap: flameshot migration uninstalls the old cask only when present" bash -c '
    fn="$1"
    log() { :; }; warn() { :; }
    _calls=""
    brew() {
        case "$1 $2" in
            "list --cask") printf "%s\n" "$FAKE_LIST" ;;
            *) _calls+="$* " ;;
        esac
    }
    . "$fn"
    FAKE_LIST="flameshot
    alacritty"
    migrate_flameshot_tap_cask
    case "$_calls" in
        "uninstall --cask flameshot ") ;;
        *) echo "old-cask branch did not uninstall it: [$_calls]"; exit 1 ;;
    esac
    _calls=""
    FAKE_LIST="flameshot-org-flameshot"
    migrate_flameshot_tap_cask
    [ -z "$_calls" ] || { echo "touched brew with the old cask absent: [$_calls]"; exit 1; }
' _ "$_FS_MIG"
rm -f "$_FS_MIG"

# ZapFast is cask-only on macOS (author tap), MSI-seeded on Windows and
# installed from the signed plenty apt repo on native Linux:
# microsoft/winget-pkgs has no ZapFast manifest, so it has no winget ID and
# stays out of the PARITY loop below, which asserts one for every core desktop
# cask. The Windows declaration is a comment in winget.txt + the pinned MSI
# block in up.sh — guard both, or the platform parity is only a comment. The
# Linux plenty repo block is guarded with the bootstrap apt guards below.
#
# The up.sh guards run against the zapfast BLOCK, not the whole file: a bare
# `DisplayName` or `Get-FileHash` anywhere in up.sh would pass even with this
# seed block gutted. Extraction is marker-based — banner comment to the
# `rm -f "$PS_ZAPFAST"` cleanup.
check_has "Brewfile-base: zapfast present (core desktop app, author tap)" \
    'cask "zapfast"' "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "Brewfile-base: crmne/tap declared (source of the zapfast cask)" \
    'tap "crmne/tap"' "$DOTFILES/os/macos/brew/.Brewfile-base"

_ZAPFAST_PS=$(mktemp)
awk '/^# ── ZapFast \(Windows app/,/^rm -f "\$PS_ZAPFAST"$/' \
    "$DOTFILES/os/wsl/up.sh" > "$_ZAPFAST_PS"

check_has "up.sh: zapfast seeds a pinned MSI (release URL built from the pin)" \
    'zapfast/releases/download/v\$version' "$_ZAPFAST_PS"

check_has "up.sh: zapfast verifies the downloaded MSI against the pin" \
    '\$actual -ne \$sha' "$_ZAPFAST_PS"

# Bumping the pin must move the version AND both arch hashes together; the
# runtime Get-FileHash mismatch is what catches a half-done bump, this only
# catches a hash being dropped. Both values are checked against the release's
# checksums.txt when they change.
check "up.sh: zapfast pins one sha256 per arch (x86_64 + aarch64)" \
    bash -c '[ "$(grep -oE "\b[0-9A-F]{64}\b" "$1" | wc -l | tr -d " ")" -eq 2 ]' \
    _ "$_ZAPFAST_PS"

check_has "up.sh: zapfast stops only a self-updating (>= 0.20.0) install" \
    '0\.20\.0' "$_ZAPFAST_PS"

check_has "up.sh: zapfast treats reboot exit codes as success (3010/1641)" \
    '-notin 0, 3010, 1641' "$_ZAPFAST_PS"

check_has "up.sh: zapfast sentinel matches both app names (FastsApp pre-0.13)" \
    "DisplayName -match 'ZapFast\|FastsApp'" "$_ZAPFAST_PS"

rm -f "$_ZAPFAST_PS"

check_has "winget.txt: zapfast documented as up.sh-seeded (no winget ID)" \
    '^# ZapFast' "$DOTFILES/os/wsl/windows/winget.txt"

check_not "winget.txt: zapfast not listed as a winget ID (no manifest exists)" \
    '^[^#]*[Zz]ap[Ff]ast' "$DOTFILES/os/wsl/windows/winget.txt"

# MeetingReminder is tapless on macOS (GitHub-release DMG only; brew refuses a
# tap dir that isn't its own git repo, so the seed lives in bootstrap.sh, not a
# Brewfile). Guard the same two things the ZapFast guards do: the Brewfile
# stays comment-only, and the bootstrap block keeps its version+sha256 pair.
check_not "Brewfile-host: meetingreminder not a cask (tapless - seeded by bootstrap)" \
    '^[^#]*cask "meetingreminder"' "$DOTFILES/hosts/mbpm3/brew/.Brewfile-host"

_MR_SH=$(mktemp)
awk '/^ensure_meeting_reminder/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_MR_SH"

check_has "bootstrap: meetingreminder seeds a pinned DMG (release URL built from the pin)" \
    'meeting-reminder/releases/download/v\$version' "$_MR_SH"

check "bootstrap: meetingreminder pins one version + one sha256 together" \
    bash -c '[ "$(grep -cE "^    local (version|sha256)=" "$1")" -eq 2 ]' \
    _ "$_MR_SH"

rm -f "$_MR_SH"

# Rev 6: work tooling is not in this repo at all. Rev 4 deleted the conf.d
# fragment (it carried a work target in cleartext); the functions that replaced
# it were a personal copy of the workbench's scripts/auth.sh, which needs that
# repo's AWS config and env anyway. They now live there as `make auth-status` /
# `make auth-login` / `auth` (see the workbench README). Those six files were the
# whole of the hosts/mbpm3/fish package, so the package is gone too and left the
# layered stow list above. This asserts ABSENCE of the paths, not of the
# directory: a reintroduced copy would drift from the one under test, and this
# suite would then be guarding the wrong file. Work tooling stays mbpm3-exclusive
# (see the mise tests above) and stores no identifier, discovering targets from
# the tools' own config at runtime.
for _wf in \
    conf.d/work.fish \
    functions/work-login.fish \
    functions/work-status.fish \
    functions/__work_aws_sso_profile.fish \
    functions/__work_fly_targets.fish \
    functions/__work_exec_contexts.fish
do
    check "hosts/mbpm3: retired work tooling absent ($_wf)" \
        bash -c "! test -e '$DOTFILES/hosts/mbpm3/fish/.config/fish/$_wf'"
done

# Shape-level leak scan over every tracked file outside secrets/. The pattern is
# written with bracket classes so this file does not contain the contiguous
# shapes it searches for — otherwise it would match its own pattern list. That
# discipline is not cosmetic: the pre-commit hook uses the SAME stems, so
# spelling one out here — even inside a comment — is blocked by the guard that
# reads it. The self-immunity test below locks this in.
# Catches SHAPES: a cloud SSO start URL, an EKS endpoint, an AKS/ARO host, an
# account-id key, a JWT. Employer *names* are not sensitive; infrastructure
# resource names, IDs and URLs/IPs are, and those live in secrets/leak-patterns.
#
# `--cached`, never the worktree: git-crypt paths are DECRYPTED on disk, so a
# worktree scan reads plaintext that is not published and reports encrypted
# content as a leak (it flagged base/ssh/.ssh/config.d/work.conf, whose every
# blob has been ciphertext since 2025). Index content is what gets pushed.
_leak_shapes='awsapps[.]com|eks[.]amazonaws[.]com|ar[o]app[.]io|sso_(start_url|account_id)|e[y]J|[$]2[aby][$][0-9]{2}[$]'
check "leak scan: no cloud/SSO identifiers tracked outside secrets/" \
    bash -c "! git -C '$DOTFILES' grep --cached -IE '$_leak_shapes' -- ':(exclude)secrets/**'"

check "leak scan: the guard's own files are immune to its shape list" \
    bash -c "! grep -aqE '$_leak_shapes' '$DOTFILES/check.sh' '$DOTFILES/.githooks/pre-commit'"

# ── Leak guard: the whole published tree (the backstop the hook cannot be) ──
# The pre-commit hook only sees lines a commit ADDS, so an identifier that
# predates its stem — or a commit made with --no-verify — is invisible to it.
# CI cannot take over: it checks out a LOCKED clone and cannot read the stems at
# all. This runs the identifier scan over the whole index, which is exactly the
# set of bytes that gets pushed, and says so out loud when it cannot run.
if head -c 10 "$DOTFILES/secrets/leak-patterns" 2>/dev/null | grep -aq GITCRYPT; then
    _skip "leak scan: no identifier stems in published content" \
        "locked clone (CI has no git-crypt key)"
else
    _stem_re="$(grep -vE '^[[:space:]]*(#|$)' "$DOTFILES/secrets/leak-patterns" | paste -sd'|' -)"
    _stem_hits="$(git -C "$DOTFILES" grep --cached -lIE "$_stem_re" -- ':(exclude)secrets/**' || true)"
    # Prints offending PATHS only — never the matched text, which is the secret.
    [[ -n "$_stem_hits" ]] && printf '      %s\n' $_stem_hits
    check "leak scan: no identifier stems in published content" test -z "$_stem_hits"
fi

# ── Leak guard: the pre-commit hook ─────────────────────────────────────────
# CI cannot run the identifier scan (locked clone, no key), so that half of the
# guard has to live in a local hook. Assert it exists AND that bootstrap wires it.
check "hooks: .githooks/pre-commit present" \
    test -f "$DOTFILES/.githooks/pre-commit"

check "hooks: .githooks/pre-commit executable" \
    test -x "$DOTFILES/.githooks/pre-commit"

check_has "bootstrap: wires core.hooksPath to .githooks" \
    'core.hooksPath .githooks' "$DOTFILES/bootstrap.sh"

check_has "hook: blocks a plaintext file staged under secrets/" \
    'staged as PLAINTEXT' "$DOTFILES/.githooks/pre-commit"

check_has "hook: asserts git-crypt filter coverage per staged path" \
    'git check-attr filter' "$DOTFILES/.githooks/pre-commit"

check_has "hook: never reports green when the pattern file is locked" \
    'is locked' "$DOTFILES/.githooks/pre-commit"

check "leak-patterns: git-crypt filter applies (asserted without reading it)" \
    bash -c "git -C '$DOTFILES' check-attr filter secrets/leak-patterns | grep -q git-crypt"

# Every path a .gitattributes rule routes through git-crypt must really hold
# ciphertext in HEAD. This is the CI-side half of the hook's encryption check:
# the hook only ever samples what a commit touches, so a path that slipped a
# `**/...` rule keeps publishing plaintext forever and no commit re-checks it.
_cipher_not=""
while IFS= read -r _p; do
    [[ "$(git -C "$DOTFILES" check-attr filter -- "$_p" | awk '{print $NF}')" == git-crypt ]] || continue
    git -C "$DOTFILES" cat-file blob "HEAD:$_p" 2>/dev/null | head -c 10 | grep -aq GITCRYPT \
        || _cipher_not="$_cipher_not $_p"
done < <(git -C "$DOTFILES" ls-files)
[[ -n "$_cipher_not" ]] && printf '      not encrypted in HEAD:%s\n' "$_cipher_not"
check "git-crypt: every filtered path is ciphertext in HEAD" test -z "$_cipher_not"

# ── git-crypt filters that survive a linked worktree ─────────────────────────
section "git-crypt worktree filters  [GREEN]"
# git-crypt's key lives at <git-dir>/git-crypt/keys, and a linked worktree's git
# dir (.git/worktrees/<n>) has none — its own checkout then dies at the smudge
# filter and `git worktree add` exits 128. base/git/bin/git-crypt-filter falls
# back to the main repo's key through commondir, and bootstrap points BOTH filter
# directions at it. Local-only: a locked clone may have no git-crypt driver
# configured at all, and CI never runs the behavioural half.
check "git-crypt: worktree filter shim present and executable" \
    test -x "$DOTFILES/base/git/bin/git-crypt-filter"

# The shim has no *.sh suffix (the syntax pass globs only *.sh/*.bash), so without
# this its only coverage would be the CHECK_FULL behavioural test below.
check "git-crypt: worktree filter shim parses (sh -n)" \
    sh -n "$DOTFILES/base/git/bin/git-crypt-filter"

check_has "bootstrap: wires the worktree-safe git-crypt filters" \
    'shim="\$DOTFILES/base/git/bin/git-crypt-filter"' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: wires both filter directions" \
    'filter\.git-crypt\.clean' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: runs the wiring unconditionally (repairs an unlocked clone)" \
    '^    _ensure_worktree_git_crypt_filters$' "$DOTFILES/bootstrap.sh"

# The PATH wrapper covers every OTHER repo: base/git/bin/git-crypt shadows the
# system binary and rewires the repo it is init'ed/unlocked in, so dotfiles
# needs no repo list. Needs the git-crypt binary but not this clone's key, so it
# is gated on the binary alone (CI has neither; this clone has both).
check "git-crypt: PATH wrapper present and executable" \
    test -x "$DOTFILES/base/git/bin/git-crypt"

check "git-crypt: PATH wrapper parses (sh -n)" \
    sh -n "$DOTFILES/base/git/bin/git-crypt"

if command -v git-crypt >/dev/null 2>&1; then
    check "git-crypt: wrapper wires a fresh init to the worktree shim" \
        bash -c '
            set -u
            repo=$(mktemp -d) || exit 1
            trap "rm -rf \"$repo\"" EXIT
            git init -q "$repo" && cd "$repo" || exit 1
            printf "f filter=git-crypt diff=git-crypt\\n" > .gitattributes
            git add .gitattributes
            git -c commit.gpgsign=false commit -qm init >/dev/null
            "$1" init >/dev/null 2>&1 || exit 1
            [ "$(git config --local --get filter.git-crypt.smudge)" = "\"$2\" smudge" ] || exit 1
            [ "$(git config --local --get filter.git-crypt.clean)" = "\"$2\" clean" ] || exit 1
        ' _ "$DOTFILES/base/git/bin/git-crypt" "$DOTFILES/base/git/bin/git-crypt-filter"
else
    _skip "git-crypt: wrapper wires a fresh init to the worktree shim" \
        "no git-crypt binary on this host"
fi

if head -c 10 "$DOTFILES/secrets/leak-patterns" 2>/dev/null | grep -aq GITCRYPT; then
    _skip "git-crypt: both filters point at the worktree shim" \
        "locked clone (CI has no git-crypt key)"
    _skip "git-crypt: a fresh linked worktree checks out clean" \
        "locked clone (CI has no git-crypt key)"
else
    # Pinned exactly, not "contains git-crypt": a bare `git-crypt unlock` writes
    # the plain "git-crypt" values back over these and silently re-breaks every
    # worktree add, so the failure has to name the drift.
    _gc_shim="$DOTFILES/base/git/bin/git-crypt-filter"
    check "git-crypt: smudge filter is the worktree shim" \
        test "$(git -C "$DOTFILES" config --local --get filter.git-crypt.smudge)" = "\"$_gc_shim\" smudge"
    check "git-crypt: clean filter is the worktree shim" \
        test "$(git -C "$DOTFILES" config --local --get filter.git-crypt.clean)" = "\"$_gc_shim\" clean"

    # The real regression test: a tree this clone has never checked out. Both
    # directions are exercised, because the status must come back EMPTY — a
    # smudge-only fix leaves it dirty ("clean filter failed") instead.
    # --detach so a failed cleanup cannot leak a branch into the next run; under
    # mktemp, never __worktrees/ (that exclude rule is per-clone, wt-exclude writes it,
    # and `git clean -X -ff` deletes worktrees parked there). Cleanup is a trap,
    # not a happy path: check.sh never aborts, so a leak would be silent.
    check_full "git-crypt: a fresh linked worktree checks out clean" bash -c '
        set -u
        repo=$1
        tmp=$(mktemp -d) || exit 1
        wt=$tmp/wt
        cleanup() {
            # No `worktree prune` here: that prunes EVERY stale entry in the real
            # repo, so a check could delete admin state for a worktree on an
            # unmounted drive. This test removes its own entry explicitly, and a
            # rolled-back `add` leaves none.
            git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1
            rm -rf "$tmp"
        }
        trap cleanup EXIT
        git -C "$repo" worktree add --detach "$wt" HEAD >/dev/null 2>&1 || exit 1
        out=$(git -C "$wt" status --porcelain 2>&1) || exit 1
        [ -z "$out" ]
    ' bash "$DOTFILES"
fi

# fly moved to workbench (2026-11): scripts/fly-install.sh downloads it
# server-matched by construction, which replaces the pin — a stale host pin
# would shadow the server-matched copy. Tombstone: never re-declare it in a
# mise config; if this check fires, a fly line crept back.
check_not "hosts/mbpm3: fly absent from mise configs (workbench owns it)" \
    '^fly[[:space:]]*=' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_not "hosts/mbpm3: fly not floating on latest" \
    '^fly[[:space:]]*= "latest"' "$DOTFILES/hosts/mbpm3/mise/.mise.toml"

check_has "winget.txt: Bitwarden present" \
    'Bitwarden.Bitwarden' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Brave present" \
    'Brave.Brave' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Obsidian present" \
    'Obsidian.Obsidian' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Flameshot present" \
    'Flameshot.Flameshot' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: komorebi present" \
    'komorebi' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: whkd present" \
    'whkd' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: PyCharm Community present" \
    'JetBrains.PyCharm.Community' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Firefox Developer Edition present" \
    'Mozilla.Firefox.DeveloperEdition' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Git for Windows present (required for GCM in gitconfig-wsl)" \
    'Git.Git' "$DOTFILES/os/wsl/windows/winget.txt"

check_has "winget.txt: Paseo present (parity with cask paseo)" \
    'Paseo.Paseo' "$DOTFILES/os/wsl/windows/winget.txt"

# ── Base sets: packages common to every machine of a platform ────────────────
BREW_BASE="$DOTFILES/os/macos/brew/.Brewfile-base"

for _pkg in stow git git-crypt gnupg pinentry-mac fish; do
    check_has "Brewfile-base: $_pkg present (every mac, not host-only)" \
        "brew \"$_pkg\"" "$BREW_BASE"
done

# Set 3: system CLI common to all platforms (cf. ensure_system_tools).
for _pkg in wireguard-tools pstree mosh ffmpeg; do
    check_has "Brewfile-base: $_pkg present (parity with ensure_system_tools)" \
        "brew \"$_pkg\"" "$BREW_BASE"
done

# Set 1: cross-platform desktop apps — each base macOS cask has a winget twin
# and a Linux owner. Third column: a flatpak ID in os/linux/flatpak.txt, or
# APT (bootstrap wanted array), DEB (Paseo pinned .deb), SKIP (documented
# exclusion). Aerospace and AppCleaner are macOS-only; komorebi/whkd/Git.Git
# are Windows-only. ZapFast has no winget manifest: its Windows side is seeded
# by up.sh's pinned MSI block and its Linux side comes from the plenty apt repo
# (both guarded above/below), so no parity row is possible until a manifest
# exists. Firefox DE is SKIP on Linux: Mint's apt Firefox
# fills the secondary-browser slot, and flathub carries no Firefox.
check "os/linux/flatpak.txt exists" test -f "$DOTFILES/os/linux/flatpak.txt"
while IFS='|' read -r _cask _wid _linux; do
    check "parity: $_cask (brew) ↔ $_wid (winget)" bash -c \
        'grep -q "cask \"$1\"" "$2" && grep -qx "$3" "$4"' \
        _ "$_cask" "$BREW_BASE" "$_wid" "$DOTFILES/os/wsl/windows/winget.txt"
    case "$_linux" in
        APT|DEB|SKIP) ;;
        *) check "parity: $_cask (brew) ↔ $_linux (linux flatpak)" \
               grep -qxF "$_linux" "$DOTFILES/os/linux/flatpak.txt" ;;
    esac
done <<'PARITY'
alacritty|Alacritty.Alacritty|APT
bitwarden|Bitwarden.Bitwarden|com.bitwarden.desktop
brave-browser|Brave.Brave|com.brave.Browser
obsidian|Obsidian.Obsidian|md.obsidian.Obsidian
vscodium|VSCodium.VSCodium|com.vscodium.codium
flameshot-org-flameshot|Flameshot.Flameshot|APT
telegram|Telegram.TelegramDesktop|org.telegram.desktop
firefox@developer-edition|Mozilla.Firefox.DeveloperEdition|SKIP
paseo|Paseo.Paseo|DEB
PARITY

# ── Ownership drift guards ───────────────────────────────────────────────────
# The audit behind these found (a) tools installed with no declaration in any
# config and (b) five tools installed by brew AND mise at once, every one of them
# silently resolving to brew. Neither class was visible to this suite: the parity
# tests above only ever covered three hardcoded packages. These generalise it —
# the same reasoning as the leak guard, applied to package ownership.
BREW_HOST="$DOTFILES/hosts/$HOST/brew/.Brewfile-host"
MISE_HOST="$DOTFILES/hosts/$HOST/mise/.mise.toml"

# Every formula named in either Brewfile that applies to this host.
_brew_declared() {
    cat "$BREW_BASE" "$BREW_HOST" 2>/dev/null \
        | grep -oE '^brew "[^"]+"' | cut -d'"' -f2 | sort -u
}

check "brew: nothing in migrate_app_trim's list is also declared in a Brewfile" \
    python3 -c '
import re, sys
boot = open(sys.argv[1]).read()
m = re.search(r"local trimmed=\((.*?)\)", boot, re.S)
if not m:
    sys.stderr.write("cannot find the trimmed array in bootstrap.sh\n")
    sys.exit(1)
trimmed = set(m.group(1).split())
declared = set()
for path in sys.argv[2:]:
    try:
        text = open(path).read()
    except OSError:
        continue                      # host Brewfile absent (CI / another host)
    for line in text.splitlines():
        mm = re.match(r"\s*(?:cask|brew) \"([^\"]+)\"", line)
        if mm:
            declared.add(mm.group(1).lower())
both = sorted(trimmed & declared)
if both:
    sys.stderr.write("trimmed AND declared: " + ", ".join(both) + chr(10))
    sys.exit(1)
' "$DOTFILES/bootstrap.sh" "$BREW_BASE" "$BREW_HOST"

# Behavior, not just the list: the migration must actually uninstall the app its
# declaration was dropped for, or a superseded client lingers unpatched.
check_has "bootstrap.sh: removes the superseded WhatsApp app (mas 310633997)" \
    'mas uninstall 310633997' "$DOTFILES/bootstrap.sh"
# ...and the guard around it must match `mas list`, which INDENTS every line. The
# first version was line-anchored and silently never ran. Pin the exact expression
# (literal grep: it is shell source, not a regex) so a revert fails here.
check "bootstrap.sh: the mas guard tolerates the indent mas list prints" \
    grep -qF '(^|[[:space:]])310633997([[:space:]]|$)' "$DOTFILES/bootstrap.sh"

# Does either mise config declare this tool? BOTH forms count: the key form
# (`foo = "1.0"`) and the table form (`[tools.foo]`) that btop and navi use when
# they need an os restriction. Missing the table form was a real blind spot when
# this guard shipped — the btop/navi exemptions masked it, so a genuine dual
# owner would have passed silently.
_mise_declares() {
    grep -qE "^\[tools\.\"?$1\"?\][[:space:]]*$|^\"?$1\"?[[:space:]]*=" \
        "$MISE_CFG" "$MISE_HOST" 2>/dev/null
}

# (b) One owner per tool: a name may not be both a mise-declared tool and a
# Brewfile formula. Pure config, so it also runs in CI. The exceptions are a
# documented platform split — aqua publishes no macOS build, so mise carries the
# linux declaration and brew carries macOS.
_dual_exempt='btop navi'
_both_owned=""
while read -r _f; do
    [ -n "$_f" ] || continue
    case " $_dual_exempt " in *" $_f "*) continue ;; esac
    if _mise_declares "$_f"; then
        _both_owned+="$_f "
    fi
done < <(_brew_declared)
if [ -n "$_both_owned" ]; then
    _fail "ownership: declared by both mise and brew — $_both_owned"
else
    _ok "ownership: no tool declared by both mise and brew"
fi

# Self-tests for the matcher above: both declaration forms must be recognised, or
# the guard silently misses exactly what it exists for.
check "guard: recognises the table-form declaration (btop)" _mise_declares btop
check "guard: recognises the key-form declaration (kubectl)" _mise_declares kubectl
check "guard: does not claim an undeclared tool" \
    test -z "$(_mise_declares definitely-not-a-tool && echo yes)"

# (a) Every explicitly installed formula must be either declared in a Brewfile or
# exempted here with a reason. Needs this machine's brew state, so it skips on the
# ubuntu CI runner rather than pretending to be green.
declare -A _brew_exempt=(
    [localstack/tap/localstack-cli]="LocalStack CLI; installed once, left unmanaged"
    [tmux-fingers]="tap formula; TPM is the plugin path"
    [trivy]="work tooling — installed for work, never part of this repo's provisioning"
)
if command -v brew >/dev/null 2>&1; then
    _decl=$(_brew_declared)
    _undecl=""
    while read -r _f; do
        [ -n "$_f" ] || continue
        [ -n "${_brew_exempt[$_f]+x}" ] && continue
        printf '%s\n' "$_decl" | grep -qxF "$_f" && continue
        _undecl+="$_f "
    done < <(brew leaves 2>/dev/null)
    if [ -n "$_undecl" ]; then
        _fail "brew: installed but declared nowhere and not exempt — $_undecl"
    else
        _ok "brew: every explicitly installed formula is declared or exempt"
    fi
else
    _skip "brew: every explicitly installed formula is declared or exempt" "brew not installed (CI)"
fi

check_has "Brewfile-base: CaskaydiaCove font cask present" \
    'font-caskaydia-cove-nerd-font' \
    "$DOTFILES/os/macos/brew/.Brewfile-base"

check_has "bootstrap: ensure_nerd_font defined" \
    'ensure_nerd_font' "$DOTFILES/bootstrap.sh"

check "bootstrap: ensure_nerd_font called for linux" bash -c "
    grep -q 'platform.*linux' '$DOTFILES/bootstrap.sh' &&
    grep -q 'ensure_nerd_font' '$DOTFILES/bootstrap.sh'
"

check_has "up.sh: font PS1 script targets NerdFontMono" \
    'NerdFontMono' "$DOTFILES/os/wsl/up.sh"

check_has "alacritty base.toml: font family is CaskaydiaCove Nerd Font Mono" \
    'CaskaydiaCove Nerd Font Mono' \
    "$DOTFILES/base/alacritty/.config/alacritty/base.toml"


# =============================================================================
# 11. PI SHARED-CORE BOUNDARY
# =============================================================================
section "Pi shared-core boundary (no deployment-specific leakage)"

# The shared core under base/pi/.pi/agent/ is copied verbatim onto every
# deployment (laptop stow, agentbox copy). It must stay generic: no knowledge
# of the Telegram bridge, the agentbox appliance, or any host-specific overlay.
# Those concerns live in their host repos (e.g. sw00/homelab owns tg-status /
# confirmation-gate / pi-settings.json). This guard prevents regressions like
# the [telegram] prefix that once leaked into model-switch.ts.
check "pi shared core: no telegram/agentbox/tg-* references (deployment leakage)" \
    bash -c "! grep -rEq 'telegram|agentbox|tg-status|tg-session|confirmation-gate|cf-gateway|pi-telegram|ELEVATE|READ/ASK/DEFER' \
        '$DOTFILES/base/pi/.pi/agent/extensions' \
        '$DOTFILES/base/pi/.pi/agent/agents' \
        '$DOTFILES/base/pi/.pi/agent/APPEND_SYSTEM.md' \
        '$DOTFILES/base/pi/.pi/agent/AGENTS.md' \
        '$DOTFILES/base/pi/.pi/agent/settings.desired.json'"

# The core may not learn a deployment's paths either. Exactly one runtime file may
# name one, and it is the publish guard's default secret store — overridable
# through PI_SECRETS_FILE, which is how a copy on another deployment reads its own
# store instead of a path that is not there. An allowlist of one FILE, not a grep
# for bad names, so a second path fails even when it looks innocent. Test fixtures
# (`*.test.ts`) are excluded on purpose: they name a repo dir nothing reads.
_pi_core_paths=$(grep -rl dotfiles "$DOTFILES/base/pi/.pi/agent" --include='*.ts' \
    | grep -v '\.test\.ts$' | sort)
check "pi shared core: only the publish-guard default names a deployment path" \
    test "$_pi_core_paths" = "$DOTFILES/base/pi/.pi/agent/extensions/publish-guard.ts"

# Public documentation must remain deployment-blind. Host-specific details
# belong in the deployment repository, not this general-purpose public repo.
# Public-surface guard, widened 2026-10-14: this repo is public and must stay
# decoupled from any particular deployment, so the check covers the rest of the
# public surface too — base/fish (agent-facing helper functions) and the smoke
# harness — not just the pi shared core and docs.
check "public surface: no homelab/agentbox/Telegram deployment references" \
    bash -c "! grep -rEi 'homelab|agentbox|telegram|tg-session|tg-status|pi-telegram|ninimon' \
        '$DOTFILES/README.md' '$DOTFILES/AGENTS.md' '$DOTFILES/TODO.md' \
        '$DOTFILES/docs' '$DOTFILES/base/pi' '$DOTFILES/base/fish' \
        '$DOTFILES/pi-smoke.sh' >/dev/null 2>&1"

# The custom model-fallback stack and two diagnostics-only extensions were removed
# (2026-12). Their files must stay gone: re-creating one would re-introduce a guard
# layer the docs no longer describe as attached. A loop, not `! ls <paths>`: ls exits
# non-zero when ANY operand is missing, so the negation would only fail if every one
# of them came back at once. The four deleted *.test.ts files are deliberately not
# listed — a test file alone reintroduces no guard layer.
check "pi: removed extensions stay removed (model-switch, no-powershell, edit-guardian)" \
    bash -c 'for f in "$@"; do [ -e "$f" ] && exit 1; done; exit 0' bash \
        "$DOTFILES/base/pi/.pi/agent/extensions/model-switch.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/no-powershell.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/edit-guardian.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/provider-fallback.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/platform-tools.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/edit-diagnostic.ts"

# L2's infra write gate was deleted 2026-12 (the safety section below says why):
# cc-safety-net's rulebooks cover the same CLIs on the same shell tool, so keeping
# both meant two implementations of one policy and the hand-maintained diff between
# them. The files must stay gone; the secret-path half survives as
# optional/secret-path-guard.ts + lib/secret-paths.ts.
check "pi: the L2 infra write gate stays removed (cc-safety-net owns the CLIs)" \
    bash -c 'for f in "$@"; do [ -e "$f" ] && exit 1; done; exit 0' bash \
        "$DOTFILES/base/pi/.pi/agent/extensions/optional/infra-safety.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/mutation-guard.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/mutation-guard.test.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/classify.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/infra-tables.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/shell-parse.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/script-expand.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/shell-tools.ts"

# A green `node --test` summary is not evidence: a suite whose cases all SKIP, or a
# runner that counted nothing, still exits 0 while passing nothing. So the pass
# count itself is pinned, and `# tests`/`# fail`/`# skipped` have to agree with it —
# a case that silently stopped running cannot be laundered through a green summary.
# Re-pin a count only when the test file gained cases deliberately.
_TS_PIN_PUBLISH_SCAN=33
_TS_PIN_PUBLISH_GUARD=18
# L2's file-tool half: the secret-path predicate and the tool list it gates.
_TS_PIN_SECRET_PATHS=18
# Dispatch-only: the extension is driven by a fake `pi`, so no case needs a tmux server.
_TS_PIN_SETTLE_NOTIFY=6
# Model-list trim: registration dispatch + the roster/models.json sync pins.
_TS_PIN_MODEL_LIST_TRIM=5
# Table repair: the GFM detector, the two mechanical repairs (33 no-separator and
# 7 col-mismatch in the 2026-12-18 scan of 1,339) and the message_end wiring.
_TS_PIN_TABLE_REPAIR=15
_ts_suite_count() {  # <test file in lib/> <expected pass count>
    local file="$1" want="$2" out pass tests failed skipped
    out=$(cd "$DOTFILES/base/pi/.pi/agent/extensions" \
        && node --experimental-strip-types --test "lib/$file" 2>&1)
    pass=$(printf '%s\n' "$out" | sed -n 's/^# pass \([0-9][0-9]*\)$/\1/p')
    tests=$(printf '%s\n' "$out" | sed -n 's/^# tests \([0-9][0-9]*\)$/\1/p')
    failed=$(printf '%s\n' "$out" | sed -n 's/^# fail \([0-9][0-9]*\)$/\1/p')
    skipped=$(printf '%s\n' "$out" | sed -n 's/^# skipped \([0-9][0-9]*\)$/\1/p')
    [[ "$pass" == "$want" && "$tests" == "$want" && "$failed" == 0 && "$skipped" == 0 ]]
}
if [[ "$_CAN_STRIP_TS" -eq 1 ]]; then
    if _full; then
        # L4's pure core: the publish decision (which calls publish, and whether the
        # outgoing text carries a credential) is hermetic and separately counted, so a
        # guard that stopped scanning or a suite that stopped running is visible.
        check "pi: publish-scan suite passes $_TS_PIN_PUBLISH_SCAN/$_TS_PIN_PUBLISH_SCAN (count pinned)" \
            _ts_suite_count publish-scan.test.ts "$_TS_PIN_PUBLISH_SCAN"
        # The window flag is driven through a FAKE pi object, so this suite proves the
        # event choice, the suppression and the fail-safe without touching a tmux server.
        check "pi: settle-notify suite passes $_TS_PIN_SETTLE_NOTIFY/$_TS_PIN_SETTLE_NOTIFY (count pinned)" \
            _ts_suite_count settle-notify.test.ts "$_TS_PIN_SETTLE_NOTIFY"
        # L4's WIRING (handler, scanner process, fail-closed branches) is separately
        # counted: the pure-core suite passing is not evidence that the hook blocks.
        check "pi: publish-guard wiring suite passes $_TS_PIN_PUBLISH_GUARD/$_TS_PIN_PUBLISH_GUARD (count pinned)" \
            _ts_suite_count publish-guard.test.ts "$_TS_PIN_PUBLISH_GUARD"
        check "pi: model-list-trim suite passes $_TS_PIN_MODEL_LIST_TRIM/$_TS_PIN_MODEL_LIST_TRIM (count pinned)" \
            _ts_suite_count model-list-trim.test.ts "$_TS_PIN_MODEL_LIST_TRIM"
        check "pi: table-repair suite passes $_TS_PIN_TABLE_REPAIR/$_TS_PIN_TABLE_REPAIR (count pinned)" \
            _ts_suite_count table-repair.test.ts "$_TS_PIN_TABLE_REPAIR"
    else
        _defer 5
    fi
else
    _skip "pi: publish-scan suite passes $_TS_PIN_PUBLISH_SCAN/$_TS_PIN_PUBLISH_SCAN (count pinned)" \
        "node build lacks --experimental-strip-types TS support (need v23+ or TS-compiled build)"
    # Same gap, same reason: without this line the wiring suite vanished silently
    # on every host whose node cannot strip types.
    _skip "pi: publish-guard wiring suite passes $_TS_PIN_PUBLISH_GUARD/$_TS_PIN_PUBLISH_GUARD (count pinned)" \
        "node build lacks --experimental-strip-types TS support (need v23+ or TS-compiled build)"
    _skip "pi: model-list-trim suite passes $_TS_PIN_MODEL_LIST_TRIM/$_TS_PIN_MODEL_LIST_TRIM (count pinned)" \
        "node build lacks --experimental-strip-types TS support (need v23+ or TS-compiled build)"
    _skip "pi: table-repair suite passes $_TS_PIN_TABLE_REPAIR/$_TS_PIN_TABLE_REPAIR (count pinned)" \
        "node build lacks --experimental-strip-types TS support (need v23+ or TS-compiled build)"
fi

# A root-level *.test.ts would be auto-loaded as an extension; suites live in lib/.
check "pi: extension tests live in lib/ (never auto-loaded as an extension)" \
    bash -c "! ls '$DOTFILES/base/pi/.pi/agent/extensions'/*.test.ts >/dev/null 2>&1"

# A path-less recursive search (pi's grep/find with no path — i.e. how a repo is
# usually searched) walks the worktree, and `secrets/*` is git-tracked, so no ignore
# rule excluded it: measured, a bare `grep GITHUB_TOKEN` from the repo root printed
# the token. ripgrep and fd honour `.ignore`, so one line there closes the shape
# without the L2 gate having to deny every bare `grep` (which would make the repo
# unsearchable). Deliberately NOT `.gitignore`: these files stay tracked and
# addable, and an explicit path is still searched (ignore rules skip only the walk).
check "pi: a path-less search cannot walk into the credential store" \
    bash -c "grep -qx 'secrets/' '$DOTFILES/.ignore'"

# Free-tier model guard: OpenCode Go's free models are suffixed with -free and
# train on data. The shared-core Pi config must not route prompts or web-search
# summaries through them.
check "pi: no free-tier (-free) models in shared-core config" \
    bash -c "python3 -c \"
import json, sys

def bail_free(models, where):
    for m in models:
        if type(m) is str and m.endswith('-free'):
            sys.stderr.write('free-tier model in %s: %s\\n' % (where, m))
            sys.exit(1)

with open('$DOTFILES/base/pi/.pi/web-search.json') as f:
    ws = json.load(f)
bail_free([ws.get('summaryModel', '')], 'web-search.json:summaryModel')

with open('$DOTFILES/base/pi/.pi/agent/settings.desired.json') as f:
    s = json.load(f)
bail_free([s.get('defaultModel', '')], 'settings.json:defaultModel')
bail_free(s.get('enabledModels', []), 'settings.json:enabledModels')
# The custom fallback stack is gone (model-switch.ts deleted): these keys had no
# reader but that extension, so a resurrected one must not look configured.
for dead in ('rateLimitFallbacks', 'rateLimitFallbackStatuses',
             'rateLimitFallbackRecoveryCooldownSec', 'providerFallbacks'):
    if dead in s:
        sys.stderr.write('dead fallback key back in settings.json: %s\\n' % dead)
        sys.exit(1)
\""


# =============================================================================
# The search route is brave → exa, and it is only alive while NO scalar
# `provider`/`searchProvider` key exists: pi-web-access gives a scalar precedence
# over `searchRouting`, and the curator's provider picker writes that scalar back
# through the stowed symlink into this tracked file — dirtying the repo AND
# silently disabling the route. So assert the ABSENCE, not just the route, or
# that footgun ships green. The key half is a policy pin (docs/AGENT-SAFETY.md §5):
# each key is one `!` getter call naming the store variable, because this repo is
# public and a value must never reach this file. Pinned EXACTLY rather than "either
# form": a revert to a `$NAME` env reference would otherwise ship green and re-break
# every session that never ran `creds`. The base URLs are pinned absent because they
# decide where the key is sent, and a `!` getter would carry it there as happily. The
# env channel (`BRAVE_BASE_URL`/`EXA_BASE_URL`, utils.ts resolveApiBaseUrl) outranks
# config and is out of scope here: it belongs to the launching environment, which no
# agent sets for its own parent.
check "pi: web-search routes brave -> exa with no scalar provider" \
    bash -c "python3 -c \"
import json, sys
ws = json.load(open('$DOTFILES/base/pi/.pi/web-search.json'))
scalars = [k for k in ('provider', 'searchProvider') if k in ws]
if scalars:
    sys.stderr.write('scalar %r present: searchRouting is dead config\\n' % (scalars,))
    sys.exit(1)
route = ws.get('searchRouting') or {}
if route.get('providers') != ['brave', 'exa']:
    sys.stderr.write('searchRouting.providers must be [brave, exa]: %r\\n' % (route.get('providers'),))
    sys.exit(1)
need = {'quota', 'transient', 'network', 'invalid-response', 'empty'}
missing = need - set(route.get('fallbackOn') or [])
if missing:
    sys.stderr.write('searchRouting.fallbackOn missing %r\\n' % (sorted(missing),))
    sys.exit(1)
allowed = set((ws.get('webSearch') or {}).get('allowedProviders') or [])
if not {'brave', 'exa'} <= allowed:
    sys.stderr.write('webSearch.allowedProviders must allow brave and exa: %r\\n' % (sorted(allowed),))
    sys.exit(1)
fc = ws.get('fetchContent') or {}
if str(fc.get('curl', '')) != 'curl_chrome146':
    sys.stderr.write('fetchContent.curl must be exactly curl_chrome146: %r\\n' % (fc.get('curl'),))
    sys.exit(1)
want = {'braveApiKey': '!~/bin/web-search-key BRAVE_SEARCH_API_KEY',
        'exaApiKey': '!~/bin/web-search-key EXA_SEARCH_API_KEY'}
for field, accepted in want.items():
    if str(ws.get(field, '')) != accepted:
        sys.stderr.write('%s must be exactly %r (a value never reaches this file)\n' % (field, accepted))
        sys.exit(1)
for field in ('braveBaseUrl', 'exaBaseUrl'):
    if field in ws:
        sys.stderr.write('%s would redirect the key; it must be absent\n' % (field,))
        sys.exit(1)
\""

# /curator is pi-web-access' only writer that calls saveConfig(): it writes through
# this stowed symlink into the tracked file (dirties the repo), and its provider picker
# writes the scalar `provider` that silently kills the brave -> exa route above. So the
# command is UNREGISTERED (index.ts isCommandEnabled honours commands.<name>.enabled),
# not merely pinned: the write path is gone rather than detected afterwards. The two
# value pins below are the backstop for the per-call `workflow` parameter, which
# survives the command because web_search/source_check accept it on any call.
check "pi: /curator is disabled and workflow pinned to none" \
    bash -c "python3 -c \"
import json, sys
ws = json.load(open('$DOTFILES/base/pi/.pi/web-search.json'))
curator = (ws.get('commands') or {}).get('curator') or {}
if curator.get('enabled') is not False:
    sys.stderr.write('commands.curator.enabled must be false: %r\\n' % (curator,))
    sys.exit(1)
if ws.get('workflow') != 'none':
    sys.stderr.write('workflow must be none: %r\\n' % (ws.get('workflow'),))
    sys.exit(1)
\""

# Removed 2026-11-21: measured on pi-web-access 0.48.0, its SSRF guard rejects a LAN
# `firecrawlBaseUrl` without `ssrf.allowRanges`. Re-entry needs a host-level override for
# web-search.json (one stowed symlink — GOTCHAS) plus that range, not a base edit.
check_not "pi: no firecrawl* fetch shim in web-search.json (Eyes shim, removed 2026-11-21)" \
    '[Ff]irecrawl' "$DOTFILES/base/pi/.pi/web-search.json"

# The wrapper name and the mise pin move together, so assert the pairing on a host
# that has the wrapper: `curl_chrome146` resolves through mise (shim or activated
# PATH; a brew copy would mean two owners) into the pinned curl-impersonate install.
# Upstream's release binary prints `curl-impersonate/local` rather than the release
# tag, so the version comes from mise's resolution, not from `--version`. CI installs
# no mise, so a host without the wrapper skips rather than fails.
if command -v curl_chrome146 >/dev/null 2>&1; then
    _CI_PIN=$(_table_block '[tools."github:lexiforest/curl-impersonate"]' \
        | sed -n 's/^version[[:space:]]*=[[:space:]]*"\([0-9.]*\)"$/\1/p')
    check "pi: curl_chrome146 is mise-owned and matches the pinned curl-impersonate version" \
        bash -c 'p=$(command -v curl_chrome146); [ -n "$1" ] || exit 1
                 r=$(mise -C "$HOME" which curl_chrome146 2>/dev/null) || exit 1
                 [ -x "$r" ] && [[ $r == "$HOME/.local/share/mise/installs/github-lexiforest-curl-impersonate/$1/"* ]] || exit 1
                 [[ $p == "$HOME/.local/share/mise/shims/"* || $p == "$r" ]] || exit 1
                 curl_chrome146 --version 2>/dev/null | grep -q "IMPERSONATE"' _ "$_CI_PIN"
else
    _skip "pi: curl_chrome146 is mise-owned and matches the pinned curl-impersonate version" \
        "curl_chrome146 not on PATH (mise install; pin is github:lexiforest/curl-impersonate)"
fi

# The getter that pin names: one key per call, for pi-web-access' `!command` credential
# form (docs/AGENT-SAFETY.md §5). Static half here, behaviour on a sandboxed HOME below.
_WSEARCH_KEY="$DOTFILES/base/pi/bin/web-search-key"
check "web-search-key: is executable (pi-web-access execs it directly)" test -x "$_WSEARCH_KEY"
check "web-search-key: parses (sh -n)" sh -n "$_WSEARCH_KEY"
check_full "web-search-key: shellcheck clean as POSIX sh" shellcheck -S warning -s sh "$_WSEARCH_KEY"

# Behaviour, on a sandboxed HOME: this is a credential path, so the refusal matters more
# than the happy path. Every value here is fake and invented; nothing reads the real
# store. The third variable IS in the fixture store and off the allowlist — a fixture
# with only allowlisted names proves nothing about the allowlist.
_wsk_d=$(mktemp -d) || {
    echo "mktemp failed; the fixture writes fake stores under it" >&2
    exit 1
}
_wsk_h="$_wsk_d/home"
mkdir -p "$_wsk_h/dotfiles/secrets" "$_wsk_d/locked/dotfiles/secrets" "$_wsk_d/sparse/dotfiles/secrets"
printf '%s\n' 'set -gx BRAVE_SEARCH_API_KEY fake-brave' 'set -gx EXA_SEARCH_API_KEY fake-exa' \
    'set -gx OTHER_TOKEN fake-other' >"$_wsk_h/dotfiles/secrets/env.fish"
printf '%s\n' 'set -gx BRAVE_SEARCH_API_KEY fake-brave' >"$_wsk_d/sparse/dotfiles/secrets/env.fish"
# git-crypt ciphertext is READABLE, so a lock is only detectable by its magic — the same
# one the L0 probe above relies on. This asserts the OUTCOME (nothing is handed out), not
# which guard fired: measured 2026-11-21, fish refuses a NUL-bearing file outright, so
# disabling the header test still ends in the empty-result guard. The header test is
# defence in depth (an interpreter never parses those bytes) and is deliberately not
# asserted as the mechanism; the empty-result guard gets its own case just below.
printf '\0GITCRYPT\0\n' >"$_wsk_d/locked/dotfiles/secrets/env.fish"
printf 'set -gx BRAVE_SEARCH_API_KEY fake-leaked\n' >>"$_wsk_d/locked/dotfiles/secrets/env.fish"
check_full "web-search-key: a store variable off the allowlist is refused" \
    bash -c 'HOME="$1" "$2" OTHER_TOKEN >/dev/null 2>&1; [ $? -eq 2 ]' _ "$_wsk_h" "$_WSEARCH_KEY"
# The header refusal names itself on stderr before fish is ever consulted, so this case
# runs ungated — and it is the only assertion that can fail if the header guard is
# deleted (fish refuses NUL of its own accord, so the outcome-only case below stays
# green without it).
check_full "web-search-key: a locked store says so, before fish is consulted" \
    bash -c 'HOME="$1" "$2" BRAVE_SEARCH_API_KEY 2>&1 >/dev/null | grep -q "git-crypt locked"' \
    _ "$_wsk_d/locked" "$_WSEARCH_KEY"
# Everything below has to reach fish, so on a host without it the getter fails for the
# wrong reason and an `[ -z "$out" ] && [ "$st" -ne 0 ]` shape would pass regardless of
# the guard under test. Gated, not merely skipped into a shared `if`.
if command -v fish >/dev/null 2>&1; then
    check_full "web-search-key: a git-crypt-locked store hands out nothing" \
        bash -c 'out=$(HOME="$1" "$2" BRAVE_SEARCH_API_KEY 2>/dev/null); st=$?; [ -z "$out" ] && [ "$st" -ne 0 ]' \
        _ "$_wsk_d/locked" "$_WSEARCH_KEY"
    # Allowlisted, but the store defines no such value — the guard a locked store falls
    # through to, so it is asserted directly. Delete the empty-result check and this goes
    # green while handing out an empty key: the failure becomes "search gets nothing".
    check_full "web-search-key: an allowlisted name the store does not define is refused" \
        bash -c 'out=$(HOME="$1" "$2" EXA_SEARCH_API_KEY 2>/dev/null); st=$?; [ -z "$out" ] && [ "$st" -ne 0 ]' \
        _ "$_wsk_d/sparse" "$_WSEARCH_KEY"
    check_full "web-search-key: an allowlisted name prints exactly its value" \
        bash -c '[ "$(HOME="$1" "$2" BRAVE_SEARCH_API_KEY)" = fake-brave ]' _ "$_wsk_h" "$_WSEARCH_KEY"
    # The daemon's PATH need not carry Homebrew, and the bug this fixes lives on the
    # daemon path: the absolute-path fallback is the mechanism, so it is worth asserting.
    # Not the same case in CI — there fish is on /usr/bin, already on the test's PATH.
    check_full "web-search-key: finds fish with a PATH that has no Homebrew" \
        bash -c '[ "$(env -i HOME="$1" PATH=/usr/bin:/bin "$2" EXA_SEARCH_API_KEY)" = fake-exa ]' \
        _ "$_wsk_h" "$_WSEARCH_KEY"
else
    # Fast mode already counted these four as deferred (`check_full` -> `_defer`); printing
    # them as skipped-with-needs would double-count and misreport why.
    if _full; then
        _skip "web-search-key: a git-crypt-locked store hands out nothing" "fish is not installed"
        _skip "web-search-key: an allowlisted name the store does not define is refused" "fish is not installed"
        _skip "web-search-key: an allowlisted name prints exactly its value" "fish is not installed"
        _skip "web-search-key: finds fish with a PATH that has no Homebrew" "fish is not installed"
    else
        _defer 4
    fi
fi
rm -rf "$_wsk_d"

# The route is a privacy statement before it is a configuration, and the claim
# that matters is the NEGATIVE one: Exa's ZDR is an Enterprise-only feature
# (exa.ai/docs/admin/security/zero-data-retention) and its privacy policy says
# query data trains models, so a row implying peer-level ZDR would be a lie the
# README tells about this host. Python, not check_has: the row is
# pipe-delimited markdown, and ERE would read every `|` as alternation — a
# pattern that matches anything proves nothing.
check "pi: README ZDR table states Exa has no ZDR (Enterprise-only)" \
    bash -c "python3 -c \"
import sys
rows = [l for l in open('$DOTFILES/base/pi/README.md') if 'Exa (keyed API)' in l]
if len(rows) != 1:
    sys.stderr.write('expected exactly one Exa ZDR row, found %d\\n' % (len(rows),))
    sys.exit(1)
cells = [c.strip() for c in rows[0].strip().strip('|').split('|')]
if len(cells) != 4:
    sys.stderr.write('Exa row must have 4 cells: %r\\n' % (cells,))
    sys.exit(1)
training, retention = cells[2], cells[3]
if 'Enterprise' not in retention or 'Zero' in retention:
    sys.stderr.write('Exa RETENTION cell must state Enterprise-only, never Zero: %r\\n' % (retention,))
    sys.exit(1)
if training.lower().startswith('no'):
    sys.stderr.write('Exa TRAINING cell must not claim no-training: %r\\n' % (training,))
    sys.exit(1)
\""

# 12. NEOVIM SMOKE TEST
# pi-claude-auth → pi-claude-bridge migration. pi-claude-auth copied Claude
# Code's Keychain credential into pi's anthropic auth.json slot and re-synced it
# every 5 minutes, so pi and the claude CLI rotated the same refresh token.
# Route B: the bridge inherits Claude Code's own auth and stays INSTALLED for
# deliberate `--model claude-bridge/...` escalation, but the curated picker is
# the five semantic rotate groups. pi holds
# no direct opencode-go credential and declares no such provider. pi's
# native `/login` route is third-party-repriced and keeps no credential
# (docs/GOTCHAS.md), so an `anthropic/*` pin here would 400 or bill extra usage.
check_not "pi settings: pi-claude-auth package removed (migrated to claude-bridge)" \
    'pi-claude-auth' "$DOTFILES/base/pi/.pi/agent/settings.desired.json"

check_has "pi settings: claude-bridge declared as a package" \
    'npm:pi-claude-bridge' "$DOTFILES/base/pi/.pi/agent/settings.desired.json"

check "pi settings: curated picker is exactly the template's groups" \
    python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
tpl = json.load(open(sys.argv[2]))
gids = {"magpie/group/" + g["id"] for g in tpl.get("groups", [])}
want = gids
enabled = s.get("enabledModels", [])
if len(enabled) != len(set(enabled)):
    sys.exit("duplicate entries in enabledModels: %r" % (enabled,))
if set(enabled) != want:
    sys.exit("enabledModels differs from the curated set: missing=%r extra=%r"
             % (sorted(want - set(enabled)), sorted(set(enabled) - want)))
' "$DOTFILES/base/pi/.pi/agent/settings.desired.json" \
  "$DOTFILES/base/magpie/desired.json"
check "pi settings: default provider is magpie and default model is the deepseek rotate group" \
    python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
if s.get("defaultProvider") != "magpie" or s.get("defaultModel") != "group/deepseek-v4.1-flash":
    sys.exit("default is %r/%r, want magpie/group/deepseek-v4.1-flash"
             % (s.get("defaultProvider"), s.get("defaultModel")))
' "$DOTFILES/base/pi/.pi/agent/settings.desired.json"

# Bridge releases BEFORE 0.13.0 wrote `startupNoticeShown` into claude-bridge.json
# the first time they showed their settings notice — through the stowed symlink,
# dirtying this repo; 0.13.0 only reads the config (TODO.md). plan + askClaude.enabled
# stay declared as the legacy guard those releases needed. Guard both keys, not either.
check "pi: claude-bridge.json carries the legacy notice-suppression keys" \
    bash -c "grep -qE '\"plan\"' '$DOTFILES/base/pi/.pi/agent/claude-bridge.json' && \
             grep -qE '\"enabled\"' '$DOTFILES/base/pi/.pi/agent/claude-bridge.json'"

# /chat, /check and /change were replaced by pi's own flags (--model, -xt) in
# 2026-12. The extension reproduced the model selector and the tool denylist, and
# its /check shell gate duplicated L2's predicate. The files must stay gone, and
# the alias carries the read-only gate now: a denylist over the inherited set, so
# read/bash survive (the <skills> section needs one of them active).
check "pi: the modes extension stays removed (flags + pi-check alias replace it)" \
    bash -c 'for f in "$@"; do [ -e "$f" ] && exit 1; done; exit 0' bash \
        "$DOTFILES/base/pi/.pi/agent/extensions/optional/modes/index.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/check-mode.ts" \
        "$DOTFILES/base/pi/.pi/agent/extensions/lib/check-mode.test.ts"
check_has "fish: pi-check is the read-only posture (indirect writers hidden)" \
    '\-xt edit,write,AskClaude,subagent' "$DOTFILES/base/fish/.config/fish/functions/pi-check.fish"

# kimi left the roster (2 cycle entries) and /chat's model pin. One of the two
# entries (`opencode-go/kimi-k2.6`) no longer existed, so every pi start warned
# "No models match pattern". Tombstone both so they cannot creep back.
check_not "pi settings: kimi removed from the cycle set" \
    'kimi' "$DOTFILES/base/pi/.pi/agent/settings.desired.json"

# The unused OpenRouter provider registration (two stale manual models and an
# OPENROUTER_API_KEY reference) is gone; magpie is the only non-direct route.
check_not "pi models: unused OpenRouter provider removed" \
    'openrouter' "$DOTFILES/base/pi/.pi/agent/models.json"
# Keep the roster tombstones: a retired model must not return under any provider.
check_not "pi models: retired kimi models stay out of models.json" \
    'kimi' "$DOTFILES/base/pi/.pi/agent/models.json"
check_not "pi models: retired haiku models stay out of models.json" \
    'claude-haiku' "$DOTFILES/base/pi/.pi/agent/models.json"

# The roster table calls one model the daily driver, the README says web
# summarisation follows it, and the worker subagent is that same role. All three
# pins must name ONE id — the deepseek-v4-flash / v4.1-flash split survived
# unnoticed for exactly as long as nothing compared them.
check "pi: daily driver is one id (settings, worker and driver agents, web-search summary)" \
    bash -c "python3 -c \"
import json, sys
d = json.load(open('$DOTFILES/base/pi/.pi/agent/settings.desired.json'))
# `defaultModel` is bare by contract (settings.md): a qualified id there is
# ignored at startup, so this pairing is what the checked-in default MEANS.
d = d.get('defaultProvider', '') + '/' + d['defaultModel']
w = json.load(open('$DOTFILES/base/pi/.pi/web-search.json'))['summaryModel']
pins = {}
for name in ('worker', 'driver'):
    for line in open('$DOTFILES/base/pi/.pi/agent/agents/' + name + '.md'):
        if line.startswith('model: '):
            pins[name] = line[len('model: '):].strip()
            break
if len({d, w, pins['worker'], pins['driver']}) != 1:
    sys.stderr.write('daily driver forked: settings=%r worker=%r driver=%r summary=%r\\n'
                     % (d, pins['worker'], pins['driver'], w))
    sys.exit(1)
\""

# Every agent pins a model, and the roster table documents each role. A pin
# swapped in an agent file but not reflected in the README — or a row left
# pointing at a model nobody pins — is the drift class the deepseek-v4/v4.1
# split thrived in.
# Matched as a BACKTICKED id, not a bare substring. A bare `m not in readme`
# was satisfied by the longer id of a related row: once `opencode-go/glm-5.3-flash`
# gained a roster row, deleting the oracle's `opencode-go/glm-5.3` row still passed.
check "pi: every agent model pin is documented in the README roster" \
    bash -c "python3 -c \"
import glob, sys
tick = chr(96)
readme = open('$DOTFILES/base/pi/README.md').read()
missing = []
for f in sorted(glob.glob('$DOTFILES/base/pi/.pi/agent/agents/*.md')):
    for line in open(f):
        if line.startswith('model: '):
            m = line[len('model: '):].strip()
            if tick + m + tick not in readme:
                missing.append(f.split('/')[-1] + ' -> ' + m)
            break
if missing:
    sys.stderr.write('undocumented agent pins: %s\\n' % ', '.join(missing))
    sys.exit(1)
\""
# The other direction the comment above promises: every curated magpie/group row in
# the roster table must still name an enabled model. Manual rows (claude-bridge)
# sit outside the picker and are exempt.
check "pi: every magpie/group row in the README roster is an enabled model" \
    python3 -c '
import json, re, sys
tick = chr(96)
readme = open(sys.argv[1]).read()
enabled = set(json.load(open(sys.argv[2])).get("enabledModels", []))
rows = set(re.findall(tick + r"(magpie/group/[a-z0-9.-]+)" + tick, readme))
if not rows:
    sys.exit("no magpie/group rows found in the README roster")
stale = sorted(rows - enabled)
if stale:
    sys.exit("README rows name models that are not enabled: %s" % ", ".join(stale))
' "$DOTFILES/base/pi/README.md" "$DOTFILES/base/pi/.pi/agent/settings.desired.json"

# Agents must request the hypa tools, not the builtins they replace: pi-hypa's
# replace filter drops a builtin only when its hypa twin is in the SAME tool
# list, so an agent asking for `bash` gets native bash. That is still gated —
# SHELL_TOOLS in publish-guard.ts lists "bash" and "hypa_shell", and the publish
# guard reads that one list — but the hypa
# twin is what the rest of the stack (paths, truncation) is
# written against, so the agent lists stay hypa-only. The web-access extension's
# tools are the one exception, and only the research agent names them: without a
# name in `tools:` the subagent process loads the extension and cannot call it.
_native_agent_tools=$(grep -REn '^tools:.*(^|[^_a-z])(bash|read|grep|find|ls)([^_a-z]|$)' \
    "$DOTFILES"/base/pi/.pi/agent/agents/ 2>/dev/null || true)
check "pi: agents request the hypa tools, not the replaced builtins" \
    test -z "$_native_agent_tools"

# pi does not validate --tools: it filters the list against what is registered,
# so a typo (`hypa_grp`) silently leaves that agent without the tool.
_bad_agent_tools=$(grep -hE '^tools:' "$DOTFILES"/base/pi/.pi/agent/agents/*.md \
    | tr ',' '\n' | sed -E 's/^tools:[[:space:]]*//' | tr -d ' ' \
    | grep -v '^$' | grep -vE '^(hypa_read|hypa_grep|hypa_find|hypa_ls|hypa_shell|edit|write|web_search|fetch_content|get_search_content|source_check)$' \
    | sort -u || true)
check "pi: agent tools: lists use only known tool names" \
    test -z "$_bad_agent_tools"

# Hypa runs ADDITIVE and the skills gate is satisfied by HIDING read/bash, never
# by removing them. PiG/pi render the <skills> section only while a builtin read
# or bash is active (measured 2026-12: `-xt read,bash` drops the block, `-xt
# read` keeps it), and pi-hypa's replace mode removes both through
# setActiveTools() — so every /skill: went silently undiscoverable while the
# listing vanished from the prompt. loadout-guard.ts keeps them active and drops
# only their declarations, via prepareLoadout's hiddenDeclarations (the pattern
# pi documents for orchestrating tools; lean-ctx issue #2260 is the same bug).
_hypa_mode=$(sed -n 's/.*"mode"[[:space:]]*:[[:space:]]*"\([a-z]*\)".*/\1/p' \
    "$DOTFILES/base/pi/.hypa-pi/config.json" 2>/dev/null)
check "pi: hypa runs additive (replace mode kills the skills section)" \
    test "$_hypa_mode" = additive
_guard_ts="$DOTFILES/base/pi/.pi/agent/extensions/loadout-guard.ts"
check "pi: loadout-guard hides read and bash declarations" \
    grep -q '\[.read., .bash.' "$_guard_ts"
# Paseo's model list is pi's RPC catalogue, trimmed by this extension; without it the
# list is every model of every provider (docs/GOTCHAS.md).
_trim_ts="$DOTFILES/base/pi/.pi/agent/extensions/model-list-trim.ts"
check "pi: model-list-trim trims only claude-bridge (opencode-go left pi)" \
    bash -c 'test -f "$1" && ! grep -q "register(\"opencode-go\"" "$1" && grep -q "register(\"claude-bridge\"" "$1" && grep -q "session_start" "$1"' _ "$_trim_ts"
check_not "pi: README no longer documents hypa replace mode" \
    'in \*\*replace mode\*\*' "$DOTFILES/base/pi/README.md"

# Behavioural, zero tokens: the session file records the system prompt before
# the first model call, so a bogus model id (provider 400) is enough to read it.
# Properties only, never counts — the declared set varies with flags and env.
# Guards the whole chain at once: a PiG upgrade that drops hiddenDeclarations
# puts read/bash back in the tool list, and a dead loadout-guard does the same.
# Caveat: it reads the LIVE stowed tree (~/.pi/agent, ~/.hypa-pi), so after
# editing base/pi run `stow --restow --no-folding -d base -t ~ pi` first — in a
# wt worktree this check validates the main checkout, not the branch. The branch
# half (additive mode in the stowed config) is the static assert above.
if command -v pig >/dev/null 2>&1; then
    _sk_dir=$(mktemp -d)
    PIG_USE_PI_DIRS=1 pig -p --session-dir "$_sk_dir" \
        --model magpie/group/__skills_probe__ x >/dev/null 2>&1 || true
    _sk_out=$(python3 -c '
import glob, json, os, sys
files = sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl")), key=os.path.getmtime)
for line in files and open(files[-1]) or []:
    rec = json.loads(line)
    msg = rec.get("message") or {}
    if rec.get("type") == "message" and msg.get("role") == "system":
        sections = msg.get("sections") or {}
        text = sections.get("tools") or ""
        hidden = all("\n- %s:" % n not in text for n in ("read", "bash"))
        kept = {"read", "bash"} <= {t.get("name") for t in (msg.get("toolsAdded") or [])}
        print("skills=%d hidden=%d kept=%d" % ("skills" in sections, hidden, kept))
        break
else:
    print("no-system-record")
' "$_sk_dir")
    rm -rf "$_sk_dir"
    check "pi: live prompt lists skills and hides read/bash (not removes them)" \
        test "$_sk_out" = "skills=1 hidden=1 kept=1"
else
    _skip "pi: live prompt lists skills and hides read/bash (not removes them)" "pig not on PATH"
fi

# APPEND_SYSTEM.md rides on every request. It survived two "lean pass" commits
# and regrew to 817 words through incident-driven additions: omission without a
# budget is a phase, not a policy. Any future bump must name the incident behind
# it (see .pi/plans/prompt-slimming.md — host-local, never committed).
# 2026-12 (ponytail): while ponytail mode is active its pi-extension injects its own
# SKILL.md body every session (hooks/ponytail-instructions.js), so the smallest-diff,
# scope-before-writing and one-small-test rules cost bytes twice. That paragraph went;
# the rest was prose compression apart from the routine-fix guard and the review
# follow-through, which the reviewer put back. 498 -> 337. The agent roster and both
# skills stayed ("roster is load-bearing", .pi/plans/retire-agent-contexts.md), so the
# delegation section and the make-it-so line stayed too. 500 -> 340.
_append_words=$(wc -w < "$DOTFILES/base/pi/.pi/agent/APPEND_SYSTEM.md" | tr -d ' ')
check "pi: APPEND_SYSTEM.md within its word budget ($_append_words/340)" \
    test "$_append_words" -le 340
# The other two always-on layers had NO budget, and that is where the growth went: the
# 2026-10-09 slim took APPEND to 498 while the repo AGENTS grew 763 -> 1,168, leaving
# the always-on total 63 words HIGHER than before the exercise. Per-layer budgets, not
# one total: each layer has a different owner and growth rate, and a total cap would
# make project knowledge outbid global rules.
# Global AGENTS' recorded target was 138 words (TODO "prompt-slim watch"). The
# 2026-11-23 trim closed that gap by compressing four sections rather than deleting
# any, so the cap now sits at the target it was frozen above. A bump must name the
# incident behind it, same rule as APPEND.
# 2026-12-05 (prose): the prose rules first shipped as a `prose` skill and were
# measured on deepseek-v4.1-flash (3 headless runs whose tasks were named in the
# description): none read the body. Listed is not loaded, so the rules need
# always-on bytes. 138 -> 236.
_global_agents_words=$(wc -w < "$DOTFILES/base/pi/.pi/agent/AGENTS.md" | tr -d ' ')
check "pi: global AGENTS.md within its word budget ($_global_agents_words/236)" \
    test "$_global_agents_words" -le 236
_repo_agents_words=$(wc -w < "$DOTFILES/AGENTS.md" | tr -d ' ')
# 2026-11-23 (polling): a 24h session on glm-5.3 spent 7.5h asleep inside model
# turns — 156 `sleep` calls, $10.65 of polling, 42 cold re-entries at $0.157 each
# against $0.019 warm. The rule has to be always-on; detail moved to
# docs/POLLING.md to keep the bullet to one line. 1200 -> 1251.
check "repo AGENTS.md within its word budget ($_repo_agents_words/1251)" \
    test "$_repo_agents_words" -le 1251
# The cross-layer stack contract is a separate doc so the always-on map stays under
# budget: an unlinked doc goes unread (same rule as docs/WT.md).
_STACK_DOC="$DOTFILES/docs/STACK.md"
check "docs: STACK.md exists and is non-empty" test -s "$_STACK_DOC"
check_has "AGENTS.md: points at docs/STACK.md" 'docs/STACK\.md' "$DOTFILES/AGENTS.md"
check_not "docs: STACK.md cites no host-local plan" '\.pi/plans' "$_STACK_DOC"
# =============================================================================
section "Neovim smoke test"

if command -v nvim >/dev/null 2>&1; then
    # Parse-only check: verify all Lua config files have valid syntax.
    # This catches typos, wrong module names, and API breakage without
    # needing to bootstrap the full lazy.nvim plugin ecosystem.
    # A full startup test with plugins lives in the CI workflow.
    # -u NONE skips the user init.lua (may be broken on a fresh host and
    # otherwise blocks headless startup on a "Press ENTER" prompt);
    # qa! force-quits past the "no write since last change" error.
    _nvim_lua_errors=0
    while IFS= read -r -d '' _f; do
        if ! nvim -u NONE --headless -c "luafile $_f" -c 'qa!' 2>/dev/null; then
            _nvim_lua_errors=$((_nvim_lua_errors + 1))
        fi
    done < <(find "$DOTFILES/base/nvim/.config/nvim/lua" -name '*.lua' -print0)

    if [[ $_nvim_lua_errors -eq 0 ]]; then
        _ok "nvim: all Lua config files parse without syntax errors"
    else
        _fail "nvim: $_nvim_lua_errors Lua config file(s) have syntax errors"
    fi

    _TS="$DOTFILES/base/nvim/.config/nvim/lua/plugins/treesitter.lua"
    # Assert against CODE only: strip `--` line comments first, so an
    # explanatory comment can't make a grep guard pass vacuously (the old
    # `defer_fn` guard once went green off the phrase "no vim.defer_fn" in a
    # comment after the real defer_fn was removed; the `nvim-treesitter%.configs`
    # guard was also blind — `%` is a Lua escape, but grep -E is ERE where `%`
    # is literal, so it could never match the real `nvim-treesitter.configs`).
    # v1.0 installs parsers via `setup { ensure_install = {...} }` (singular);
    # deferral is internal. ERE escapes: `\.` for a literal dot, `\b` word
    # boundary (`ensure_install\b` must NOT match the old `ensure_installed`).
    check "nvim: treesitter uses v1.0 ensure_install API" \
        bash -c "sed 's/--.*\$//' '$_TS' | grep -qE 'ensure_install\b'"
    check "nvim: treesitter does not use old ensure_installed key" \
        bash -c "! sed 's/--.*\$//' '$_TS' | grep -qE 'ensure_installed'"
    check "nvim: treesitter does not use old .configs module" \
        bash -c "! sed 's/--.*\$//' '$_TS' | grep -qE 'nvim-treesitter\.configs'"
    check "nvim: treesitter highlighting uses vim.treesitter.start" \
        bash -c "sed 's/--.*\$//' '$_TS' | grep -qE 'vim\.treesitter\.start'"
else
    _skip "nvim: config loads without errors" "nvim not installed"
fi
# =============================================================================
# 13. TOKENTELEMETRY
# =============================================================================
if [[ -d "$DOTFILES/base/tokentelemetry" ]]; then
    section "TokenTelemetry  [GREEN]"

    _TT_COMPOSE="$DOTFILES/base/tokentelemetry/.config/tokentelemetry/compose.pi.yml"
    _TT_ENV="$DOTFILES/base/tokentelemetry/.config/tokentelemetry/env.tt"

    check "tt: compose file exists" test -f "$_TT_COMPOSE"
    check "tt: env file exists" test -f "$_TT_ENV"
    check "tt: README.md exists" test -f "$DOTFILES/base/tokentelemetry/README.md"
    check "tt: UPSTREAM.md exists" test -f "$DOTFILES/base/tokentelemetry/UPSTREAM.md"

    # Image digests must be pinned with @sha256: in env.tt
    check_has "tt: backend image pinned with @sha256:" \
        'TT_BACKEND_IMAGE=.*@sha256:[0-9a-f]{64}' "$_TT_ENV"
    check_has "tt: frontend image pinned with @sha256:" \
        'TT_FRONTEND_IMAGE=.*@sha256:[0-9a-f]{64}' "$_TT_ENV"

    # Loopback-only port binding
    check_has "tt: backend binds to 127.0.0.1 only" \
        '127\.0\.0\.1:\$\{TT_BACKEND_PORT' "$_TT_COMPOSE"
    check_has "tt: frontend binds to 127.0.0.1 only" \
        '127\.0\.0\.1:\$\{TT_FRONTEND_PORT' "$_TT_COMPOSE"

    # Pi + Claude Code sessions mount
    check_has "tt: ~/.pi mounted read-only" \
        'HOME}/.pi:/root/.pi:ro' "$_TT_COMPOSE"
    check_has "tt: ~/.claude mounted read-only" \
        'HOME}/.claude:/root/.claude:ro' "$_TT_COMPOSE"

    # Data bind-mount (not named volume)
    check_has "tt: data dir bind-mounted on host" \
        'local/share/tokentelemetry' "$_TT_COMPOSE"

    # No build: blocks — must use pre-built images
    check_not "tt: no build blocks (uses pre-built images)" \
        '^\s+build:' "$_TT_COMPOSE"

    # Compose file must parse cleanly (skip if docker / compose plugin
    # not callable — Docker Desktop's WSL shim makes `command -v docker`
    # succeed even when WSL integration is off for this distro).
    # `docker compose config -q` is purely client-side; daemon-up is NOT required.
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        check "tt: compose file parses" \
            docker compose -f "$_TT_COMPOSE" --env-file "$_TT_ENV" config -q
    else
        _skip "tt: compose file parses" "docker / compose plugin not callable in this env"
    fi

    # fish tt function
    _TT_FISH="$DOTFILES/base/fish/.config/fish/functions/tt.fish"
    if [[ -f "$_TT_FISH" ]]; then
        check "tt: tt.fish exists in base/fish" test -f "$_TT_FISH"
        if command -v fish >/dev/null 2>&1; then
            check "tt: tt.fish parses (fish -n)" \
                fish -n "$_TT_FISH"
        fi
    fi
fi



# =============================================================================
# ── pi session retention ─────────────────────────────────────────────────────
# Session transcripts are disposable runtime state, but the age gate is
# load-bearing: an edit that dropped -mtime would turn this into "delete every
# session". pi has no retention setting of its own.
section "Pi session retention"

_PI_PRUNE="$DOTFILES/base/fish/.config/fish/functions/pi-prune-sessions.fish"
check "pi-prune-sessions: function exists in base/fish" test -f "$_PI_PRUNE"
if command -v fish >/dev/null 2>&1; then
    check "pi-prune-sessions: parses (fish -n)" \
        fish -n "$_PI_PRUNE"
fi
check_has "pi-prune-sessions: keeps the -mtime age gate" \
    '[[:space:]]-mtime' "$_PI_PRUNE"
check "pi-prune-sessions: every -delete is guarded (-mtime or -empty)" \
    bash -c "! grep -- '-delete' '$_PI_PRUNE' | grep -qvE -- '-mtime|-empty'"
check_has "pi-prune-sessions: default retention is 90 days" \
    'set -l days 90' "$_PI_PRUNE"
# The empty-dir sweep must run even when nothing is old enough: it used to sit
# AFTER the "nothing older" early return, so empty project dirs accumulated. The
# fresh transcript pins the other half — a sweep that ran `find` without -empty
# (or with a wider -type) would eat it.
if command -v fish >/dev/null 2>&1; then
    check "pi-prune-sessions: sweeps empty project dirs, keeps a fresh transcript" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/.pi/agent/sessions/emptyproj" "$d/.pi/agent/sessions/freshproj"
            : > "$d/.pi/agent/sessions/freshproj/fresh.jsonl"
            env HOME="$d" fish -N -c "source \"$1\"; pi-prune-sessions" >/dev/null 2>&1
            test ! -d "$d/.pi/agent/sessions/emptyproj" &&
            test -f "$d/.pi/agent/sessions/freshproj/fresh.jsonl"' \
        _ "$_PI_PRUNE"
    # The OTHER branch: a directory emptied BY this run (its only transcript was old
    # enough to delete) must be swept in the same run, not survive until the next.
    check "pi-prune-sessions: removes a dir emptied by THIS run" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/.pi/agent/sessions/oldproj"
            : > "$d/.pi/agent/sessions/oldproj/old.jsonl"
            touch -t 200001010000 "$d/.pi/agent/sessions/oldproj/old.jsonl"
            env HOME="$d" fish -N -c "source \"$1\"; pi-prune-sessions" >/dev/null 2>&1
            test ! -d "$d/.pi/agent/sessions/oldproj"' \
        _ "$_PI_PRUNE"
    # A fresh transcript in its own dir must survive the post-delete sweep too: a
    # sweep that lost its -empty guard (or ran without -type d) would eat it.
    check "pi-prune-sessions: the post-delete sweep keeps a fresh transcript" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/.pi/agent/sessions/oldproj" "$d/.pi/agent/sessions/freshproj"
            : > "$d/.pi/agent/sessions/oldproj/old.jsonl"
            touch -t 200001010000 "$d/.pi/agent/sessions/oldproj/old.jsonl"
            : > "$d/.pi/agent/sessions/freshproj/fresh.jsonl"
            env HOME="$d" fish -N -c "source \"$1\"; pi-prune-sessions" >/dev/null 2>&1
            test ! -d "$d/.pi/agent/sessions/oldproj" &&
            test -f "$d/.pi/agent/sessions/freshproj/fresh.jsonl"' \
        _ "$_PI_PRUNE"
fi

# ── pi settings: tracked template vs host-local live file ────────────────────
# pi persists runtime state (selected model, theme, thinking level,
# lastChangelogVersion, package list) into ~/.pi/agent/settings.json on every
# change. That path used to be a stow symlink into base/pi, so every session
# wrote through the link into a TRACKED file: any running session left the tree
# dirty, a commit made while one ran swept up whatever it had last selected, and
# hosts pulling the same branch fought over the same bytes. The split below ends
# the class:
#   base/pi/.pi/agent/settings.desired.json  tracked INTENT, stowed, never read
#                                            by pi — the assertions in this
#                                            section read THIS file, so they
#                                            stay valid on a CI checkout
#   ~/.pi/agent/settings.json                host-local live file, never stowed,
#                                            never tracked, written by pi
# pi 1.3.0 merges its own writes per top-level key under a lockfile, so
# concurrent sessions keep each other's UNRELATED keys. The residual upstream
# races (same-key last-write-wins, the first write to an absent file, a torn
# non-atomic write) are unchanged by this design — pi-settings-apply's header
# documents them, and nothing here claims to fix them.
section "Pi settings: template vs host-local live file"

_PI_SETTINGS_APPLY="$DOTFILES/base/fish/.config/fish/functions/pi-settings-apply.fish"
_PI_SETTINGS_TEMPLATE="$DOTFILES/base/pi/.pi/agent/settings.desired.json"

check "pi settings: template exists in base/pi" test -f "$_PI_SETTINGS_TEMPLATE"
# Tombstone: the tracked file must not be the live path again. If it returns,
# stow relinks it and every session dirties the repo — the class this ended.
check "pi settings: old tracked settings.json is gone (template is the only one)" \
    test ! -e "$DOTFILES/base/pi/.pi/agent/settings.json"
# Intent only: lastChangelogVersion is per-host state, so committing it would put
# a host-specific value back under version control.
check_not "pi settings: template declares no lastChangelogVersion (per-host state)" \
    'lastChangelogVersion' "$_PI_SETTINGS_TEMPLATE"
# Pi-Bolt compiles a `usage` extension in AND @tmustier/pi-usage-extension registers
# the same `/usage`, so bolt dropped the builtin and warned on EVERY invocation (on
# stderr, so scripted stdout stayed clean — noise, not breakage). The package is the
# canonical copy: it is the only one that exists under `pi-use pi`, so dropping it
# would lose /usage on the rollback path. The builtin is therefore switched off
# explicitly instead of left to "whichever loads"; upstream pi ignores an unknown
# `-builtin:<name>` silently (measured 2026-11-05), so one shared settings file is
# correct on both variants.
# Parsed, NOT grepped: the string appearing anywhere would satisfy a text pin, and
# what matters is that `extensions` holds EXACTLY this decision (an added entry is a
# second disable the template did not intend).
# The load entry is the OPTIONAL axis. pi discovers only extensions/*.ts and
# extensions/*/index.ts, so moving the secret-path guard under extensions/optional/
# made it opt-in: this list is how a laptop opts in, and the agentbox profile is how
# an appliance opts out. Paths are agentDir-relative because pi resolves them against
# ~/.pi/agent itself (and persists them in that form).
check "pi settings: the template's extensions list is exactly [-builtin:usage + the optional axis]" \
    python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("extensions") == ["-builtin:usage", "extensions/optional/secret-path-guard.ts"] else 1)' \
    "$_PI_SETTINGS_TEMPLATE"
# ...and each of those load entries must resolve. pi drops a missing path with NO
# diagnostic, so a typo or a second move would silently remove L2 from every host
# that applies this template. Stow puts base/pi/.pi/agent AT ~/.pi/agent,
# so this is a faithful model of pi's own resolution, and it runs in CI.
check "pi settings: every extensions entry resolves inside the agent dir" \
    python3 -c 'import json,os,sys
tpl, agent = sys.argv[1], sys.argv[2]
missing = [e for e in (json.load(open(tpl)).get("extensions") or [])
           if not e.startswith("-") and not os.path.exists(os.path.join(agent, e))]
if missing:
    sys.stderr.write("unresolved extensions entries: %r\n" % (missing,)); sys.exit(1)' \
    "$_PI_SETTINGS_TEMPLATE" "$DOTFILES/base/pi/.pi/agent"
# The package half is the load-bearing one: it guards the REJECTED alternative
# (dropping the npm package and relying on bolt's undocumented builtin, which would
# remove /usage under `pi-use pi`), and nothing else asserts it.
check_has "pi settings: the usage package is still declared (canonical on both variants)" \
    'npm:@tmustier/pi-usage-extension' "$_PI_SETTINGS_TEMPLATE"
# L3 (cc-safety-net) is a settings PACKAGE, so the template is what puts it on a host:
# probe C measured that a declared `npm:` entry is auto-installed into <agent-dir>/npm,
# which is why no installer step exists. Pinned to a full semver, and exactly one
# entry: a floating range would move a safety layer without a reviewable diff, and a
# second entry would be two versions of the same rules.
check "pi settings: cc-safety-net is declared once, pinned to a full semver" \
    python3 -c '
import json, re, sys
pkgs = json.load(open(sys.argv[1])).get("packages") or []
hits = [p for p in pkgs if p.startswith("npm:cc-safety-net")]
sys.exit(0 if len(hits) == 1 and re.fullmatch(r"npm:cc-safety-net@[0-9]+\.[0-9]+\.[0-9]+", hits[0]) else 1)
' "$_PI_SETTINGS_TEMPLATE"
# Every OTHER package is deliberately unpinned, and the "all pinned" assertion that
# used to sit here is gone: it read as a review gate that gated nothing. `packages`
# is live-wins in `pi-settings-apply`, so a template pin cannot replace an entry the
# live file already declares and drifted unnoticed (the template said
# `pi-claude-bridge@0.13.0` while 0.13.2 was installed); the live entries are what
# `pi update --extensions` moves, and that is the deliberate update path. A FRESH
# host still installs from the template, which is why the safety pin ABOVE and the
# git ref below stay: cc-safety-net must not move without a reviewable diff, and
# check.sh matches that pin against the installed copy.
check "pi settings: the ponytail git source is pinned to a full 40-hex ref" \
    python3 -c '
import json, re, sys
hits = [p for p in (json.load(open(sys.argv[1])).get("packages") or [])
        if p.startswith("git:") and "ponytail" in p]
sys.exit(0 if len(hits) == 1 and re.search(r"@[0-9a-f]{40}$", hits[0]) else 1)
' "$_PI_SETTINGS_TEMPLATE"
# User-scope agent skills have three legitimate owners and check.sh must see one
# of them. Pinned: the skill is third-party, so the repo records its SOURCE in
# base/skills/.agents/.skill-pins.txt and never a copy of its files. Authored: a
# stow link out of a package, because then the text is ours and belongs in git.
# App: the Paseo app writes its own and records them in
# .paseo-managed-files.json. Anything else is a copy nothing updates and no fresh
# host reproduces. Claude Code reads ~/.claude/skills and NOT the shared dir, so
# the fan-out is checked too — a shared skill it cannot see is the same bug in
# slower form. Host-local: skipped where the directory is absent (CI).
_AGENTS_SKILLS_NAME="agents: every user-scope skill has an owner (stow, pin, or app)"
if [ ! -d "$HOME/.agents/skills" ]; then
    # No user-scope skills on this host (CI image): say so, do not report a pass.
    _skip "$_AGENTS_SKILLS_NAME" "no ~/.agents/skills on this host"
else
    check "$_AGENTS_SKILLS_NAME" bash -c "python3 -c \"
import os, sys
home = os.environ['HOME']
root = os.path.join(home, '.agents', 'skills')
# Authored skills are stowed from ANY package under base/, so the test is whether
# the link resolves into this repo — not whether it names base/skills.
base = os.path.join(os.path.realpath('$DOTFILES'), 'base')
pins = set()
try:
    for line in open(os.path.join(home, '.agents', '.skill-pins.txt')):
        line = line.split('#')[0].strip()
        # Two fields or it is not a pin: skills-sync needs name AND source, so a
        # name-only line would read as owned here while being skipped there —
        # green check, host that never installs the skill.
        fields = line.split()
        if len(fields) >= 2:
            pins.add(fields[0])
except OSError:
    pass

def vendored(path):
    # stow --no-folding links the FILES inside a skill dir, so the dir itself is
    # real: one level down is where a link resolving into the package lives.
    for entry in os.listdir(path):
        if os.path.realpath(os.path.join(path, entry)).startswith(base + os.sep):
            return True
    return False

bad = []
for d in sorted(os.listdir(root)):
    p = os.path.join(root, d)
    if not os.path.isdir(p) or d.startswith('paseo') or d in pins:
        continue
    if vendored(p):
        continue
    bad.append(d)
if bad:
    sys.stderr.write('skill dir(s) with no owner: ' + ', '.join(bad) + chr(10))
    sys.exit(1)
\""
    check "agents: Claude Code sees every shared user skill" bash -c "python3 -c \"
import os, sys
home = os.environ['HOME']
shared = os.path.join(home, '.agents', 'skills')
claude = os.path.join(home, '.claude', 'skills')
if not (os.path.isdir(shared) and os.path.isdir(claude)):
    sys.exit(0)
missing = [d for d in sorted(os.listdir(shared))
           if os.path.isdir(os.path.join(shared, d))
           and not d.startswith('paseo')
           and not os.path.exists(os.path.join(claude, d))]
if missing:
    sys.stderr.write('shared skill(s) Claude Code cannot see: ' + ', '.join(missing)
                     + chr(10) + 'fix: skills-sync' + chr(10))
    sys.exit(1)
\""
fi
# PIG_USE_PI_DIRS travels with the shared dir, so a value here would make the
# ROLLBACK binary (upstream pi, and pi-bolt) carry a PiG-only key. It belongs in
# conf.d/pig.fish, where it applies to the shell that launches either harness.
check_not "pi settings: the template carries no PiG-only key (PIG_USE_PI_DIRS)" \
    'PIG_USE_PI_DIRS' "$_PI_SETTINGS_TEMPLATE"
check "pi settings: template is tracked by git" \
    git -C "$DOTFILES" ls-files --error-unmatch base/pi/.pi/agent/settings.desired.json
# The migration must recognise stow's RELATIVE link (../../dotfiles/...): a raw
# readlink never starts with an absolute $DOTFILES prefix, so a prefix test on it
# leaves every real host unmigrated while reporting success.
check_has "bootstrap: pi settings migration resolves the link target first" \
    'os\.path\.realpath' "$DOTFILES/bootstrap.sh"
check "bootstrap: pi settings migration runs after the stow block" \
    bash -c 'm=$(grep -n "^ *migrate_pi_settings_desync$" "$1" | tail -1 | cut -d: -f1)
        s=$(grep -n "stow_dir \"\$DOTFILES/base\"" "$1" | head -1 | cut -d: -f1)
        test -n "$m" && test -n "$s" && test "$m" -gt "$s"' _ "$DOTFILES/bootstrap.sh"
# Functional, through the real function: a relative stow link becomes a regular
# file holding the target's bytes. Sourcing with main "$@" stripped is the only
# way to reach an internal bootstrap function; the top-level is pure definition.
check_full "bootstrap: pi settings migration de-references a relative stow link" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        mkdir -p "$d/dotfiles/base/pi/.pi/agent" "$d/.pi/agent"
        printf "%s" "{\"defaultModel\": \"mig\"}" > "$d/dotfiles/base/pi/.pi/agent/settings.desired.json"
        ln -s ../../dotfiles/base/pi/.pi/agent/settings.desired.json "$d/.pi/agent/settings.json"
        sed "/^main \"\$@\"$/d" "$1" > "$d/bootstrap.sh" || exit 1
        env HOME="$d" PATH="${_MISE_REAL_BINS:+$_MISE_REAL_BINS:}$PATH" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; migrate_pi_settings_desync" >/dev/null 2>&1 || exit 1
        test -f "$d/.pi/agent/settings.json" || exit 1
        test ! -L "$d/.pi/agent/settings.json" || exit 1
        grep -q "\"defaultModel\": \"mig\"" "$d/.pi/agent/settings.json" || exit 1
        exit 0' _ "$DOTFILES/bootstrap.sh"
# The live file must not be a symlink into this repo. Absent is a LOUD skip: CI
# has no live pi state, and silence would hide that the check never ran.
if [[ -e "$HOME/.pi/agent/settings.json" || -L "$HOME/.pi/agent/settings.json" ]]; then
    # python realpath, not readlink -f: the latter is macOS 12.3+ only and this
    # suite runs on mbpm3 too (bootstrap avoids it for the same reason).
    check "pi settings: live settings.json is host-local, not a stow link" \
        bash -c '[ ! -L "$1" ] || ! python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "$1" | grep -qF "$2"' _ \
        "$HOME/.pi/agent/settings.json" "$DOTFILES"
else
    _skip "pi settings: live settings.json is host-local, not a stow link" \
        "no live pi settings on this host (CI)"
fi

check "pi-settings-apply: function exists in base/fish" test -f "$_PI_SETTINGS_APPLY"
check "pi-settings-reset: the old function does not reappear" \
    test ! -e "$DOTFILES/base/fish/.config/fish/functions/pi-settings-reset.fish"
# The fish .gitignore is an allowlist, so a new own-file silently drops out of the
# repo without this.
if command -v fish >/dev/null 2>&1; then
    check "pi-settings-apply: parses (fish -n)" \
        fish -n "$_PI_SETTINGS_APPLY"
fi
# The merge policy is pinned BEHAVIOURALLY, in the _full group below: template
# wins, packages live-wins, live-only preserved, --prune drops, -n writes nothing,
# a torn file is archived then rebuilt, a stow link is refused. The code-string
# twins that used to sit here pinned a rename, not a regression, and CI runs the
# behavioural group (its workflow installs fish), so they added no coverage —
# PRINCIPLES.md rule 14. What stays a code pin is what behaviour cannot reach.
check_not "pi-settings-apply: no keep-set reappears (preservation made it moot)" \
    'KEEP = ' "$_PI_SETTINGS_APPLY"
check_has "pi-settings-apply: writes atomically (os.replace)" \
    'os\.replace\(tmp, live_path\)' "$_PI_SETTINGS_APPLY"
check_has "pi-settings-apply: verifies exact bytes after writing" \
    'if now == out:' "$_PI_SETTINGS_APPLY"
check_has "pi-settings-apply: bounds the retry loop" \
    'for attempt in range\(3\)' "$_PI_SETTINGS_APPLY"
check_has "pi-settings-apply: rejects non-object JSON too" \
    'JSON but not an object' "$_PI_SETTINGS_APPLY"
check_has "pi-settings-apply: a retry-path torn write is archived, not dropped" \
    'torn_backup = archive_bytes\(raw2\)' "$_PI_SETTINGS_APPLY"

if command -v fish >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    # The whole functional group is gated: each check runs the real fish helper
    # through python3 under a throwaway dir, which is ~200ms apiece.
    if _full; then
    # Functional, through the helper with explicit paths, so the real agent dir is
    # never touched. Policy under test: template wins, packages live-wins,
    # live-only preserved, --prune drops, -n writes nothing, the rewrite stays in
    # pi's format (no trailing newline), and a torn file is archived then rebuilt.
    check "pi-settings-apply: template wins, packages live-wins, live-only preserved" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            t="$d/template.json"; l="$d/live.json"
            printf "%s" "{\"defaultModel\": \"tpl\", \"packages\": [\"npm:x\"]}" > "$t"
            printf "%s" "{\"defaultModel\": \"live\", \"packages\": [\"npm:x\", \"npm:y\"], \"lastChangelogVersion\": \"9\"}" > "$l"
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 0 0" >/dev/null 2>&1 || exit 1
            grep -q "\"defaultModel\": \"tpl\"" "$l" &&
            grep -q "npm:y" "$l" &&
            grep -q "lastChangelogVersion" "$l" &&
            test -n "$(tail -c 1 "$l")"' _ "$_PI_SETTINGS_APPLY"
    check "pi-settings-apply: --prune drops live-only keys" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            t="$d/template.json"; l="$d/live.json"
            printf "%s" "{\"defaultModel\": \"tpl\"}" > "$t"
            printf "%s" "{\"defaultModel\": \"live\", \"hostOnly\": true}" > "$l"
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 0 1" >/dev/null 2>&1 || exit 1
            ! grep -q hostOnly "$l" &&
            grep -q "\"defaultModel\": \"tpl\"" "$l"' _ "$_PI_SETTINGS_APPLY"
    # -n is the promote worklist, so its exit code has to be a faithful predictor
    # of "apply would change something" while writing nothing itself.
    check "pi-settings-apply: -n exits 1 on drift, 0 when identical, writes nothing" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            t="$d/template.json"; l="$d/live.json"
            printf "%s" "{\"defaultModel\": \"tpl\"}" > "$t"
            printf "%s" "{\"defaultModel\": \"live\"}" > "$l"
            h=$(shasum "$l")
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 1 0" >/dev/null 2>&1
            test $? -eq 1 || exit 1
            test "$(shasum "$l")" = "$h" || exit 1
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 0 0" >/dev/null 2>&1 || exit 1
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 1 0" >/dev/null 2>&1
            test $? -eq 0' _ "$_PI_SETTINGS_APPLY"
    # A fresh host has no live file: bootstrap must end with one, without a pi run.
    check "pi-settings-apply: a missing live file is created from the template" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            t="$d/template.json"; l="$d/live.json"
            printf "%s" "{\"defaultModel\": \"tpl\"}" > "$t"
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 0 0" >/dev/null 2>&1 || exit 1
            grep -q "\"defaultModel\": \"tpl\"" "$l"' _ "$_PI_SETTINGS_APPLY"
    # A torn pi write must hand the unreadable bytes back rather than drop them.
    check "pi-settings-apply: an unparsable live file is archived, then rebuilt" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            t="$d/template.json"; l="$d/live.json"
            printf "%s" "{\"defaultModel\": \"tpl\"}" > "$t"
            printf "%s" "{\"defaultModel\": \"tpl\", \"packa" > "$l"
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 0 0" >/dev/null 2>&1
            test $? -eq 1 || exit 1
            ls "$d"/settings.json.unparsable-* >/dev/null 2>&1 || exit 1
            grep -q "packa" "$d"/settings.json.unparsable-* || exit 1
            grep -q "\"defaultModel\": \"tpl\"" "$l"' _ "$_PI_SETTINGS_APPLY"
    # The pre-migration state: a leftover stow link must be refused as a WRITE
    # target (that write lands in the repo) while -n still reads through it, so
    # the delta stays inspectable before the link is replaced.
    check "pi-settings-apply: write refuses a stow symlink; -n reads through it" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            t="$d/template.json"; c="$d/canon.json"; r="$d/repo.json"; l="$d/live.json"
            printf "%s" "{\"defaultModel\": \"tpl\"}" > "$t"
            # canonical bytes first: -n compares BYTES, so a compact fixture would
            # report cosmetic drift and mask what this asserts (a read-through).
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$c\" 0 0" >/dev/null 2>&1 || exit 1
            cp "$c" "$r"; ln -s "$r" "$l"
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 0 0" >/dev/null 2>&1
            test $? -eq 1 || exit 1
            test -L "$l" || exit 1
            fish -c "source \"$1\"; __pi_settings_apply \"$t\" \"$l\" 1 0" >/dev/null 2>&1
            test $? -eq 0' _ "$_PI_SETTINGS_APPLY"
    check "pi-settings-apply: public wrapper rejects a bad argument (exit 2)" \
        bash -c 'fish -c "source \"$1\"; pi-settings-apply --bogus" >/dev/null 2>&1; test $? -eq 2' \
        _ "$_PI_SETTINGS_APPLY"
    else
        _defer 7
    fi
else
    _skip "pi-settings-apply: functional tests" "fish + python3 not both callable in this env"
fi

# ── magpie: tracked template vs magpie-owned live file ───────────────────────
# magpie owns ~/.config/magpie — providers.json, logins.json, usage.jsonl, live
# keys — and rewrites it on every change, leaving .bak siblings. So that dir is
# never stowed. The repo tracks INTENT instead:
#   base/magpie/desired.json   tracked, NOT a stow package (the secrets/
#                              precedent), never read by magpie
#   ~/.config/magpie/…         magpie-written, host-local, never tracked
# magpie-apply (base/fish) drives the magpie CLI to make live match the template,
# partitively: it never removes a provider, model or fallback. The template is
# parsed here, never grepped, and NO check reads secrets/env.fish (git-crypt
# locked; CI never unlocks) — the key cases run against a throwaway fixture repo.
section "Magpie: tracked template vs magpie-owned live file"

_MAGPIE_APPLY="$DOTFILES/base/fish/.config/fish/functions/magpie-apply.fish"
_MAGPIE_TEMPLATE="$DOTFILES/base/magpie/desired.json"
_MAGPIE_README="$DOTFILES/base/magpie/README.md"

check "magpie: template exists in base/magpie" \
    test -f "$_MAGPIE_TEMPLATE"
check "magpie: README exists in base/magpie" \
    test -f "$_MAGPIE_README"
# Autostart is enforced by bootstrap through magpie's own command, never a stowed
# plist (the app owns its service; the app and the daemon fight for port 3425).
check_has "bootstrap: ensure_magpie_autostart defined" \
    '^ensure_magpie_autostart\(\)' "$DOTFILES/bootstrap.sh"
check "bootstrap: main calls ensure_magpie_autostart after apply_magpie" \
    bash -c 'grep -qE "^[[:space:]]*apply_magpie$" "$1" &&
        grep -A1 -E "^[[:space:]]*apply_magpie$" "$1" | grep -qE "^[[:space:]]*ensure_magpie_autostart$"' _ "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_magpie_autostart turns on the mac app autostart" \
    'magpie autostart on' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_magpie_autostart installs the daemon on linux/wsl" \
    'magpie daemon install' "$DOTFILES/bootstrap.sh"
# Both hooks that run magpie must refuse a Windows-interop binary on WSL: the
# applier would get a native data dir and re-add every provider, and daemon
# install would install a Windows-side service. One guard per hook.
check "bootstrap: both magpie hooks refuse a Windows-interop binary (WSL guard)" \
    python3 -c '
import sys
lines = open(sys.argv[1]).read().splitlines()
n = sum(1 for l in lines
        if l.lstrip().startswith('\''if [[ "$bin" =='\'')
        and "/mnt/c/*" in l and "/WindowsApps/" in l)
sys.exit(0 if n >= 2 else 1)' "$DOTFILES/bootstrap.sh"
# README used to claim "no model shrink"; `provider set <id> models=a,b` replaces
# the whole exposed list, so an explicit shorter list DOES shrink it.
check_not "magpie: README drops the wrong 'no model shrink' claim (set replaces the list)" \
    'no model shrink' "$_MAGPIE_README"
# The recorded update posture: the template pins auto-update off and the stable
# channel, bootstrap never forces an update, and `agents-update` runs it
# deliberately (a version move joins the moved list, so pi-smoke fires).
check_has "magpie: README records that magpie updates itself only when a human asks" \
    'updates itself only when a human asks' "$_MAGPIE_README"
check "magpie: README records the update posture (noAutoUpdate off-default, stable channel, deliberate agents-update)" \
    bash -c 'for p in noAutoUpdate updateChannel agents-update; do grep -q -- "$p" "$1" || exit 1; done' \
    _ "$_MAGPIE_README"
check "magpie: README records the settings/governance schema and the CLI verbs" \
    bash -c 'for p in "magpie settings set" "settings get" "accounts discovery" "sessions read" accountsDiscovery sessionsRead; do grep -q -- "$p" "$1" || exit 1; done' \
    _ "$_MAGPIE_README"
check_has "magpie: README records the endpoint/never-an-owner posture" \
    'endpoint, never an owner' "$_MAGPIE_README"
check "magpie: README carries the writes/catches table and the never-drive-pi rule" \
    bash -c 'for p in "this table is what catches each write" "Never drive pi from magpie" "magpie pi <model>"; do grep -q -- "$p" "$1" || exit 1; done' \
    _ "$_MAGPIE_README"
check "magpie: README records the mcp block and the promote path" \
    bash -c 'for p in "magpie-artifacts" "--promote" "live-only" ".claude.json"; do grep -q -- "$p" "$1" || exit 1; done' \
    _ "$_MAGPIE_README"
# bootstrap must never promote: promote rewrites intent from live, and bootstrap
# runs unattended. The no-arg call in apply_magpie stays the only invocation.
check_not "bootstrap: magpie-apply is never called with --promote (promote is manual)" \
    '--promote' "$DOTFILES/bootstrap.sh"
# Non-stowed is a claim about bootstrap, not about the file existing, so assert it
# where stowing happens: base/magpie must stay out of BOTH explicit base package
# lists (_sim_stow preflight, stow_dir real restow), and both lists must still be
# there or the absence proves nothing.
check "magpie: base/magpie is not a stow package (bootstrap's two base stow lists omit magpie)" \
    bash -c 'pat="^[[:space:]]*(_sim_stow|stow_dir) \"\\\$DOTFILES/base\""
        test "$(grep -cE -- "$pat" "$1")" -eq 2 || exit 1
        ! grep -E -- "$pat" "$1" | grep -qw magpie' _ "$DOTFILES/bootstrap.sh"
# Parsed, not grepped: what matters is the shape the applier needs (an object with
# a non-empty providers list, each entry carrying non-empty string id + preset).
check "magpie: template is an object with a non-empty providers list of {id, preset}" \
    python3 -c '
import json, sys
t = json.load(open(sys.argv[1]))
if not isinstance(t, dict):
    sys.exit(1)
ps = t.get("providers")
if not isinstance(ps, list) or not ps:
    sys.exit(1)
for p in ps:
    if not isinstance(p, dict):
        sys.exit(1)
    for f in ("id", "preset"):
        if not isinstance(p.get(f), str) or not p[f]:
            sys.exit(1)
' "$_MAGPIE_TEMPLATE"
# keyEnv names an env var, so it must BE a var name, and a literal `key` field has
# no place in a tracked file at all.
check "magpie: keyEnv is an env var NAME and no provider declares a key" \
    python3 -c '
import json, re, sys
for p in json.load(open(sys.argv[1]))["providers"]:
    if "key" in p:
        sys.stderr.write("provider %s declares a `key` field\n" % p.get("id"))
        sys.exit(1)
    if "keyEnv" in p and not (isinstance(p["keyEnv"], str)
                              and re.fullmatch(r"[A-Z][A-Z0-9_]*", p["keyEnv"])):
        sys.stderr.write("provider %s keyEnv is not an env var name: %r\n"
                         % (p.get("id"), p["keyEnv"]))
        sys.exit(1)
' "$_MAGPIE_TEMPLATE"
# The template is tracked in a PUBLIC repo, so no string in it may look like a
# credential: a pasted key would be in git history the moment it landed. A value
# walk (the bail_free shape), not a grep — `keyEnv` is supposed to hold a var NAME,
# and a grep cannot tell a name from a value.
check "magpie: no value in the template looks like a credential (public repo)" \
    python3 -c '
import json, sys

def bail_cred(v, where):
    if isinstance(v, dict):
        for k, x in v.items():
            bail_cred(x, where + "." + str(k))
    elif isinstance(v, list):
        for i, x in enumerate(v):
            bail_cred(x, where + "[" + str(i) + "]")
    elif isinstance(v, str) and ("oc_sk_" in v or v.startswith("sk-") or len(v) > 80):
        sys.stderr.write("credential-shaped value in the template at %s\n" % where)
        sys.exit(1)

bail_cred(json.load(open(sys.argv[1])), "desired.json")
' "$_MAGPIE_TEMPLATE"
# Settings and governance are tracked intent now: exact key sets with the declared
# JSON types (magpie-apply's type table), and on/off governance strings. Parsed,
# not grepped: a renamed or retyped key is a template error the applier rejects
# before any magpie call, and the pin should go red here first. The credential walk
# above covers the whole template, including the new settings/governance values.
check "magpie: template settings declare exactly the tracked keys with the declared types" \
    python3 -c '
import json, sys
want = {"noAutoUpdate": bool, "updateChannel": str, "redact": bool,
        "redactPersonal": bool, "redactKinds": dict, "redactWords": list,
        "redactWordsAnyCase": bool, "redactWordsWhole": bool,
        "redactShape": bool}
s = json.load(open(sys.argv[1])).get("settings")
if not isinstance(s, dict):
    sys.exit("settings is not an object: %r" % (s,))
if set(s) != set(want):
    sys.exit("settings keys differ from the tracked set: missing=%r extra=%r"
             % (sorted(set(want) - set(s)), sorted(set(s) - set(want))))
for k, typ in want.items():
    if type(s[k]) is not typ:
        sys.exit("setting %s has type %s (want %s)" % (k, type(s[k]).__name__, typ.__name__))
if s["updateChannel"] not in ("stable", "daily"):
    sys.exit("updateChannel is not one of stable/daily: %r" % (s["updateChannel"],))
' "$_MAGPIE_TEMPLATE"
check "magpie: template governance declares the two on/off keys with valid values" \
    python3 -c '
import json, sys
want = ("accountsDiscovery", "sessionsRead")
g = json.load(open(sys.argv[1])).get("governance")
if not isinstance(g, dict):
    sys.exit("governance is not an object: %r" % (g,))
if set(g) != set(want):
    sys.exit("governance keys differ from the tracked set: %r" % (sorted(g),))
for k in want:
    if g[k] not in ("on", "off"):
        sys.exit("governance %s is not on/off: %r" % (k, g[k]))
' "$_MAGPIE_TEMPLATE"
# The mcp block is the sanctioned exception to the never-a-writer posture: it names
# which agents get the magpie stdio servers. No command or env lives in the
# template — apply resolves the binary from PATH.
check "magpie: template mcp block declares pi+claude and the two magpie servers" \
    python3 -c '
import json, re, sys
m = json.load(open(sys.argv[1])).get("mcp")
if not isinstance(m, dict):
    sys.exit("mcp is not an object: %r" % (m,))
if m.get("clients") != ["pi", "claude"]:
    sys.exit("mcp.clients is %r (want [pi, claude])" % (m.get("clients"),))
servers = m.get("servers")
if not isinstance(servers, dict) or set(servers) != {"magpie-artifacts", "magpie-browser"}:
    sys.exit("mcp.servers is %r (want magpie-artifacts and magpie-browser)" % (servers,))
s = servers["magpie-artifacts"]
if s.get("args") != ["mcp", "artifacts"]:
    sys.exit("magpie-artifacts args is %r" % (s.get("args"),))
if "command" in s or "env" in s:
    sys.exit("the template must not name command/env; apply resolves the binary")
if s.get("toolExposure") != {"artifact_data": "direct", "artifact_guide": "direct",
                                "publish_artifact": "direct"}:
    sys.exit("magpie-artifacts toolExposure drifted: %r" % (s.get("toolExposure"),))
b = servers["magpie-browser"]
if b.get("args") != ["mcp", "browser"]:
    sys.exit("magpie-browser args is %r" % (b.get("args"),))
if "command" in b or "env" in b:
    sys.exit("the template must not name command/env; apply resolves the binary")
if b.get("toolExposure") != {"browser": "direct"}:
    sys.exit("magpie-browser toolExposure drifted: %r" % (b.get("toolExposure"),))
' "$_MAGPIE_TEMPLATE"
# The library and magpie-apply are the two writers that can reach the same MCP client
# files. The template's mcp block is the single owner for pi and Claude Code (it is the
# only one that can carry pi's per-server toolExposure); magpie's library owns only the
# clients dotfiles does not manage. The Library page is clickable, so catch a re-tick
# here rather than meeting a quiet second writer later.
if [ -f "$HOME/.config/magpie/library.json" ]; then
    check "magpie: the library targets no agent dotfiles owns (pi, claude)" \
        python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
bad = []
for s in d.get("mcp") or []:
    hit = [a for a in (s.get("agents") or []) if a in ("pi", "claude")]
    if hit:
        bad.append("mcp %r %r" % (s.get("name"), hit))
ins = (d.get("instructions") or {}).get("agents") or []
hit = [a for a in ins if a in ("pi", "claude")]
if hit:
    bad.append("instructions %r" % (hit,))
for k in d.get("skills") or []:
    if isinstance(k, dict):
        hit = [a for a in (k.get("agents") or []) if a in ("pi", "claude")]
        if hit:
            bad.append("skill %r %r" % (k.get("name"), hit))
if bad:
    sys.exit("the library targets agents dotfiles owns: " + "; ".join(bad))
' "$HOME/.config/magpie/library.json"
else
    _skip "magpie: the library targets no agent dotfiles owns (pi, claude)" \
        "no live magpie library on this host (CI)"
fi
check "magpie: template groups are the five semantic rotate groups" \
    python3 -c '
import json, re, sys
tpl = json.load(open(sys.argv[1]))
gs = tpl.get("groups")
want = {"deepseek-v4.1-flash", "glm-5.3", "glm-5.3-flash", "hy4", "hy4-flash"}

def slug(name):
    s = re.sub(r"[^a-z0-9.]+", "-", name.lower())
    s = re.sub(r"\.{2,}", ".", s)
    return s.strip("-.")

providers = {}
for p in tpl.get("providers", []):
    if isinstance(p, dict) and isinstance(p.get("id"), str):
        pm = p.get("models")
        providers[p["id"]] = set(x for x in pm if isinstance(x, str)) if isinstance(pm, list) else None

if not isinstance(gs, list):
    sys.exit("groups is not a list: %r" % (gs,))
ids = []
for g in gs:
    if not isinstance(g, dict):
        sys.exit("group entry is not an object: %r" % (g,))
    for f in ("id", "name", "routing"):
        if not isinstance(g.get(f), str) or not g[f]:
            sys.exit("group missing %s: %r" % (f, g))
    if g["id"] != slug(g["name"]):
        sys.exit("group id %r is not the slug of its name %r (magpie derives the id on add)"
                 % (g["id"], g["name"]))
    if g["routing"] != "rotate":
        sys.exit("group %s routing is %r (want rotate)" % (g["id"], g["routing"]))
    ms = g.get("models")
    if not (isinstance(ms, list) and len(ms) == 2
            and all(isinstance(m, str) for m in ms)):
        sys.exit("group %s models must be two member refs: %r" % (g["id"], ms))
    for m in ms:
        if "/" not in m:
            sys.exit("group %s member is not provider/model: %r" % (g["id"], m))
        pid, mid = m.split("/", 1)
        if pid not in providers:
            sys.exit("group %s member provider is not declared in the template: %r"
                     % (g["id"], m))
        exposed = providers[pid]
        if exposed is not None and mid not in exposed:
            sys.exit("group %s member is not an exposed model of %s: %r"
                     % (g["id"], pid, m))
    if not ms[0].startswith("opencode-go-personal/") or not ms[1].startswith("opencode-go-work/"):
        sys.exit("group %s must list Personal then Work: %r" % (g["id"], ms))
    if ms[0].split("/", 1)[1] != ms[1].split("/", 1)[1]:
        sys.exit("group %s members are different models: %r" % (g["id"], ms))
    ids.append(g["id"])
if len(ids) != len(set(ids)):
    sys.exit("duplicate group ids: %r" % (ids,))
if set(ids) != want:
    sys.exit("declared groups differ from the declared group set: missing=%r extra=%r"
             % (sorted(want - set(ids)), sorted(set(ids) - want)))
' "$_MAGPIE_TEMPLATE"
# Host overlays: bare host files under hosts/<host>/ (never a stow package), valid
# JSON objects restricted to the five template keys. The base template pins above
# stay untouched; every overlay is validated on its own and in the merged view.
check "magpie: host overlays are bare host files and objects limited to the five template keys" \
    python3 -c '
import glob, json, os, sys
repo = sys.argv[1]
allowed = {"providers", "groups", "settings", "governance", "mcp"}
files = sorted(glob.glob(os.path.join(repo, "hosts", "*", "magpie.desired.json")))
if not files:
    sys.exit("no hosts/*/magpie.desired.json overlay found")
if os.path.join(repo, "hosts", "x13yg2", "magpie.desired.json") not in files:
    sys.exit("hosts/x13yg2/magpie.desired.json is missing")
for f in files:
    rel = os.path.relpath(f, repo)
    parts = rel.split(os.sep)
    if len(parts) != 3 or parts[0] != "hosts" or parts[2] != "magpie.desired.json":
        sys.exit("overlay is not a bare host file: " + rel)
    if os.path.islink(f) or not os.path.isfile(f):
        sys.exit("overlay is not a regular file: " + rel)
    obj = json.load(open(f))
    if not isinstance(obj, dict):
        sys.exit(rel + " is not a JSON object")
    if not obj:
        sys.exit(rel + " declares no top-level key")
    extra = sorted(set(obj) - allowed)
    if extra:
        sys.exit(rel + " has unsupported top-level keys: " + ", ".join(extra))
for d in glob.glob(os.path.join(repo, "hosts", "*", "magpie")):
    sys.exit("a hosts/<host>/magpie stow dir exists: " + os.path.relpath(d, repo))
' "$DOTFILES"
check "magpie: host overlay providers validate like base and their ids are a base subset (no keys/credentials)" \
    python3 -c '
import glob, json, os, re, sys
repo = sys.argv[1]
base = json.load(open(sys.argv[2]))
base_ids = {p.get("id") for p in base.get("providers", []) if isinstance(p, dict)}
def bail_cred(v, where):
    if isinstance(v, dict):
        for k, x in v.items():
            bail_cred(x, where + "." + str(k))
    elif isinstance(v, list):
        for i, x in enumerate(v):
            bail_cred(x, where + "[" + str(i) + "]")
    elif isinstance(v, str) and ("oc_sk_" in v or v.startswith("sk-") or len(v) > 80):
        sys.exit("credential-shaped value in host overlay at %s" % where)
for f in sorted(glob.glob(os.path.join(repo, "hosts", "*", "magpie.desired.json"))):
    rel = os.path.relpath(f, repo)
    ov = json.load(open(f))
    bail_cred(ov, rel)
    if "providers" not in ov:
        continue
    ps = ov["providers"]
    if not isinstance(ps, list):
        sys.exit(rel + " providers is not a list")
    seen = set()
    for p in ps:
        if not isinstance(p, dict):
            sys.exit(rel + " has a provider entry that is not an object")
        for field in ("id", "preset"):
            if not isinstance(p.get(field), str) or not p[field]:
                sys.exit(rel + " provider without string " + field)
        if p["id"] in seen:
            sys.exit(rel + " duplicate provider id " + p["id"])
        seen.add(p["id"])
        if p["id"] not in base_ids:
            sys.exit(rel + " provider id " + p["id"] + " is not in the base template")
        if "key" in p:
            sys.exit(rel + " provider " + p["id"] + " declares a key field")
        if "keyEnv" in p and not (isinstance(p["keyEnv"], str) and re.fullmatch(r"[A-Z][A-Z0-9_]*", p["keyEnv"])):
            sys.exit(rel + " provider " + p["id"] + " keyEnv is not an env var name")
        if "name" in p and not isinstance(p["name"], str):
            sys.exit(rel + " provider " + p["id"] + " name is not a string")
        for field in ("models", "fallback"):
            if field in p and not (isinstance(p[field], list) and all(isinstance(x, str) for x in p[field])):
                sys.exit(rel + " provider " + p["id"] + " " + field + " is not a list of strings")
        if "fallback" in p and not p["fallback"]:
            sys.exit(rel + " provider " + p["id"] + " declares an empty fallback")
        if "models" in p and not p["models"]:
            sys.exit(rel + " provider " + p["id"] + " declares an empty models")
' "$DOTFILES" "$_MAGPIE_TEMPLATE"
check "magpie: merged host overlay view keeps base group ids, rotate routing, slug ids and resolvable members" \
    python3 -c '
import glob, json, os, re, sys
repo = sys.argv[1]
base = json.load(open(sys.argv[2]))
base_gids = {g.get("id") for g in base.get("groups", []) if isinstance(g, dict)}
def slug(name):
    s = re.sub(r"[^a-z0-9.]+", "-", name.lower())
    s = re.sub(r"\.{2,}", ".", s)
    return s.strip("-")
for f in sorted(glob.glob(os.path.join(repo, "hosts", "*", "magpie.desired.json"))):
    rel = os.path.relpath(f, repo)
    ov = json.load(open(f))
    merged = dict(base)
    merged.update(ov)
    provs = merged.get("providers")
    if not isinstance(provs, list):
        sys.exit(rel + " merged providers is not a list")
    exposed = {}
    for p in provs:
        if isinstance(p, dict) and isinstance(p.get("id"), str):
            pm = p.get("models")
            exposed[p["id"]] = set(x for x in pm if isinstance(x, str)) if isinstance(pm, list) else None
    gs = merged.get("groups")
    if not isinstance(gs, list):
        sys.exit(rel + " merged groups is not a list")
    ids = []
    for g in gs:
        if not isinstance(g, dict):
            sys.exit(rel + " merged group is not an object")
        for field in ("id", "name", "routing"):
            if not isinstance(g.get(field), str) or not g[field]:
                sys.exit(rel + " merged group missing " + field)
        if g["id"] != slug(g["name"]):
            sys.exit(rel + " group id %r is not the slug of %r" % (g["id"], g["name"]))
        if g["routing"] != "rotate":
            sys.exit(rel + " group %s routing is %r (want rotate)" % (g["id"], g["routing"]))
        ms = g.get("models")
        if not (isinstance(ms, list) and ms and all(isinstance(m, str) and m for m in ms)):
            sys.exit(rel + " group %s needs a non-empty models list" % g["id"])
        for m in ms:
            if "/" not in m:
                sys.exit(rel + " group %s member is not provider/model: %r" % (g["id"], m))
            pid, mid = m.split("/", 1)
            if pid not in exposed:
                sys.exit(rel + " group %s member provider is not in merged providers: %r" % (g["id"], m))
            em = exposed[pid]
            if em is not None and mid not in em:
                sys.exit(rel + " group %s member is not an exposed model of %s: %r" % (g["id"], pid, m))
        ids.append(g["id"])
    if len(ids) != len(set(ids)):
        sys.exit(rel + " merged group ids duplicate: %r" % (ids,))
    if set(ids) != base_gids:
        sys.exit(rel + " merged group ids differ from base: missing=%r extra=%r" % (sorted(base_gids - set(ids)), sorted(set(ids) - base_gids)))
' "$DOTFILES" "$_MAGPIE_TEMPLATE"
check "magpie: personal host overlays (x13yg2, x1eg2) declare no opencode-go-work (Personal only, no team provider)" \
    python3 -c '
import json, os, sys
for p in sys.argv[1:]:
    t = json.load(open(p))
    def walk(v):
        if isinstance(v, dict):
            for x in v.values():
                walk(x)
        elif isinstance(v, list):
            for x in v:
                walk(x)
        elif isinstance(v, str) and (v == "opencode-go-work" or v.startswith("opencode-go-work/") or v == "OpenCode Work"):
            sys.exit(os.path.basename(os.path.dirname(p)) + " overlay declares Work: " + v)
    walk(t)
' "$DOTFILES/hosts/x13yg2/magpie.desired.json" "$DOTFILES/hosts/x1eg2/magpie.desired.json"
check "magpie: personal host overlays (x13yg2, x1eg2) keep the base Personal provider and reduce each base group to its Personal member" \
    python3 -c '
import json, os, sys
base = json.load(open(sys.argv[1]))
bp = [p for p in base["providers"] if p.get("id") == "opencode-go-personal"]
if len(bp) != 1:
    sys.exit("base template has no single opencode-go-personal provider")
base_groups = {g["id"]: g for g in base["groups"]}
for p in sys.argv[2:]:
    rel = os.path.basename(os.path.dirname(p)) + "/magpie.desired.json"
    ov = json.load(open(p))
    if set(ov) != {"providers", "groups"}:
        sys.exit(rel + " must declare only providers and groups: %r" % sorted(ov))
    if ov.get("providers") != bp:
        sys.exit(rel + " providers is not the base opencode-go-personal entry: %r" % (ov.get("providers"),))
    og = ov.get("groups")
    if not isinstance(og, list):
        sys.exit(rel + " groups is not a list")
    if {g.get("id") for g in og if isinstance(g, dict)} != set(base_groups):
        sys.exit(rel + " group ids differ from base")
    for g in og:
        bg = base_groups[g["id"]]
        want = dict(bg)
        want["models"] = bg["models"][:1]
        if g != want:
            sys.exit(rel + " group %s differs from the reduced base group: %r" % (g["id"], g))
' "$_MAGPIE_TEMPLATE" "$DOTFILES/hosts/x13yg2/magpie.desired.json" "$DOTFILES/hosts/x1eg2/magpie.desired.json"
# The baseline: no auto/* routing-group ids and no direct opencode-go provider in
# models.json — pi logged out of it (2026-12), so magpie is the only Go route.
_MAGPIE_MODELS="$DOTFILES/base/pi/.pi/agent/models.json"
check "pi models: models.json parses and carries no auto/* model id anywhere" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
bad = []
def walk(v):
    if isinstance(v, dict):
        for x in v.values():
            walk(x)
    elif isinstance(v, list):
        for x in v:
            walk(x)
    elif isinstance(v, str) and (v.startswith("auto/") or "/auto/" in v):
        bad.append(v)
walk(d)
if bad:
    sys.exit("auto/* model ids survive: %r" % (sorted(set(bad)),))
' "$_MAGPIE_MODELS"
check "pi models: the direct opencode-go provider is gone (pi holds no Go credential)" \
    python3 -c '
import json, sys
p = json.load(open(sys.argv[1])).get("providers") or {}
if "opencode-go" in p:
    sys.exit("models.json still declares the direct opencode-go provider: %r"
             % (sorted(p),))
' "$_MAGPIE_MODELS"
check "pi models: magpie provider targets loopback and exposes exactly the template's groups" \
    python3 -c '
import json, sys
p = (json.load(open(sys.argv[1])).get("providers") or {}).get("magpie")
tpl = json.load(open(sys.argv[2]))
if not isinstance(p, dict):
    sys.exit("models.json has no magpie provider")
if p.get("baseUrl") != "http://127.0.0.1:3425/v1":
    sys.exit("magpie baseUrl is %r" % (p.get("baseUrl"),))
if p.get("api") != "openai-completions" or p.get("apiKey") != "magpie":
    sys.exit("magpie provider api/apiKey drifted: %r/%r" % (p.get("api"), p.get("apiKey")))
want = {"group/" + g["id"] for g in tpl.get("groups", [])}
models = p.get("models") or []
ids = [m.get("id") for m in models]
if len(ids) != len(set(ids)) or set(ids) != want:
    sys.exit("magpie models differ from template groups: missing=%r extra=%r"
             % (sorted(want - set(ids)), sorted(set(ids) - want)))
' "$_MAGPIE_MODELS" "$_MAGPIE_TEMPLATE"
# The limits mirror the official specs and the vendors' own agentic benchmark
# harnesses (GLM-5.3: Terminal-Bench 3.0 / FrontierSWE at 128K output; DeepSeek
# Harness at 1M context, 384K API output), so pin the numbers rather than
# trusting a hand edit to keep them honest.
check "pi models: the curated limits and the hy4 limits hold" \
    python3 -c '
import json, sys
provs = json.load(open(sys.argv[1])).get("providers") or {}
groups = {m.get("id"): m for m in (provs.get("magpie") or {}).get("models") or []}
want = {"deepseek-v4.1-flash": (1000000, 384000),
        "glm-5.3": (1000000, 131072),
        "glm-5.3-flash": (1000000, 131072),
        "hy4": (983040, 65536),
        "hy4-flash": (983040, 65536)}
for base, (ctx, out) in sorted(want.items()):
    g = groups.get("group/" + base) or {}
    if (g.get("contextWindow"), g.get("maxTokens")) != (ctx, out):
        sys.exit("%s limit drifted: %r/%r (want %d/%d)"
                 % (base, g.get("contextWindow"), g.get("maxTokens"), ctx, out))
' "$_MAGPIE_MODELS"
# Compaction reserves are policy too: one rule covers the roster — reserve equals
# the model's output cap (the worst case where a full response must fit before
# compaction fires). Pin the overrides against the caps, and pin full coverage.
check "pi: compaction reserves equal each model's output cap, all models covered" \
    python3 -c '
import json, sys
models = json.load(open(sys.argv[1])).get("providers", {}).get("magpie", {}).get("models") or []
caps = {"magpie/group/" + m["id"].replace("group/", ""): m["maxTokens"] for m in models}
caps.update({"claude-bridge/claude-sonnet-5-5": 128000, "claude-bridge/claude-opus-5-5": 128000})
ov = json.load(open(sys.argv[2])).get("compaction", {}).get("modelOverrides", {})
missing = sorted(set(caps) - set(ov))
if missing:
    sys.exit("no reserveTokens override for: %s" % ", ".join(missing))
for k, v in sorted(ov.items()):
    if k not in caps:
        sys.exit("reserve override names a model outside the roster: %s" % k)
    if v.get("reserveTokens") != caps[k]:
        sys.exit("%s reserve drifted: %r (want %d)" % (k, v.get("reserveTokens"), caps[k]))
' "$DOTFILES/base/pi/.pi/agent/models.json" "$DOTFILES/base/pi/.pi/agent/settings.desired.json"
check "pi: every magpie agent model pin uses a rotate group" \
    python3 -c '
import glob, json, sys
tpl = json.load(open(sys.argv[1]))
rotate = {"magpie/group/" + g["id"] for g in tpl.get("groups", []) if g.get("routing") == "rotate"}
bad = []
for f in sorted(glob.glob(sys.argv[2] + "/agents/*.md")):
    for line in open(f):
        if line.startswith("model: "):
            m = line[len("model: "):].strip()
            # claude-bridge pins are the documented exception: the advisor rides
            # the Claude Pro entitlement, not the Go subscription. The README
            # roster check above still requires the pin to be documented.
            if m not in rotate and not m.startswith("claude-bridge/"):
                bad.append(f.rsplit("/", 1)[-1] + " -> " + m)
            break
if bad:
    sys.exit("agent pins not on a rotate group: %s" % ", ".join(bad))
' "$_MAGPIE_TEMPLATE" "$DOTFILES/base/pi/.pi/agent"
check "pi: every magpie agent model pin names a declared magpie group" \
    python3 -c '
import glob, json, sys
tpl = json.load(open(sys.argv[1]))
refs = {"magpie/group/" + g["id"] for g in tpl.get("groups", [])}
bad = []
for f in sorted(glob.glob(sys.argv[2] + "/agents/*.md")):
    for line in open(f):
        if line.startswith("model: "):
            m = line[len("model: "):].strip()
            if m not in refs and not m.startswith("claude-bridge/"):
                bad.append(f.rsplit("/", 1)[-1] + " -> " + m)
            break
if bad:
    sys.exit("agent pins not declared as magpie groups: %s" % ", ".join(bad))
' "$_MAGPIE_TEMPLATE" "$DOTFILES/base/pi/.pi/agent"

check "magpie-apply: function exists in base/fish" test -f "$_MAGPIE_APPLY"
if command -v fish >/dev/null 2>&1; then
    check "magpie-apply: parses (fish -n)" fish -n "$_MAGPIE_APPLY"
fi
# base/fish's .gitignore is an allowlist, so a new own-file silently drops out of
# the repo without this. `--no-index` is what makes it a real test: without it a
# TRACKED file is never reported ignored, so the check passes even if the allowlist
# line were deleted. `-v` exits 0 printing the negation line for an allowlisted
# file not yet tracked; `-q` exits 1 for a non-ignored path in both cases.
check "magpie-apply: the function file is not git-ignored" \
    bash -c '! git -C "$1" check-ignore -q --no-index base/fish/.config/fish/functions/magpie-apply.fish' \
    _ "$DOTFILES"

# The stub `magpie` every behavioural case puts first on PATH. Logs one argv line
# per call to $MAGPIE_STUB_LOG and rewrites <files dir>/providers.json the way the
# real CLI does: `provider add` honors id= like 0.1.6814 (MAGPIE_STUB_ADD_ID still
# overrides it to force the CLI-ignores-id failure path), `provider set` applies
# the k=v fields, `provider fallback` sets the array. The files dir is
# $MAGPIE_STUB_FILES_DIR when set, else $XDG_CONFIG_HOME/magpie, and `magpie data`
# reports it unlogged (a read-only query, not a call). No network, no real magpie.
read -r -d '' _MAGPIE_STUB <<'PY' || true
#!/usr/bin/env python3
import json, os, re, sys

args = sys.argv[1:]
base = os.environ.get("MAGPIE_STUB_FILES_DIR") or os.path.join(
    os.environ["XDG_CONFIG_HOME"], "magpie")
if args == ["data"]:
    print("files: " + base)
    sys.exit(0)
with open(os.environ["MAGPIE_STUB_LOG"], "a") as f:
    f.write(" ".join(args) + "\n")
live = os.path.join(base, "providers.json")
settings_path = os.path.join(base, "_stub_settings.json")
gov_path = os.path.join(base, "_stub_governance.json")

SETTING_TYPES = {
    "noAutoUpdate": bool, "updateChannel": str, "redact": bool,
    "redactPersonal": bool, "redactKinds": dict, "redactWords": list,
    "redactWordsAnyCase": bool, "redactWordsWhole": bool, "redactShape": bool,
}
# Measured defaults before any apply: auto-update on, empty channel, all redaction
# off (empty object/list render as null under --json), discovery on, sessions off.
SETTING_DEFAULTS = {
    "noAutoUpdate": False, "updateChannel": "", "redact": False,
    "redactPersonal": False, "redactKinds": None, "redactWords": None,
    "redactWordsAnyCase": False, "redactWordsWhole": False, "redactShape": False,
}
GOV_DEFAULTS = {"accountsDiscovery": "on", "sessionsRead": "off"}


def load_state(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except OSError:
        return dict(default)


def save_state(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f)


def load():
    try:
        with open(live) as f:
            return json.load(f)
    except OSError:
        return {"providers": []}


def save(obj):
    os.makedirs(os.path.dirname(live), exist_ok=True)
    with open(live, "w") as f:
        json.dump(obj, f)


def group_slug(name):
    return re.sub(r"[^a-z0-9.]+", "-", name.lower()).strip("-")

if args[:2] == ["group", "add"]:
    obj = load()
    name = args[2]
    fields = dict(a.split("=", 1) for a in args[3:])
    gid = os.environ.get("MAGPIE_STUB_GROUP_ID") or group_slug(name)
    obj.setdefault("groups", []).append({
        "id": gid, "name": name,
        "members": fields.get("models", "").split(",") if fields.get("models") else [],
        "routing": fields.get("routing", "smart")})
    save(obj)
elif args[:2] == ["group", "set"]:
    obj = load()
    fields = dict(a.split("=", 1) for a in args[3:])
    for g in obj.get("groups", []):
        if g.get("id") == args[2]:
            if "name" in fields:
                g["name"] = fields["name"]
            if "models" in fields:
                g["members"] = fields["models"].split(",")
            if "routing" in fields:
                g["routing"] = fields["routing"]
    save(obj)
elif args[:2] == ["provider", "add"]:
    obj = load()
    fields = {}
    for a in args[3:]:
        if "=" in a:
            k, v = a.split("=", 1)
            fields[k] = v
    new_id = os.environ.get("MAGPIE_STUB_ADD_ID") or fields.get("id") or args[2]
    obj.setdefault("providers", []).append(
        {"id": new_id, "preset": args[2], "name": new_id, "models": []})
    save(obj)
elif args[:2] == ["provider", "set"]:
    obj = load()
    fields = dict(a.split("=", 1) for a in args[3:])
    for r in obj.get("providers", []):
        if r.get("id") == args[2]:
            if "name" in fields:
                r["name"] = fields["name"]
            if "models" in fields:
                r["models"] = fields["models"].split(",")
    save(obj)
elif args[:2] == ["provider", "fallback"]:
    obj = load()
    for r in obj.get("providers", []):
        if r.get("id") == args[2]:
            r["fallback"] = args[3:]
    save(obj)
elif args[:2] == ["settings", "get"]:
    state = load_state(settings_path, SETTING_DEFAULTS)
    key = args[2]
    val = state.get(key, SETTING_DEFAULTS.get(key))
    if "--json" in args[3:]:
        print("null" if val is None else json.dumps(val))
    elif isinstance(val, bool):
        print("on" if val else "off")
    else:
        print(val if isinstance(val, str) else json.dumps(val))
elif args[:2] == ["settings", "set"]:
    state = load_state(settings_path, SETTING_DEFAULTS)
    key, raw = args[2], args[3]
    typ = SETTING_TYPES.get(key)
    if typ is bool:
        val = raw in ("on", "true", "1")
    elif typ in (dict, list):
        try:
            val = json.loads(raw)
        except json.JSONDecodeError:
            val = raw.split(",") if typ is list else {}
    else:
        val = raw
    state[key] = val
    save_state(settings_path, state)
elif args[:2] == ["accounts", "discovery"]:
    gov = load_state(gov_path, GOV_DEFAULTS)
    if len(args) >= 3:
        gov["accountsDiscovery"] = args[2]
        save_state(gov_path, gov)
    else:
        print("account discovery is " + gov.get("accountsDiscovery", "off")
              + ": reads local agents' sign-ins as subscriptions")
elif args[:2] == ["sessions", "read"]:
    gov = load_state(gov_path, GOV_DEFAULTS)
    if len(args) >= 3:
        gov["sessionsRead"] = args[2]
        save_state(gov_path, gov)
    else:
        print("sessions read:")
        print(gov.get("sessionsRead", "off") + " pi")
sys.exit(0)
PY

# Every behavioural case below runs in a sandbox from these helpers: a throwaway
# repo (base/magpie/desired.json + secrets/env.fish), a throwaway
# XDG_CONFIG_HOME and the stub magpie above first on PATH, so neither the real
# config dir nor the real git-crypt store is ever touched. Both are exported
# because each check runs in its own `bash -c` child. argv: template JSON, live
# providers.json ("" = absent), secrets line ("" = no env.fish), optional stub
# settings state JSON and governance state JSON. Prints the dir; the caller traps
# the cleanup (a trap set inside `$(...)` fires on its return).
_magpie_sandbox() {
    local d; d=$(mktemp -d) || return 1
    mkdir -p "$d/bin" "$d/repo/base/magpie" "$d/repo/secrets" "$d/cfg/magpie" "$d/home"
    printf '%s' "$_MAGPIE_STUB" > "$d/bin/magpie"; chmod +x "$d/bin/magpie"
    printf '%s' "$1" > "$d/repo/base/magpie/desired.json"
    [ -n "$2" ] && printf '%s' "$2" > "$d/cfg/magpie/providers.json"
    [ -n "$3" ] && printf '%s\n' "$3" > "$d/repo/secrets/env.fish"
    [ -n "$4" ] && printf '%s' "$4" > "$d/cfg/magpie/_stub_settings.json"
    [ -n "$5" ] && printf '%s' "$5" > "$d/cfg/magpie/_stub_governance.json"
    printf '%s\n' "$d"
}
# Run magpie-apply inside a sandbox. argv: sandbox dir, function path, an extra
# `env` argument ("" for none, e.g. MAGPIE_STUB_ADD_ID=… or -u VAR), then the
# args for magpie-apply. `fish --no-config` because the user's config rewrites PATH
# and would put the real magpie back in front of the stub.
_magpie_run() {
    local d="$1" f="$2" x="$3"; shift 3
    # split the extra env argv on whitespace: `env "-u VAR"` is ONE argument to
    # BSD env and unsets nothing, so an ambient VAR would leak into the check.
    local -a extra=()
    [ -n "$x" ] && read -r -a extra <<< "$x"
    env "${extra[@]}" HOME="$d/home" XDG_CONFIG_HOME="$d/cfg" DOTFILES="$d/repo" \
        MAGPIE_STUB_LOG="$d/calls" \
        PATH="$d/bin${_MISE_REAL_BINS:+:$_MISE_REAL_BINS}:$PATH" \
        fish --no-config -c "set -gx PATH \"$d/bin\" \$PATH; \
            if not test (command -s magpie) = \"$d/bin/magpie\"; \
                echo 'magpie-apply test harness: resolved magpie is not the stub: '(command -s magpie) >&2; \
                exit 99; \
            end; \
            source \"$f\"; magpie-apply $*"
}
export -f _magpie_sandbox _magpie_run
export _MAGPIE_STUB

if command -v fish >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    # The whole functional group is gated. $1 is the function path; the sandbox
    # and the fish invocation come from the exported helpers above.
    if _full; then
    check "magpie-apply: a converged live file (models reordered) exits 0 and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3","hy4"],"fallback":["opencode-go-2/hy4"]}]}'\'' '\''{"providers":[{"id":"opencode-go","name":"OpenCode Work","preset":"opencode-go","models":["hy4","glm-5.3"],"fallback":["opencode-go-2/hy4"]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # "only the drifted fields" is the property: name drift alone sends name=, model
    # drift alone sends models=, and both go in ONE `provider set` call.
    check "magpie-apply: drift sends one provider set carrying only the drifted fields" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","models":["glm-5.3","hy4"]}]}'\'' '\''{"providers":[{"id":"opencode-go","name":"Old","preset":"opencode-go","models":["hy4","glm-5.3"]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider set opencode-go name=Work" "$d/calls" || exit 1
            printf "%s" '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","models":["hy4"]}]}'\'' > "$d/cfg/magpie/providers.json"
            rm -f "$d/calls"
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider set opencode-go models=glm-5.3,hy4" "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a declared fallback absent from live gets one provider fallback call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","fallback":["opencode-go-2/glm-5.3"]}]}'\'' '\''{"providers":[{"id":"opencode-go","preset":"opencode-go"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider fallback opencode-go opencode-go-2/glm-5.3" "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: group order drift sends one group set with only the drifted field" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"spill-x","name":"Spill X","models":["opencode-go-2/glm-5.3","opencode-go/glm-5.3"],"routing":"order"}]}'\'' '\''{"providers":[],"groups":[{"id":"spill-x","name":"Spill X","members":["opencode-go/glm-5.3","opencode-go-2/glm-5.3"],"routing":"order"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "group set spill-x models=opencode-go-2/glm-5.3,opencode-go/glm-5.3" "$d/calls" || exit 1
            grep -q '\''"members": \["opencode-go-2/glm-5.3", "opencode-go/glm-5.3"\]'\'' "$d/cfg/magpie/providers.json"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: -n reports an absent group without mutation, then apply adds it and keeps live-only groups" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"spill-new","name":"Spill New","models":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"order"}]}'\'' '\''{"providers":[],"groups":[{"id":"keep-me","name":"Keep Me","members":["x/y"],"routing":"smart"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" -n >/dev/null 2>&1
            test $? -eq 1 || exit 1
            test ! -s "$d/calls" || exit 1
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "group add Spill New models=opencode-go-2/hy4,opencode-go/hy4 routing=order" "$d/calls" || exit 1
            grep -q '\''"id": "spill-new"'\'' "$d/cfg/magpie/providers.json" || exit 1
            grep -q '\''"id": "keep-me"'\'' "$d/cfg/magpie/providers.json" || exit 1
            grep -q '\''"members": \["opencode-go-2/hy4", "opencode-go/hy4"\]'\'' "$d/cfg/magpie/providers.json"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: group name and routing drift send one group set carrying only those fields" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"spill-x","name":"Spill X","models":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"order"}]}'\'' '\''{"providers":[],"groups":[{"id":"spill-x","name":"Old Name","members":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"smart"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "group set spill-x name=Spill X routing=order" "$d/calls" || exit 1
            grep -q '\''"name": "Spill X"'\'' "$d/cfg/magpie/providers.json" || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a live group field with the wrong type exits 1 naming file, id and field" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"spill-x","name":"Spill X","models":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"order"}]}'\'' '\''{"providers":[],"groups":[{"id":"spill-x","name":7,"members":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"order"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*providers.json*spill-x*name*) ;; *) exit 1;; esac
            case "$out" in *Traceback*) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: an absent group whose id is not its name slug exits 1 before any magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"wrong-id","name":"Right Name","models":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"order"}]}'\'' '\''{"providers":[]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*wrong-id*right-name*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: an absent group colliding by name with a live-only group exits 1 before any magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"spill-new","name":"Spill New","models":["opencode-go-2/hy4","opencode-go/hy4"],"routing":"order"}]}'\'' '\''{"providers":[],"groups":[{"id":"other","name":"Spill New","members":["a/b"],"routing":"smart"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*spill-new*other*replace*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: duplicate group ids in the template exit 1 naming the id and make no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[{"id":"dup","name":"One","models":["a/b"],"routing":"order"},{"id":"dup","name":"Two","models":["a/b"],"routing":"order"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*dup*twice*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # Behavioural proof of "never prints a key": the key must reach the CLI (the log
    # line proves the fixture was not vacuous) and be absent from output.
    check "magpie-apply: an absent provider is added with the key from env.fish, and no output prints it" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":"OPENCODE_WORK_API_KEY"}]}'\'' "" '\''set -gx OPENCODE_WORK_API_KEY "sk-LEAKCANARY-9f3a"'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1) || exit 1
            case "$out" in *sk-LEAKCANARY-9f3a*) exit 1;; esac
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider add opencode-go sk-LEAKCANARY-9f3a id=opencode-go" "$d/calls"' _ "$_MAGPIE_APPLY"
    # A keyless preset (opencode-zen) declares no keyEnv: apply adds it with no key
    # argument and must not read secrets/env.fish at all (the locked fixture proves it).
    check "magpie-apply: an absent keyless provider is added with no key and env.fish is not read" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-zen","preset":"opencode-zen"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            printf '\''\0GITCRYPT\0\n'\'' > "$d/repo/secrets/env.fish"
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider add opencode-zen id=opencode-zen" "$d/calls" || exit 1
            grep -q '\''"id": "opencode-zen"'\'' "$d/cfg/magpie/providers.json" || exit 1' _ "$_MAGPIE_APPLY"
    # id= is honored by 0.1.6814: a fresh host lands the declared id verbatim even
    # when it differs from the preset name.
    check "magpie-apply: a fresh host lands the declared provider id via id=" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go-personal","preset":"opencode-go","keyEnv":"OPENCODE_PERSONAL_API_KEY"}]}'\'' "" '\''set -gx OPENCODE_PERSONAL_API_KEY "sk-LEAKCANARY-9f3a"'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider add opencode-go sk-LEAKCANARY-9f3a id=opencode-go-personal" "$d/calls" || exit 1
            python3 -c "import json,sys; ids=[p[\"id\"] for p in json.load(open(sys.argv[1]))[\"providers\"]]; assert ids == [\"opencode-go-personal\"], ids" "$d/cfg/magpie/providers.json"' _ "$_MAGPIE_APPLY"
    # The live file comes from `magpie data`, not from XDG_CONFIG_HOME: a magpie
    # resolving to another data dir (WSL interop) must still be applied where it reads.
    check "magpie-apply: the live file is magpie's data dir, not XDG_CONFIG_HOME" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":"OPENCODE_WORK_API_KEY"}]}'\'' "" '\''set -gx OPENCODE_WORK_API_KEY "sk-LEAKCANARY-9f3a"'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "MAGPIE_STUB_FILES_DIR=$d/alt/magpie" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider add opencode-go sk-LEAKCANARY-9f3a id=opencode-go" "$d/calls" || exit 1
            grep -q "opencode-go" "$d/alt/magpie/providers.json" || exit 1
            test ! -e "$d/cfg/magpie/providers.json"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: an absent provider with no key fails, names the env var, and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":"OPENCODE_MISSING_API_KEY"}]}'\'' "" '\''set -gx SOME_OTHER_VAR "x"'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *OPENCODE_MISSING_API_KEY*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # -n is the promote worklist: its exit code must predict "apply would change
    # something" while writing nothing and making no mutating magpie call.
    check "magpie-apply: -n on drift exits 1, makes no mutating magpie call, leaves the live file byte-identical" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","models":["glm-5.3","hy4"]}]}'\'' '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","models":["hy4"]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            h=$(shasum "$d/cfg/magpie/providers.json")
            _magpie_run "$d" "$1" "" -n >/dev/null 2>&1
            test $? -eq 1 || exit 1
            test ! -s "$d/calls" || exit 1
            test "$(shasum "$d/cfg/magpie/providers.json")" = "$h"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: -n on a converged live file exits 0" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3","hy4"]}]}'\'' '\''{"providers":[{"id":"opencode-go","name":"OpenCode Work","preset":"opencode-go","models":["hy4","glm-5.3"]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" -n >/dev/null 2>&1 || exit 1
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # Measured: a preset repeat can land under another id (or merge into an existing
    # provider), so apply must verify the declared id landed and stop.
    check "magpie-apply: a provider add that does not create the declared id exits 1" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":"OPENCODE_WORK_API_KEY"}]}'\'' "" '\''set -gx OPENCODE_WORK_API_KEY "sk-LEAKCANARY-9f3a"'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "MAGPIE_STUB_ADD_ID=opencode-go-99" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *"still absent"*) ;; *) exit 1;; esac
            case "$out" in *opencode-go-99*) ;; *) exit 1;; esac
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1' _ "$_MAGPIE_APPLY"
    # A duplicate id would make the template ambiguous (two entries driving one live
    # record), so validation rejects it before any magpie call.
    check "magpie-apply: a template with duplicate provider ids exits 1, names the id, and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go"},{"id":"opencode-go","preset":"opencode-go","name":"Second"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*opencode-go*) ;; *) exit 1;; esac
            case "$out" in *twice*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # A live field of the wrong type is reported as a magpie-apply error, not a raw
    # Python traceback, and the message names the file, provider id and field.
    check "magpie-apply: a live provider field with the wrong type exits 1 naming file, id and field" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","models":["glm-5.3"]}]}'\'' '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","models":7}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*providers.json*opencode-go*models*) ;; *) exit 1;; esac
            case "$out" in *Traceback*) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # The list itself is checked, but an item that is not a string would still reach
    # set() at the compare and raise a raw TypeError, so index() must reject it.
    check "magpie-apply: a live models item that is not a string exits 1 naming file, id and field" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","models":["glm-5.3"]}]}'\'' '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","models":[{"id":"x"}]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*providers.json*opencode-go*models*) ;; *) exit 1;; esac
            case "$out" in *Traceback*) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # A git-crypt locked store is refused, and the error names the var AND the file
    # the var should be in (the locked bytes are never parsed).
    check "magpie-apply: a git-crypt locked env.fish exits 1 naming the var and the file, makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":"OPENCODE_LOCKED_API_KEY"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            printf "\000GITCRYPT\000ciphertext" > "$d/repo/secrets/env.fish"
            out=$(_magpie_run "$d" "$1" "-u OPENCODE_LOCKED_API_KEY" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *OPENCODE_LOCKED_API_KEY*"$d/repo/secrets/env.fish"*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # A declared `fallback: []` can only ever mean "clear", which apply refuses, so the
    # template check rejects it up front — before the `provider set` that name drift
    # would otherwise send first.
    check "magpie-apply: a template with an empty fallback exits 1 naming the provider and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","fallback":[]}]}'\'' '\''{"providers":[{"id":"opencode-go","name":"Live","preset":"opencode-go","fallback":["opencode-go-2/hy4"]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*opencode-go*"never clears a fallback"*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # A declared `models: []` is refused for the same class of reason, measured: magpie
    # resets `models=` to the preset default (opencode-zen 2 → 24 models) instead of
    # clearing, so a "converged" compare would silently widen the exposed list.
    check "magpie-apply: a template with an empty models list exits 1 naming the provider and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","models":[]}]}'\'' '\''{"providers":[{"id":"opencode-go","name":"Live","preset":"opencode-go","models":["glm-5.3"]}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*opencode-go*"declares an empty"*) ;; *) exit 1;; esac
            case "$out" in *"preset default"*"omit the field"*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # -n is the promote worklist, so an absent provider must show the whole work a
    # real run would do: the add plus the name, models and fallback actions.
    check "magpie-apply: -n on an absent provider reports the add plus name, models and fallback drift" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","models":["hy4"],"fallback":["opencode-go-2/hy4"]}]}'\'' '\''{"providers":[]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" -n 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *"opencode-go added"*) ;; *) exit 1;; esac
            case "$out" in *"opencode-go name, models updated"*) ;; *) exit 1;; esac
            case "$out" in *"opencode-go fallback set"*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # A `magpie data` path that is not an absolute POSIX path means the magpie on
    # PATH is resolving outside this OS (the Windows binary through WSL interop):
    # Python treats `C:\...` as relative and would re-add every provider each run.
    check "magpie-apply: a non-POSIX data dir from magpie data exits 1 and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            cd "$d"
            out=$(_magpie_run "$d" "$1" '\''MAGPIE_STUB_FILES_DIR=C:\Users\me\AppData\magpie'\'' 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *magpie-apply:*non-POSIX*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # keyEnv names an env var, so a present-but-malformed value (including the
    # empty string, which used to mean keyless) is a template error caught before
    # any magpie call; keyless means the field is absent.
    check "magpie-apply: a malformed or empty keyEnv exits 1 naming the provider and makes no mutating magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":"lower-case"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*opencode-go*keyEnv*lower-case*) ;; *) exit 1;; esac
            test ! -s "$d/calls" || exit 1
            printf "%s" '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","keyEnv":""}]}'\'' > "$d/repo/base/magpie/desired.json"
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*opencode-go*keyEnv*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    # Settings and governance are partitive: a converged template exits 0 making no
    # mutating call, and the read-only probes it did make prove the compare ran.
    check "magpie-apply: a converged settings/governance template exits 0 and makes no mutating call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","models":["glm-5.3","hy4"]}],"settings":{"noAutoUpdate":true,"updateChannel":"stable","redact":false,"redactPersonal":false,"redactKinds":{},"redactWords":[],"redactWordsAnyCase":false,"redactWordsWhole":false,"redactShape":false},"governance":{"accountsDiscovery":"off","sessionsRead":"off"}}'\'' '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","models":["hy4","glm-5.3"]}]}'\'' "" '\''{"noAutoUpdate":true,"updateChannel":"stable","redact":false,"redactPersonal":false,"redactKinds":{},"redactWords":[],"redactWordsAnyCase":false,"redactWordsWhole":false,"redactShape":false}'\'' '\''{"accountsDiscovery":"off","sessionsRead":"off"}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            grep -qx "settings get noAutoUpdate --json" "$d/calls" || exit 1
            grep -qx "accounts discovery" "$d/calls" || exit 1
            test -z "$(grep -vE '\''^(settings get [A-Za-z]+ --json|accounts discovery|sessions read)$'\'' "$d/calls")"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: settings/governance drift sends settings set (on/off, empty JSON) and governance off" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"settings":{"noAutoUpdate":false,"updateChannel":"stable","redact":true,"redactPersonal":false,"redactKinds":{},"redactWords":[],"redactWordsAnyCase":false,"redactWordsWhole":true,"redactShape":false},"governance":{"accountsDiscovery":"off","sessionsRead":"off"}}'\'' "" "" '\''{"noAutoUpdate":true,"updateChannel":"daily","redact":false,"redactPersonal":true,"redactKinds":{"email":true},"redactWords":["x"],"redactWordsAnyCase":false,"redactWordsWhole":false,"redactShape":false}'\'' '\''{"accountsDiscovery":"on","sessionsRead":"on"}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            for want in \
                "settings set noAutoUpdate off" \
                "settings set updateChannel stable" \
                "settings set redact on" \
                "settings set redactPersonal off" \
                "settings set redactKinds {}" \
                "settings set redactWords []" \
                "settings set redactWordsWhole on" \
                "accounts discovery off" \
                "sessions read off"; do
                grep -qxF -- "$want" "$d/calls" || exit 1
            done
            test "$(grep -cE '\''^(settings set|accounts discovery (on|off)|sessions read (on|off))'\'' "$d/calls")" -eq 9' _ "$_MAGPIE_APPLY"
    check "magpie-apply: non-empty object/list settings values are sent as compact JSON" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"settings":{"redactKinds":{"pii":true},"redactWords":["alpha","beta"]}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            grep -qxF -- '\''settings set redactKinds {"pii":true}'\'' "$d/calls" || exit 1
            grep -qxF -- '\''settings set redactWords ["alpha","beta"]'\'' "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: -n reports settings/governance drift, exits 1, and makes only read-only calls" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"settings":{"noAutoUpdate":false},"governance":{"accountsDiscovery":"off"}}'\'' "" "" '\''{"noAutoUpdate":true}'\'' '\''{"accountsDiscovery":"on"}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            h1=$(shasum "$d/cfg/magpie/_stub_settings.json")
            h2=$(shasum "$d/cfg/magpie/_stub_governance.json")
            out=$(_magpie_run "$d" "$1" "" -n 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *"setting noAutoUpdate set to off"*) ;; *) exit 1;; esac
            case "$out" in *"governance accountsDiscovery set to off"*) ;; *) exit 1;; esac
            grep -qx "settings get noAutoUpdate --json" "$d/calls" || exit 1
            grep -qx "accounts discovery" "$d/calls" || exit 1
            test -z "$(grep -vE '\''^(settings get [A-Za-z]+ --json|accounts discovery|sessions read)$'\'' "$d/calls")" || exit 1
            test "$(shasum "$d/cfg/magpie/_stub_settings.json")" = "$h1" || exit 1
            test "$(shasum "$d/cfg/magpie/_stub_governance.json")" = "$h2"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: an untracked setting key exits 1 naming it and makes no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"settings":{"bogusSetting":true}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*bogusSetting*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a setting value of the wrong type exits 1 naming the key and makes no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"settings":{"noAutoUpdate":"on"}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*noAutoUpdate*wrong*type*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: an untracked governance key exits 1 naming it and makes no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"governance":{"bogusGov":"off"}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*bogusGov*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a governance value other than on/off exits 1 naming it and makes no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"governance":{"accountsDiscovery":"maybe"}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*accountsDiscovery*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a provider-only template makes no settings or governance call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go"}]}'\'' '\''{"providers":[{"id":"opencode-go","name":"Old","preset":"opencode-go"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "provider set opencode-go name=Work" "$d/calls" || exit 1
            ! grep -qE '\''^(settings|accounts|sessions)'\'' "$d/calls"' _ "$_MAGPIE_APPLY"
    # The mcp block writes the magpie-artifacts entry into pi's mcp.json and
    # Claude's ~/.claude.json, resolved to the real magpie binary, with no magpie
    # call at all.
    check "magpie-apply: a fresh host gets magpie-artifacts in pi and claude, with no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"mcp":{"clients":["pi","claude"],"servers":{"magpie-artifacts":{"args":["mcp","artifacts"],"toolExposure":{"publish_artifact":"direct"}}}}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            test ! -s "$d/calls" || exit 1
            python3 -c "
import json, os, sys
d = sys.argv[1]
cmd = os.path.realpath(os.path.join(d, \"bin\", \"magpie\"))
pi = json.load(open(os.path.join(d, \"home\", \".pi\", \"agent\", \"mcp.json\")))[\"mcpServers\"][\"magpie-artifacts\"]
assert pi == {\"command\": cmd, \"args\": [\"mcp\", \"artifacts\"], \"toolExposure\": {\"publish_artifact\": \"direct\"}}, pi
cl = json.load(open(os.path.join(d, \"home\", \".claude.json\")))[\"mcpServers\"][\"magpie-artifacts\"]
assert cl == {\"type\": \"stdio\", \"command\": cmd, \"args\": [\"mcp\", \"artifacts\"], \"env\": {}}, cl
" "$d" || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: mcp apply preserves other servers and Claude's own keys" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"mcp":{"clients":["pi","claude"],"servers":{"magpie-artifacts":{"args":["mcp","artifacts"]}}}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/home/.pi/agent"
            printf "%s" '\''{"mcpServers":{"other":{"command":"/bin/echo","args":[]}},"keep":1}'\'' > "$d/home/.pi/agent/mcp.json"
            printf "%s" '\''{"projects":{"x":{}},"mcpServers":{"other":{"type":"stdio","command":"/bin/echo","args":[]}}}'\'' > "$d/home/.claude.json"
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            python3 -c "
import json, sys
d = sys.argv[1]
pi = json.load(open(d + \"/home/.pi/agent/mcp.json\"))
assert pi[\"keep\"] == 1 and \"other\" in pi[\"mcpServers\"] and \"magpie-artifacts\" in pi[\"mcpServers\"], pi
cl = json.load(open(d + \"/home/.claude.json\"))
assert cl[\"projects\"] == {\"x\": {}} and \"other\" in cl[\"mcpServers\"] and \"magpie-artifacts\" in cl[\"mcpServers\"], cl
" "$d" || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: -n reports mcp drift and writes nothing; a converged run exits 0" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"mcp":{"clients":["pi"],"servers":{"magpie-artifacts":{"args":["mcp","artifacts"]}}}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" -n 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *"mcp pi magpie-artifacts added"*) ;; *) exit 1;; esac
            test ! -e "$d/home/.pi/agent/mcp.json" || exit 1
            _magpie_run "$d" "$1" "" >/dev/null 2>&1 || exit 1
            _magpie_run "$d" "$1" "" -n >/dev/null 2>&1 || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a bad mcp toolExposure or client exits 1 naming it and writes nothing" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"mcp":{"clients":["pi"],"servers":{"magpie-artifacts":{"args":["mcp","artifacts"],"toolExposure":{"publish_artifact":"sometimes"}}}}}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*publish_artifact*) ;; *) exit 1;; esac
            test ! -e "$d/home/.pi/agent/mcp.json" || exit 1
            test ! -s "$d/calls" || exit 1
            printf "%s" '\''{"providers":[],"mcp":{"clients":["codex"],"servers":{}}}'\'' > "$d/repo/base/magpie/desired.json"
            out=$(_magpie_run "$d" "$1" "" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*codex*) ;; *) exit 1;; esac' _ "$_MAGPIE_APPLY"
    # Promote is the other direction: live state becomes the template.
    check "magpie-apply: -n --promote on converged state exits 0 and leaves the template untouched" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[],"settings":{"noAutoUpdate":true},"governance":{"accountsDiscovery":"off"}}'\'' "" "" '\''{"noAutoUpdate":true}'\'' '\''{"accountsDiscovery":"off","sessionsRead":"off"}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            h=$(shasum "$d/repo/base/magpie/desired.json")
            out=$(_magpie_run "$d" "$1" "" -n --promote 2>&1)
            test $? -eq 0 || exit 1
            test "$(shasum "$d/repo/base/magpie/desired.json")" = "$h" || exit 1
            case "$out" in *converged*) ;; *) exit 1;; esac' _ "$_MAGPIE_APPLY"
    check "magpie-apply: a live setting flip promotes into the template, then apply -n exits 0" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"settings":{"noAutoUpdate":true},"governance":{"accountsDiscovery":"off"}}'\'' "" "" '\''{"noAutoUpdate":false}'\'' '\''{"accountsDiscovery":"off","sessionsRead":"off"}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            h=$(shasum "$d/repo/base/magpie/desired.json")
            out=$(_magpie_run "$d" "$1" "" -n --promote 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *"setting noAutoUpdate true -> false"*) ;; *) exit 1;; esac
            test "$(shasum "$d/repo/base/magpie/desired.json")" = "$h" || exit 1
            _magpie_run "$d" "$1" "" --promote >/dev/null 2>&1 || exit 1
            grep -q '\''"noAutoUpdate": false'\'' "$d/repo/base/magpie/desired.json" || exit 1
            _magpie_run "$d" "$1" "" -n >/dev/null 2>&1 || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: promote keeps keyEnv, reports live-only providers, and never copies a key" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go","name":"Work","preset":"opencode-go","keyEnv":"OPENCODE_WORK_API_KEY","models":["glm-5.3"]}],"settings":{},"governance":{}}'\'' '\''{"providers":[{"id":"opencode-go","preset":"opencode-go","name":"OpenCode Work","models":["hy4"],"key":"sk-LEAKCANARY-1234"},{"id":"claude","preset":"claude","name":"Claude"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            out=$(_magpie_run "$d" "$1" "" --promote 2>&1) || exit 1
            case "$out" in *"live-only provider claude not promoted"*) ;; *) exit 1;; esac
            grep -q OPENCODE_WORK_API_KEY "$d/repo/base/magpie/desired.json" || exit 1
            grep -q '"hy4"' "$d/repo/base/magpie/desired.json" || exit 1
            ! grep -q LEAKCANARY "$d/repo/base/magpie/desired.json" || exit 1
            ! grep -q '"claude"' "$d/repo/base/magpie/desired.json" || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: promote adds a live group, skips auto/* groups, and carries mcp through" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[],"groups":[],"settings":{},"governance":{},"mcp":{"clients":["pi"],"servers":{"magpie-artifacts":{"args":["mcp","artifacts"]}}}}'\'' '\''{"providers":[],"groups":[{"id":"spill-new","name":"Spill New","members":["opencode-go/hy4","opencode-go-2/hy4"],"routing":"order"},{"id":"auto/hy4","name":"Hy4","members":["a/b"],"routing":"smart"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            _magpie_run "$d" "$1" "" --promote >/dev/null 2>&1 || exit 1
            python3 -c "
import json, sys
t = json.load(open(sys.argv[1]))
assert [g[\"id\"] for g in t[\"groups\"]] == [\"spill-new\"], t[\"groups\"]
assert t[\"mcp\"][\"servers\"][\"magpie-artifacts\"][\"args\"] == [\"mcp\", \"artifacts\"], t.get(\"mcp\")
" "$d/repo/base/magpie/desired.json" || exit 1' _ "$_MAGPIE_APPLY"
    # Host overlay: whole-top-level-key replacement over the five template keys.
    # (i) Live has both providers and a 2-member group; the overlay shrinks it to
    # the Personal provider and a 1-member group -> one group set, no provider call.
    check "magpie-apply: host overlay sends one group set to the 1-member list and no provider call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go-work","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3"]},{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3","opencode-go-work/glm-5.3"],"routing":"rotate"}]}'\'' '\''{"providers":[{"id":"opencode-go-work","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3"]},{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","members":["opencode-go-personal/glm-5.3","opencode-go-work/glm-5.3"],"routing":"rotate"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/hosts/x13yg2"
            printf "%s" '\''{"providers":[{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3"],"routing":"rotate"}]}'\'' > "$d/repo/hosts/x13yg2/magpie.desired.json"
            _magpie_run "$d" "$1" "MAGPIE_APPLY_HOST=x13yg2" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 1 || exit 1
            grep -qx "group set glm-5.3 models=opencode-go-personal/glm-5.3" "$d/calls" || exit 1
            ! grep -qE "^(provider |group add )" "$d/calls" || exit 1
            python3 -c "import json,sys; gs=json.load(open(sys.argv[1]))[\"groups\"]; assert gs[0][\"members\"] == [\"opencode-go-personal/glm-5.3\"], gs" "$d/cfg/magpie/providers.json"' _ "$_MAGPIE_APPLY"
    # (ii) Fresh host with the overlay: only the overlay provider (declared id lands
    # via id=) and the overlay's 1-member groups are added.
    check "magpie-apply: fresh host with overlay adds only the overlay provider and 1-member groups" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go-work","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3","hy4"]},{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3","hy4"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3","opencode-go-work/glm-5.3"],"routing":"rotate"},{"id":"hy4","name":"Hy4","models":["opencode-go-personal/hy4","opencode-go-work/hy4"],"routing":"rotate"}]}'\'' "" '\''set -gx OPENCODE_PERSONAL_API_KEY "sk-LEAKCANARY-9f3a"'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/hosts/x13yg2"
            printf "%s" '\''{"providers":[{"id":"opencode-go-personal","preset":"opencode-go","keyEnv":"OPENCODE_PERSONAL_API_KEY"}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3"],"routing":"rotate"},{"id":"hy4","name":"Hy4","models":["opencode-go-personal/hy4"],"routing":"rotate"}]}'\'' > "$d/repo/hosts/x13yg2/magpie.desired.json"
            _magpie_run "$d" "$1" "MAGPIE_APPLY_HOST=x13yg2" >/dev/null 2>&1 || exit 1
            test "$(wc -l < "$d/calls" | tr -d " ")" -eq 3 || exit 1
            grep -qx "provider add opencode-go sk-LEAKCANARY-9f3a id=opencode-go-personal" "$d/calls" || exit 1
            grep -qx "group add GLM-5.3 models=opencode-go-personal/glm-5.3 routing=rotate" "$d/calls" || exit 1
            grep -qx "group add Hy4 models=opencode-go-personal/hy4 routing=rotate" "$d/calls" || exit 1
            ! grep -q opencode-go-work "$d/calls" || exit 1
            python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert [p[\"id\"] for p in d[\"providers\"]] == [\"opencode-go-personal\"], d[\"providers\"]; assert all(len(g[\"members\"]) == 1 for g in d[\"groups\"]), d[\"groups\"]" "$d/cfg/magpie/providers.json"' _ "$_MAGPIE_APPLY"
    # (iii) -n reports the merged drift, exits 1, and mutates nothing.
    check "magpie-apply: -n on a host overlay reports merged drift, exits 1 and mutates nothing" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go-work","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3"]},{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3","opencode-go-work/glm-5.3"],"routing":"rotate"}]}'\'' '\''{"providers":[{"id":"opencode-go-work","name":"OpenCode Work","preset":"opencode-go","models":["glm-5.3"]},{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","members":["opencode-go-personal/glm-5.3","opencode-go-work/glm-5.3"],"routing":"rotate"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/hosts/x13yg2"
            printf "%s" '\''{"providers":[{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3"],"routing":"rotate"}]}'\'' > "$d/repo/hosts/x13yg2/magpie.desired.json"
            h=$(shasum "$d/cfg/magpie/providers.json")
            out=$(_magpie_run "$d" "$1" "MAGPIE_APPLY_HOST=x13yg2" -n 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in *"group glm-5.3 models updated"*) ;; *) exit 1;; esac
            test ! -s "$d/calls" || exit 1
            test "$(shasum "$d/cfg/magpie/providers.json")" = "$h"' _ "$_MAGPIE_APPLY"
    # (iv) Promote routes overlay-declared keys to the overlay file and inherited
    # keys to base; here the inherited settings/governance already match live, so
    # base stays byte-identical.
    check "magpie-apply: --promote writes overlay-declared keys to the overlay and leaves base untouched" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[{"id":"opencode-go-work","name":"OpenCode Work","preset":"opencode-go","keyEnv":"OPENCODE_WORK_API_KEY","models":["glm-5.3"]},{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","keyEnv":"OPENCODE_PERSONAL_API_KEY","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3","opencode-go-work/glm-5.3"],"routing":"rotate"}],"settings":{"noAutoUpdate":false,"updateChannel":""},"governance":{"accountsDiscovery":"on","sessionsRead":"off"}}'\'' '\''{"providers":[{"id":"opencode-go-personal","preset":"opencode-go","name":"Live Personal","models":["hy4"]},{"id":"opencode-go-work","preset":"opencode-go","name":"OpenCode Work","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM Live","members":["opencode-go-personal/hy4"],"routing":"rotate"}]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/hosts/x13yg2"
            printf "%s" '\''{"providers":[{"id":"opencode-go-personal","name":"OpenCode Personal","preset":"opencode-go","keyEnv":"OPENCODE_PERSONAL_API_KEY","models":["glm-5.3"]}],"groups":[{"id":"glm-5.3","name":"GLM-5.3","models":["opencode-go-personal/glm-5.3"],"routing":"rotate"}]}'\'' > "$d/repo/hosts/x13yg2/magpie.desired.json"
            h=$(shasum "$d/repo/base/magpie/desired.json")
            _magpie_run "$d" "$1" "MAGPIE_APPLY_HOST=x13yg2" --promote >/dev/null 2>&1 || exit 1
            test "$(shasum "$d/repo/base/magpie/desired.json")" = "$h" || exit 1
            python3 -c "import json,sys; o=json.load(open(sys.argv[1])); assert set(o) == {\"providers\",\"groups\"}, set(o); assert o[\"providers\"] == [{\"id\":\"opencode-go-personal\",\"preset\":\"opencode-go\",\"name\":\"Live Personal\",\"keyEnv\":\"OPENCODE_PERSONAL_API_KEY\",\"models\":[\"hy4\"]}], o[\"providers\"]; assert o[\"groups\"] == [{\"id\":\"glm-5.3\",\"name\":\"GLM Live\",\"models\":[\"opencode-go-personal/hy4\"],\"routing\":\"rotate\"}], o[\"groups\"]" "$d/repo/hosts/x13yg2/magpie.desired.json" || exit 1
            _magpie_run "$d" "$1" "MAGPIE_APPLY_HOST=x13yg2" -n >/dev/null 2>&1 || exit 1' _ "$_MAGPIE_APPLY"
    check "magpie-apply: an overlay with an unsupported top-level key exits 1 naming it and makes no magpie call" \
        bash -c 'd=$(_magpie_sandbox '\''{"providers":[]}'\'') || exit 1
            trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/hosts/x13yg2"
            printf "%s" '\''{"providers":[],"bogusKey":true}'\'' > "$d/repo/hosts/x13yg2/magpie.desired.json"
            out=$(_magpie_run "$d" "$1" "MAGPIE_APPLY_HOST=x13yg2" 2>&1)
            test $? -eq 1 || exit 1
            case "$out" in magpie-apply:*bogusKey*) ;; *) exit 1;; esac
            test ! -s "$d/calls"' _ "$_MAGPIE_APPLY"
    else
        _defer 49
    fi
else
    _skip "magpie-apply: functional tests" "fish + python3 not both callable in this env"
fi

# Host-dependent, and local: `magpie presets` is a static list (no network). Apply
# itself is NEVER run here — it writes the real config dir and needs keys.
if command -v magpie >/dev/null 2>&1; then
    check "magpie: every template preset appears in the CLI's preset list" \
        python3 -c '
import json, subprocess, sys
out = subprocess.run(["magpie", "presets"], capture_output=True, text=True).stdout.split()
missing = [p["preset"] for p in json.load(open(sys.argv[1]))["providers"]
           if p["preset"] not in out]
if missing:
    sys.stderr.write("presets absent from `magpie presets`: " + ", ".join(missing) + "\n")
    sys.exit(1)
' "$_MAGPIE_TEMPLATE"
else
    _skip "magpie: every template preset appears in the CLI's preset list" \
        "no magpie on PATH on this host (CI)"
fi

# ── repo-list ────────────────────────────────────────────────────────────────
# Its own section, because repo-list is navigation, not workstreams: it outlived pwt and
# must not be swept away with any future reorganisation of this file — 10 checks here,
# seven of them full-mode-only.
section "repo-list"

# The rule is subtle enough to have been got wrong twice during development, so each
# branch is asserted directly.
_RL="$DOTFILES/base/tmux/bin/repo-list"
check "repo-list: helper exists in base/tmux/bin" test -f "$_RL"
check "repo-list: is executable" test -x "$_RL"
check_full "repo-list: shellcheck clean" shellcheck -S warning "$_RL"
check_full "repo-list: runs under /bin/bash (3.2 on macOS)" \
    env WT_SRC="$DOTFILES/.git" /bin/bash "$_RL" --stdin < /dev/null
check_full "repo-list: keeps a repo root, drops its subdirectories" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT; cd "$d"; git init -q; mkdir -p sub/deep
        out=$(printf "%s\n%s\n%s\n" "$d" "$d/sub" "$d/sub/deep" | "$1" --stdin)
        [[ "$out" == "$d" ]]' _ "$_RL"
check_full "repo-list: keeps a path that is in no repo (nothing hidden)" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT; mkdir -p "$d/standalone"
        out=$(printf "%s\n" "$d/standalone" | "$1" --stdin)
        [[ "$out" == "$d/standalone" ]]' _ "$_RL"
check_full "repo-list: drops .git and __worktrees paths" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT; cd "$d"; git init -q
        out=$(printf "%s\n%s\n" "$d/.git" "$d/__worktrees/x" | "$1" --stdin)
        [[ -z "$out" ]]' _ "$_RL"
# The two navigation roots must not depend on zoxide still holding a score for
# them: a fresh WT_SRC has no zoxide entries at all, so this exercises the
# always-emit path. Home first, source root last (outer -> inner).
check_full "repo-list: always offers ~ and the source root, in that order" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        out=$(WT_SRC="$d" "$1" 2>/dev/null)
        [[ "$(printf "%s\n" "$out" | head -1)" == "$HOME" ]] &&
        [[ "$(printf "%s\n" "$out" | tail -1)" == "$d" ]]' _ "$_RL"
check_full "repo-list: --stdin filters exactly the given list (no injection)" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        out=$(printf "" | WT_SRC="$d" "$1" --stdin)
        [[ -z "$out" ]]' _ "$_RL"
# --stdin must pass paths through untouched: skipping $HOME/$SRC there (they are
# skipped in zoxide mode to avoid re-emitting them) silently dropped input lines.
check "repo-list: --stdin passes the roots through unchanged" \
    bash -c 'out=$(printf "%s\n%s\n" "$HOME" "$1" | "$2" --stdin)
        [[ "$out" == "$HOME"$'"'"'\n'"'"'"$1" ]]' _ "$HOME/src" "$_RL"

# ── worktrunk (wt) ───────────────────────────────────────────────────────────
# wt owns git worktrees; it does NOT own tmux windows, session ids or agent state.
# Two upstream facts drive the shape here, and neither is visible from the code that
# depends on them: worktrunk writes no info/exclude (so __worktrees/ would pollute git
# status), and its pre-start hook runs with no template variables in the environment and
# blocks creation until it finishes. The wt-free block below is the real guard — CI
# installs no mise, so every wt-gated check is merely deferred there.
section "worktrunk (wt)"

_WT_PKG="$DOTFILES/base/worktrunk"
_WT_CFG="$_WT_PKG/.config/worktrunk/config.toml"
_WT_EXCL="$_WT_PKG/bin/wt-exclude"
_WT_DOC="$DOTFILES/docs/WT.md"
_WT_MISE="$DOTFILES/base/mise/.config/mise/config.toml"

check_has "wt: worktrees land inside the repo at __worktrees/" \
    '^worktree-path = ".*__worktrees/' "$_WT_CFG"
# pre-start, not post-start: the harness links must exist before `wt switch --create -x`
# can launch an agent, and pre-start blocks until the hook returns.
check "wt: a user pre-start hook runs wt-exclude" bash -c \
    'grep -A1 -x "\[pre-start\]" "$1" | grep -q "^exclude = .*wt-exclude"' _ "$_WT_CFG"
check "wt: wt-exclude is executable (an unrunnable hook fails silently)" \
    test -x "$_WT_EXCL"
check_has "wt: mise pins worktrunk at an exact version" \
    '^"aqua:max-sixty/worktrunk" = "[0-9]+\.[0-9]+\.[0-9]+"$' "$_WT_MISE"
check "wt: bootstrap stows the package" \
    bash -c 'grep -q "stow_dir.*DOTFILES/base.*worktrunk" "$1"' _ "$DOTFILES/bootstrap.sh"
# The surviving contract needs a pointer from AGENTS.md, which is the map: an unlinked
# doc goes unread.
check_has "AGENTS.md: points at docs/WT.md" 'docs/WT\.md' "$DOTFILES/AGENTS.md"
check_has "wt: the contract forbids --force" 'Never `wt remove --force`' "$_WT_DOC"
check_has "wt: the contract warns that ignored files are deleted" \
    'Ignored files are not protection' "$_WT_DOC"
check_not "wt: the contract cites no host-local plan" '\.pi/plans' "$_WT_DOC"

# Tombstones. The REMOVAL is load-bearing: two workstream models in one tmux server is
# exactly the failure pwt existed to prevent (two agents on one session, silently losing
# turns), so every piece that could come back gets a check rather than a comment.
_WT_TMUX="$DOTFILES/base/tmux/.config/tmux/tmux.conf"
check "wt: the pwt function is gone" \
    test ! -e "$DOTFILES/base/fish/.config/fish/functions/pwt.fish"
check "wt: its completion is gone" \
    test ! -e "$DOTFILES/base/fish/.config/fish/completions/pwt.fish"
check "wt: the panel, tap, preview and revive scripts are gone" bash -c \
    'for f in pwt-pick pwt-osc pwt-preview pwt-revive-restored; do
        [ -e "$1/base/tmux/bin/$f" ] && exit 1
     done; exit 0' _ "$DOTFILES"
check "wt: docs/PWT.md is gone" test ! -e "$DOTFILES/docs/PWT.md"
check_not "wt: no pwt-era state flag survives in tmux.conf" \
    '@pwt_|@pi_alert|@pi_state|PI_PROGRAM_STATUS' "$_WT_TMUX"
check_has "wt: the bar flag is pi's own (@pi_waiting, not the retired tap)" \
    '@pi_waiting' "$_WT_TMUX"
# C-f's binding wraps onto a continuation line, so this greps the LINE AFTER it rather
# than assuming one line — the shape that made the first version of this check pass
# vacuously against nothing.
check "wt: C-f still reaches repo-list (navigation outlived the panel)" bash -c \
    'grep -A1 "^bind-key C-f " "$1" | grep -q "repo-list"' _ "$_WT_TMUX"
# The panel's BINARY is what must not come back (asserted above); the KEY was reused by
# its replacement, so this pins the successor rather than forbidding the binding.
check_has "wt: C-w runs the cross-repo view" '^bind-key C-w .*wt-all' "$_WT_TMUX"
check_not "wt: no post-restore revive hook survives" \
    'resurrect-hook-post-restore-all' "$_WT_TMUX"

# The wt-free guard. It drives the script itself, so it runs in CI — where every
# wt-gated check is deferred — and it is the only guard on the newline pad now that pwt's
# _full fixtures are gone. Exact bytes after two runs pins three
# properties in one assertion: the pad, the single line (idempotence), no blank line.
_wt_d=$(mktemp -d)
trap 'rm -rf "$_wt_d"' EXIT
git init -q "$_wt_d/pad"
printf 'node_modules/' > "$_wt_d/pad/.git/info/exclude"    # no trailing newline: the trap
( cd "$_wt_d/pad" && "$_WT_EXCL" && "$_WT_EXCL" )
check "wt-exclude: pads a newline-less last line, writes __worktrees/ once, run twice" \
    bash -c 'printf "node_modules/\n__worktrees/\n" | cmp -s - "$1"' _ "$_wt_d/pad/.git/info/exclude"
check "wt-exclude: node_modules/ is still ignored after the pad" \
    git -C "$_wt_d/pad" check-ignore -q node_modules/x
mkdir -p "$_wt_d/pad/__worktrees/demo"
printf 'x\n' > "$_wt_d/pad/__worktrees/demo/f"
check "wt-exclude: __worktrees/ stays out of status AND out of add -A" bash -c \
    'cd "$1" && ! git status --porcelain | grep -q __worktrees &&
     git add -A && ! git ls-files | grep -q __worktrees' _ "$_wt_d/pad"
# The team harness links: pi reads .pi/mcp.json and .pi/extensions from the directory it
# starts in, Claude Code .claude/settings.json, Codex .codex/rules — never an ancestor, so
# a worktree without them starts with no team MCP and no live-infra deny rules.
mkdir -p "$_wt_d/link/ws/.pi/extensions" "$_wt_d/link/ws/.claude" "$_wt_d/link/ws/.codex/rules" \
    "$_wt_d/link/ws/work/repo"
: > "$_wt_d/link/ws/.envrc"
printf '{}' > "$_wt_d/link/ws/.pi/mcp.json"
printf '{}' > "$_wt_d/link/ws/.claude/settings.json"
printf 'x' > "$_wt_d/link/ws/.codex/rules/live-infra.rules"
git init -q -b main "$_wt_d/link/ws/work/repo"
git -C "$_wt_d/link/ws/work/repo" -c commit.gpgsign=false -c user.email=c@example.invalid \
    -c user.name=c commit -q --allow-empty -m init
git -C "$_wt_d/link/ws/work/repo" worktree add -q \
    "$_wt_d/link/ws/work/repo/__worktrees/slug" -b slug 2>/dev/null
( cd "$_wt_d/link/ws/work/repo/__worktrees/slug" && "$_WT_EXCL" )
check "wt-exclude: links the workspace's team harness files into a new worktree" bash -c \
    'w="$1/link/ws/work/repo/__worktrees/slug"
     for f in .pi/mcp.json .pi/extensions .claude/settings.json .codex/rules/live-infra.rules; do
         [ -L "$w/$f" ] || exit 1
     done' _ "$_wt_d"
check "wt-exclude: each linked file is ignored in the worktree" bash -c \
    'cd "$1/link/ws/work/repo/__worktrees/slug" || exit 1
     for f in .pi/mcp.json .pi/extensions .claude/settings.json .codex/rules/live-infra.rules; do
         [ -L "$f" ] || exit 1
         git check-ignore -q "$f" || exit 1
     done
     [ -z "$(git status --porcelain)" ] || exit 1' _ "$_wt_d"
check "wt-exclude: a worktree outside any workspace gets no team links" bash -c \
    'git init -q -b main "$1/personal/repo"
     git -C "$1/personal/repo" -c commit.gpgsign=false -c user.email=c@example.invalid \
         -c user.name=c commit -q --allow-empty -m init
     git -C "$1/personal/repo" worktree add -q "$1/personal/repo/__worktrees/x" -b x 2>/dev/null
     ( cd "$1/personal/repo/__worktrees/x" && "$2" ) || exit 1
     [ ! -e "$1/personal/repo/__worktrees/x/.pi/mcp.json" ]' _ "$_wt_d" "$_WT_EXCL"
# A repo below a sandboxed HOME that carries its own $HOME/.envrc and $HOME/.pi/mcp.json:
# $HOME is never a workspace, and the fake HOME under /var proves the physical-path compare
# (git answers /private/var, and a string compare would walk past the stop).
check "wt-exclude: a \$HOME/.envrc is not a workspace (no team links, alias paths)" bash -c '
    t="$1/h"; mkdir -p "$t/.pi" "$t/repo"
    : > "$t/.envrc"; printf "{}" > "$t/.pi/mcp.json"
    git init -q -b main "$t/repo"
    git -C "$t/repo" -c commit.gpgsign=false -c user.email=c@example.invalid -c user.name=c \
        commit -q --allow-empty -m init
    git -C "$t/repo" worktree add -q "$t/repo/__worktrees/x" -b x 2>/dev/null
    ( cd "$t/repo/__worktrees/x" && HOME="$t" "$2" ) || exit 1
    [ ! -e "$t/repo/__worktrees/x/.pi/mcp.json" ]' _ "$_wt_d" "$_WT_EXCL"
# direnv approval carry-over: a fresh worktree of a repo with its own tracked .envrc is
# blocked until direnv approves that path. The hook approves it only when the bytes equal
# the main checkout's and that one already resolves (a stub direnv stands in, exec rc 0
# = approved, anything else = blocked). Never approves new content.
mkdir -p "$_wt_d/al/home" "$_wt_d/al/bin" "$_wt_d/al/repo"
printf 'export PAE_MARK=x\n' > "$_wt_d/al/repo/.envrc"
git init -q -b main "$_wt_d/al/repo"
git -C "$_wt_d/al/repo" add .envrc
git -C "$_wt_d/al/repo" -c commit.gpgsign=false -c user.email=c@example.invalid \
    -c user.name=c commit -qm init
git -C "$_wt_d/al/repo" worktree add -q "$_wt_d/al/repo/__worktrees/slug" -b slug 2>/dev/null
printf '#!/bin/sh\ncase "$1" in\n    exec) exit "${STUB_EXEC_RC:-0}";;\n    allow) printf "%%s\\n" "$2" >> "$STUB_ALLOW_LOG";;\nesac\n' \
    > "$_wt_d/al/bin/direnv"
chmod +x "$_wt_d/al/bin/direnv"
_al_log="$_wt_d/al/allow.log"
_al_run() {  # exec-rc log
    ( cd "$_wt_d/al/repo/__worktrees/slug" \
      && env -i HOME="$_wt_d/al/home" PATH="$_wt_d/al/bin:/usr/bin:/bin" \
          STUB_EXEC_RC="$1" STUB_ALLOW_LOG="$2" bash "$_WT_EXCL" ) || true
}
rm -f "$_al_log"; _al_run 0 "$_al_log"
check "wt-exclude: approves a worktree .envrc whose bytes the main checkout already had approved" \
    bash -c 'grep -q "repo/__worktrees/slug" "$1"' _ "$_al_log"
rm -f "$_al_log"; _al_run 1 "$_al_log"
check "wt-exclude: does not approve when the main checkout's .envrc is not approved" \
    test ! -s "$_al_log"
printf 'export PAE_MARK=y\n' > "$_wt_d/al/repo/__worktrees/slug/.envrc"
_al_run 0 "$_al_log"
check "wt-exclude: does not approve a worktree .envrc that differs from the main checkout's" \
    test ! -s "$_al_log"
check_has "wt: the contract records that the hook links the team harness files" \
    'links the workspace' "$_WT_DOC"

# End to end through the real binary: full mode only (it creates a worktree and waits for
# a pre-start hook), and only with a USABLE wt — command -v is not enough, since a mise
# shim with no version selected answers "No version is set for shim", and WSL leaks
# Windows Terminal's wt.exe through interop.
_wt_usable=0
case $(command -v wt 2>/dev/null) in
    ""|/mnt/*) ;;
    *) wt --version >/dev/null 2>&1 && _wt_usable=1 ;;
esac
# Both fixtures below run the binary under a SCRATCH HOME (that is the point: no user
# worktrunk config). A mise shim resolves WHICH version from $HOME, so there it answers
# "wt is not a valid shim" while `wt --version` passes under the real HOME — the fixture
# then creates nothing and two checks fail for a reason that has nothing to do with wt.
# Resolve the real binary once, the way pi-use does, and run that.
_wt_bin=$(command -v wt 2>/dev/null || true)
if [ "$_wt_usable" = 1 ] && command -v mise >/dev/null 2>&1; then
    _wt_real=$(mise which wt 2>/dev/null | tail -1)
    [ -n "$_wt_real" ] && [ -x "$_wt_real" ] && _wt_bin=$_wt_real
fi
if _full && [ "$_wt_usable" = 1 ]; then
    _wt_h="$_wt_d/home"
    _wt_r="$_wt_h/repo"
    mkdir -p "$_wt_h/bin" "$_wt_h/.config/worktrunk"
    ln -s "$_WT_EXCL" "$_wt_h/bin/wt-exclude"
    cp "$_WT_CFG" "$_wt_h/.config/worktrunk/config.toml"
    git init -q -b main "$_wt_r"
    printf 'base\n' > "$_wt_r/a.txt"
    git -C "$_wt_r" add -A
    git -C "$_wt_r" -c commit.gpgsign=false -c user.email=c@example.invalid \
        -c user.name=c commit -qm init
    ( cd "$_wt_r" && HOME="$_wt_h" XDG_CONFIG_HOME="$_wt_h/.config" \
        "$_wt_bin" switch --create demo --base @ --no-cd </dev/null >/dev/null 2>&1 )
    check "wt: the binary creates __worktrees/demo (precondition for the next check)" \
        test -d "$_wt_r/__worktrees/demo"
    _wt_ok=0
    for _wt_i in 1 2 3 4 5 6 7 8 9 10; do
        if ! git -C "$_wt_r" status --porcelain 2>/dev/null | grep -q __worktrees; then
            _wt_ok=1; break
        fi
        sleep 1
    done
    check "wt: the pre-start hook keeps __worktrees/ out of git status" \
        test "$_wt_ok" = 1
else
    _defer 2
fi

# ── settle notify (pi extension) ─────────────────────────────────────────────
# The one behaviour worth keeping from the retired workstream helper, and the only one
# left: the tmux window flag. It is asserted because the wrong event fails SILENTLY —
# agent_end fires mid-task, so the `!` would lie — and so does a tmux error reaching the
# session. The desktop push half is tombstoned below, not merely absent.
section "settle notify (pi extension)"

_SN="$DOTFILES/base/pi/.pi/agent/extensions/settle-notify.ts"
check "settle-notify: the extension exists" test -f "$_SN"
check_has "settle-notify: subscribes to agent_settled (the final-idle event)" \
    'pi\.on\("agent_settled"' "$_SN"
check_not "settle-notify: never subscribes to agent_end or turn_end (both fire mid-task)" \
    'pi\.on\("agent_end"|pi\.on\("turn_end"' "$_SN"
check_has "settle-notify: skips an aborted run (Escape means the human is there)" \
    'event\.aborted' "$_SN"
check_has "settle-notify: covers a blocking prompt too" \
    'pi\.on\("ui_prompt_start"' "$_SN"
# The desktop push (osascript / WinRT toast / notify-send) and its mute and test seam were
# retired 2026-12: worktrunk's marker in `wt list` covers that view. Tombstoned so a
# second mechanism for one fact cannot creep back in.
check_not "settle-notify: the desktop push stays retired (no transport, no mute)" \
    'osascript|notify-send|powershell\.exe|PI_SETTLE_NOTIFY|SETTLE_NOTIFY_CMD' "$_SN"
check_not "settle-notify: stays deployment-agnostic in the shared core" \
    'pwt|dotfiles' "$_SN"
check_has "settle-notify: documented in the pi README" 'settle-notify' \
    "$DOTFILES/base/pi/README.md"
# The remaining surface is the tmux bar, and it must stay pi's: the flag is raised on the
# two "wants a human" events and cleared when a run starts.
check_has "settle-notify: raises @pi_waiting for the bar" \
    'FLAG = "@pi_waiting"' "$_SN"
check_has "settle-notify: clears it when a run starts (work resumed)" \
    'pi\.on\("agent_start"' "$_SN"
check_has "tmux: the bar renders the waiting flag as ASCII !" \
    'window-status-format.*@pi_waiting.*!' "$_WT_TMUX"
check_has "tmux: an ordinary window switch clears the flag" \
    "after-select-window 'set-window-option -u @pi_waiting'" "$_WT_TMUX"

# ── wt-all (cross-repo view) ─────────────────────────────────────────────────
# The cross-repo half of the retired panel, rebuilt as a READER: rows come from `wt list`
# per repo, so there is no second state store to drift. Two things it must not do — keep
# its own notion of a workstream, or spawn an agent (starting one is `creds pi -c` in the
# window it opens, which is what keeps wt out of session ids).
section "wt-all (cross-repo view)"

_WTA="$DOTFILES/base/tmux/bin/wt-all"
check "wt-all: exists in base/tmux/bin" test -f "$_WTA"
check "wt-all: is executable" test -x "$_WTA"
check_has "wt-all: reads wt's own JSON, not a second state store" \
    'wt list --format=json' "$_WTA"
check_has "wt-all: reads the same source root as repo-list (WT_SRC, then ~/src)" \
    'WT_SRC:-\$HOME/src' "$_WTA"
check_has "wt-all: refuses loudly without wt rather than showing an empty view" \
    'wt not on PATH' "$_WTA"
check_has "wt-all: the picker opens a WINDOW, not an agent" \
    'tmux new-window -c' "$_WTA"
check_not "wt-all: never spawns an agent (no session id, no pi invocation)" \
    'pi --|pi -c|--session-id' "$_WTA"
check_has "wt-all: a path with spaces survives the picker (quoted placeholder)" \
    'git -C \{5\} status' "$_WTA"

if _full && command -v wt >/dev/null 2>&1 && wt --version >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    _wta_d=$(mktemp -d)
    # One trap for both temp trees: a second `trap ... EXIT` REPLACES the first, which
    # would silently orphan the wt section's directory.
    trap 'rm -rf "${_wt_d:-}" "${_wta_d:-}"' EXIT
    mkdir -p "$_wta_d/home/.config/worktrunk"
    printf 'worktree-path = "{{ repo_path }}/__worktrees/{{ branch | sanitize }}"\n' \
        > "$_wta_d/home/.config/worktrunk/config.toml"
    for _wta_r in alpha beta; do
        git init -q -b main "$_wta_d/$_wta_r"
        printf 'x\n' > "$_wta_d/$_wta_r/f"
        git -C "$_wta_d/$_wta_r" add -A
        git -C "$_wta_d/$_wta_r" -c commit.gpgsign=false -c user.email=c@example.invalid \
            -c user.name=c commit -qm init
        ( cd "$_wta_d/$_wta_r" && HOME="$_wta_d/home" XDG_CONFIG_HOME="$_wta_d/home/.config" \
            "$_wt_bin" switch --create "$_wta_r-ws" --base @ --no-cd >/dev/null 2>&1 )
    done
    _wta_out=$(WT_SRC="$_wta_d" "$_WTA" --list 2>/dev/null)
    check "wt-all: merges a worktree from every repo under the source root" bash -c \
        'printf "%s" "$1" | grep -q "alpha-ws" && printf "%s" "$1" | grep -q "beta-ws"' _ "$_wta_out"
    check "wt-all: each row carries the worktree path, not its repo root" bash -c \
        'printf "%s" "$1" | grep -q "/alpha/__worktrees/alpha-ws"' _ "$_wta_out"
else
    _defer 2
fi

# ── pi session prune policy ──────────────────────────────────────────────────
# Sessions are KEPT, not scheduled away: the transcripts are the only source for
# session review and for the /usage dashboard, which reads this directory.
# pi-prune-sessions therefore stays a manual tool, and the tombstone below keeps
# an automatic scheduler from creeping back (one existed briefly on 2026-10-11).
section "pi session prune policy"

_PI_PRUNE_SCHED="$DOTFILES/base/fish/.config/fish/conf.d/pi-prune.fish"
check "pi-prune: no conf.d auto-prune (sessions are kept, not deleted)" \
    test ! -e "$_PI_PRUNE_SCHED"
check_has "pi-prune-sessions: documents that it is manual-only" \
    'MANUAL ONLY' "$_PI_PRUNE"

# ── git-prune-merged ─────────────────────────────────────────────────────────
# The branch-hygiene half of the manual tooling. Only `--merged` is a safe gate:
# an abandoned PR's branch shows a [gone] upstream but its commits are NOT in the
# base, so a [gone]-driven prune would throw them away. The fixture spells out all
# four cases — merged+checked-out, merged+deletable, unmerged, and unmerged with a
# gone upstream — and proves dry-run is inert and --apply removes exactly one.
# Fabricated repo ONLY: never the developer's.
section "git-prune-merged"

_GIT_PRUNE="$DOTFILES/base/fish/.config/fish/functions/git-prune-merged.fish"
check "git-prune-merged: function exists in base/fish" test -f "$_GIT_PRUNE"
check_has "git-prune-merged: candidates come from --merged" \
    'branch --merged' "$_GIT_PRUNE"
check_has "git-prune-merged: excludes branches held by worktrees" \
    'worktree list --porcelain' "$_GIT_PRUNE"
check_has "git-prune-merged: --apply uses branch -d" \
    'branch -d' "$_GIT_PRUNE"
check_not "git-prune-merged: never force-deletes (no branch -D)" \
    'branch -D' "$_GIT_PRUNE"
check_has "git-prune-merged: --fetch runs git fetch --prune" \
    'fetch --prune' "$_GIT_PRUNE"
if command -v fish >/dev/null 2>&1; then
    check "git-prune-merged: parses (fish -n)" fish -n "$_GIT_PRUNE"

    if _full; then
    _gp="$(mktemp -d)"
    _gp_repo="$_gp/repo"
    _gp_bare="$_gp/origin.git"
    git init -q -b main "$_gp_repo"
    git -C "$_gp_repo" config user.email t@t
    git -C "$_gp_repo" config user.name t
    echo base > "$_gp_repo/f"; git -C "$_gp_repo" add f
    git -C "$_gp_repo" -c commit.gpgsign=false commit -qm base
    # merged-worktree: merged into main but held by a LINKED worktree. HEAD stays
    # on main so `git branch -d` can succeed at all — it merges against HEAD, not
    # the base — which is exactly why the deletable branch must NOT be checked out.
    git -C "$_gp_repo" checkout -q -b merged-worktree
    echo w > "$_gp_repo/w"; git -C "$_gp_repo" add w
    git -C "$_gp_repo" -c commit.gpgsign=false commit -qm w
    git -C "$_gp_repo" checkout -q main
    git -C "$_gp_repo" merge -q --ff-only merged-worktree
    git -C "$_gp_repo" worktree add -q "$_gp/wt" merged-worktree
    # merged-deletable: merged into main, checked out nowhere (must be deleted)
    git -C "$_gp_repo" checkout -q -b merged-deletable
    echo d > "$_gp_repo/d"; git -C "$_gp_repo" add d
    git -C "$_gp_repo" -c commit.gpgsign=false commit -qm d
    git -C "$_gp_repo" checkout -q main
    git -C "$_gp_repo" merge -q --ff-only merged-deletable
    # unmerged: a commit absent from main (must survive the merge gate)
    git -C "$_gp_repo" checkout -q -b unmerged
    echo u > "$_gp_repo/u"; git -C "$_gp_repo" add u
    git -C "$_gp_repo" -c commit.gpgsign=false commit -qm u
    # gone-unmerged: unmerged AND its upstream was deleted — [gone] is NOT a merge
    # signal, so it must survive too.
    git init -q --bare "$_gp_bare"
    git -C "$_gp_repo" remote add origin "$_gp_bare"
    git -C "$_gp_repo" checkout -q -b gone-unmerged
    echo g > "$_gp_repo/g"; git -C "$_gp_repo" add g
    git -C "$_gp_repo" -c commit.gpgsign=false commit -qm g
    git -C "$_gp_repo" push -q -u origin gone-unmerged
    git -C "$_gp_repo" push -q origin --delete gone-unmerged
    git -C "$_gp_repo" update-ref -d refs/remotes/origin/gone-unmerged
    git -C "$_gp_repo" checkout -q main
    # Sanity: the fixture must really show [gone] and really hold a worktree, or
    # those two exclusion cases are vacuous.
    check "git-prune-merged fixture: [gone] branch is unmerged and a worktree holds one" \
        bash -c 'git -C "$1" branch -vv | grep -q "\[origin/gone-unmerged: gone\]" &&
            ! git -C "$1" branch --merged main --format="%(refname:short)" | grep -qxF gone-unmerged &&
            git -C "$1" worktree list --porcelain | grep -qxF "branch refs/heads/merged-worktree"' \
        _ "$_gp_repo"
    check "git-prune-merged: dry-run lists only the deletable merge, deletes nothing" \
        bash -c 'out=$(cd "$1" && fish -N -c "source $2; git-prune-merged" 2>&1)
            grep -qxF "  merged-deletable" <<<"$out" || exit 1
            ! grep -qxF "  main" <<<"$out" || exit 1
            ! grep -qxF "  merged-worktree" <<<"$out" || exit 1
            ! grep -qxF "  unmerged" <<<"$out" || exit 1
            ! grep -qxF "  gone-unmerged" <<<"$out" || exit 1
            git -C "$1" show-ref --verify --quiet refs/heads/merged-deletable' \
        _ "$_gp_repo" "$_GIT_PRUNE"
    check "git-prune-merged: --apply deletes exactly the deletable merge" \
        bash -c 'cd "$1" && fish -N -c "source $2; git-prune-merged --apply" >/dev/null 2>&1
            ! git -C "$1" show-ref --verify --quiet refs/heads/merged-deletable || exit 1
            git -C "$1" show-ref --verify --quiet refs/heads/merged-worktree || exit 1
            git -C "$1" show-ref --verify --quiet refs/heads/unmerged || exit 1
            git -C "$1" show-ref --verify --quiet refs/heads/gone-unmerged || exit 1
            git -C "$1" show-ref --verify --quiet refs/heads/main' \
        _ "$_gp_repo" "$_GIT_PRUNE"
    rm -rf "$_gp"
    else
        _defer 3
    fi
fi

# ── pi installation method ───────────────────────────────────────────────────
# pi is deliberately NOT mise-managed (AGENTS.md: self-updating apps with their
# own managed install own themselves).  Three facts force it: mise only
# re-resolves `latest` when `mise upgrade` runs (it sat on 0.80.10 from July
# while upstream reached 1.2.0), its install dir precedes ~/.local/bin on PATH
# and so shadows the managed entrypoint, and pi's updater classifies installs by
# path — an aqua-extracted binary is "unknown", so `pi update --self` refuses
# with "cannot self-update this installation".  The managed install
# (install.sh, PI_MANAGED_INSTALL_ROOT) is the only layout where it works.
# Host-local assertions are skipped on machines without pi (CI runners).
section "Pi installation method"

check_not "mise: pi is NOT mise-managed (managed install owns it)" \
    '^pi[[:space:]]*=' "$MISE_CFG"

check_has "bootstrap: ensure_pi defined" \
    '^ensure_pi\(\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_magpie defined" \
    '^ensure_magpie\(\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_magpie runs the upstream installer" \
    'usemagpie\.ai/install\.sh' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _ensure_third_party_apt_repos defined (tailscale, plenty)" \
    '^_ensure_third_party_apt_repos\(\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: linux wanted carries alacritty, flameshot, docker, tailscale, zapfast, flatpak, wl-copy" \
    'wanted\+=\(alacritty flameshot docker tailscale zapfast flatpak wl-copy\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _pkg_name maps wl-copy to the wl-clipboard package" \
    'wl-copy\).*wl-clipboard' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_flatpak_apps adds the flathub remote when missing" \
    'remote-add --if-not-exists --user flathub' "$DOTFILES/bootstrap.sh"

# ZapFast on native Linux: no Flathub ID and the GitHub .deb has no
# self-updater, so the official signed plenty apt repo owns install + updates.
# The key's fingerprint is pinned and verified before anything is trusted.
_ZAPFAST_APT=$(mktemp)
awk '/^_ensure_third_party_apt_repos\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_ZAPFAST_APT"

check_has "bootstrap: plenty repo key URL is pinned in the apt repo block" \
    'pkgs\.plenty\.is/apt/plenty\.gpg' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo key fingerprint is pinned" \
    'B0B95BF2B3E883399AD408210F7B5D50F63E25E8' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo key fingerprint is verified before install" \
    'show-keys --with-colons' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo gpg check gets a throwaway homedir" \
    'mkdir -m 700 "\$tmp/gnupg"' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo installs the key into /etc/apt/keyrings" \
    'install -m 0644 .* /etc/apt/keyrings/plenty\.gpg' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo writes a deb822 source with Signed-By" \
    'Signed-By: /etc/apt/keyrings/plenty\.gpg' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo skips when zapfast is installed" \
    '! command -v zapfast >/dev/null 2>&1' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo is idempotent on an existing .sources file" \
    '! -e /etc/apt/sources\.list\.d/plenty\.sources' "$_ZAPFAST_APT"
check_has "bootstrap: plenty repo failure is warn-only" \
    'warn "zapfast: plenty repo key did not verify' "$_ZAPFAST_APT"

# Behavioural, not a grep pin: the fingerprint decides whether anything is
# written. A sed copy redirects /etc and /usr/share/keyrings into a throwaway
# root, PATH keeps only the few commands the function invokes (so `command -v
# zapfast` is false even on a host that has ZapFast installed), and curl, gpg
# and sudo are shell stubs. The wrong-key case must write nothing; the
# right-key case writes the key and the deb822 source.
_ZAPFAST_APT_D=$(mktemp -d)
sed "s#/etc/#$_ZAPFAST_APT_D/root/etc/#g; s#/usr/share/keyrings/#$_ZAPFAST_APT_D/root/usr/share/keyrings/#g" \
    "$_ZAPFAST_APT" > "$_ZAPFAST_APT_D/fn.sh"
rm -f "$_ZAPFAST_APT"
mkdir -p "$_ZAPFAST_APT_D/bin"
for _tool in mktemp mkdir rm sed cp cat dirname grep; do
    ln -s "$(command -v "$_tool")" "$_ZAPFAST_APT_D/bin/$_tool"
done
check_full "bootstrap: plenty repo installs only after its key fingerprint verifies" bash -c '
    fn="$1"; ROOT="$2"
    PATH="$3"
    export PATH
    _warns=""
    log() { :; }
    warn() { _warns+="$*"; }
    rm() { command rm "$@"; }
    gpg() {
        printf "pub:-:255:22:0000000000000000:0:0:0:-\nfpr:::::::::%s:\n" "$FAKE_FP"
    }
    curl() {
        out=""; prev=""
        for a in "$@"; do
            [ "$prev" = "-o" ] && out="$a"
            prev="$a"
        done
        if [ -n "$out" ]; then printf "dummy-key\n" > "$out"; else printf "dummy-key\n"; fi
    }
    sudo() {
        case "$1" in
            install)
                if [ "$2" = "-d" ]; then mkdir -p "$5"
                else mkdir -p "$(dirname "$5")"; cp "$4" "$5"; fi ;;
            tee) mkdir -p "$(dirname "$2")"; cat > "$2" ;;
            rm) : ;;
        esac
    }
    . "$fn"
    FAKE_FP=0000000000000000000000000000000000000000
    _ensure_third_party_apt_repos
    [ ! -e "$ROOT/etc/apt/keyrings/plenty.gpg" ] || exit 1
    [ ! -e "$ROOT/etc/apt/sources.list.d/plenty.sources" ] || exit 2
    case "$_warns" in
        *"plenty repo key did not verify"*) ;;
        *) echo "missing warn: $_warns"; exit 3 ;;
    esac
    FAKE_FP=B0B95BF2B3E883399AD408210F7B5D50F63E25E8
    _ensure_third_party_apt_repos
    [ -f "$ROOT/etc/apt/keyrings/plenty.gpg" ] || exit 4
    grep -qx "Types: deb" "$ROOT/etc/apt/sources.list.d/plenty.sources" || exit 5
    grep -qx "URIs: https://pkgs.plenty.is/apt" "$ROOT/etc/apt/sources.list.d/plenty.sources" || exit 6
    grep -qx "Suites: stable" "$ROOT/etc/apt/sources.list.d/plenty.sources" || exit 7
    grep -q "^Signed-By: .*plenty.gpg$" "$ROOT/etc/apt/sources.list.d/plenty.sources" || exit 8
' _ "$_ZAPFAST_APT_D/fn.sh" "$_ZAPFAST_APT_D/root" "$_ZAPFAST_APT_D/bin"
rm -rf "$_ZAPFAST_APT_D"

check_has "bootstrap: ensure_flatpak_apps defined (flathub on native Linux)" \
    '^ensure_flatpak_apps\(\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: flatpak apps come from os/linux/flatpak.txt" \
    'os/linux/flatpak\.txt' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: flatpak apps install by ID from flathub" \
    'flatpak install -y flathub "\$id"' "$DOTFILES/bootstrap.sh"

# Behavioural, not a grep pin: the loop reads os/linux/flatpak.txt, skips
# comments/blanks and installed IDs, and installs the rest in list order.
# bootstrap.sh runs main on source, so the function is extracted; fake flatpak
# logs calls, and HOME is a throwaway dir so the VSCodium link stays sandboxed.
_FLATPAK_FN=$(mktemp)
awk '/^ensure_flatpak_apps\(\)/,/^}$/' "$DOTFILES/bootstrap.sh" > "$_FLATPAK_FN"
_FLATPAK_HOME=$(mktemp -d)
check_full "bootstrap: ensure_flatpak_apps installs missing IDs and manages the flathub remote" bash -c '
    fn="$1"; DOTFILES="$2"; HOME="$3"
    log() { :; }; warn() { :; }
    platform=linux
    _calls=""; _remote_add=""; _remote_out="flathub"
    flatpak() {
        case "$1 $2" in
            "list --app") printf "com.brave.Browser\n" ;;
            "install -y") _calls+="$4 " ;;
            remotes*) printf "%s" "$_remote_out" ;;
            remote-add*) _remote_add+="$* " ;;
        esac
    }
    . "$fn"
    ensure_flatpak_apps
    case "$_calls" in
        "com.bitwarden.desktop com.vscodium.codium md.obsidian.Obsidian org.telegram.desktop ") ;;
        *) echo "installed wrong set: [$_calls]"; exit 1 ;;
    esac
    if [ -n "$_remote_add" ]; then echo "added remote although flathub was present: [$_remote_add]"; exit 1; fi
    _calls=""; _remote_add=""; _remote_out=""
    ensure_flatpak_apps
    case "$_remote_add" in
        "remote-add --if-not-exists --user flathub https://flathub.org/repo/flathub.flatpakrepo ") ;;
        *) echo "did not add flathub remote: [$_remote_add]"; exit 1 ;;
    esac
' _ "$_FLATPAK_FN" "$DOTFILES" "$_FLATPAK_HOME"
rm -rf "$_FLATPAK_FN" "$_FLATPAK_HOME"

check_has "bootstrap: graphviz and wireguard-tools wanted by command (dot/wg)" \
    'wanted=\(stow git-crypt fish tig dot pstree mosh wg' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: apt:docker maps to the docker.io package" \
    'apt:docker).*docker\.io' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_pi runs the pi managed installer" \
    'pi\.dev/install\.sh' "$DOTFILES/bootstrap.sh"

check "bootstrap: ensure_pi is called after ensure_mise (mise node provides npm)" \
    bash -c "grep -A1 -- 'ensure_mise\$' '$DOTFILES/bootstrap.sh' | grep -q 'ensure_pi'"

# The shim and install-dir handling moved into the shared helper when the two
# ensure_* functions were merged, so these assert the generic form; the per-tool
# wiring is asserted by the delegation guards in the upgrade-routine section.
check_has "bootstrap: _ensure_self_managed drops the stale mise shim" \
    'mise/shims/\$name' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: _ensure_self_managed prunes the stale mise install dir" \
    'mise/installs/\$name' "$DOTFILES/bootstrap.sh"

if command -v pi >/dev/null 2>&1; then
    check "pi: resolves to the managed entrypoint, not a mise install or shim" \
        bash -c 'case "$(command -v pi)" in "$HOME/.local/share/mise/"*) exit 1;; *) exit 0;; esac'

    check "pi: no stale mise install directory" \
        test ! -d "$HOME/.local/share/mise/installs/pi"

    # mise leaves the shim behind after `mise uninstall pi`; ensure_pi removes
    # it.  While present it keeps mise first on PATH for pi and breaks
    # install.sh's first-on-PATH check.  -L as well as -e: a dangling shim
    # (mise binary gone) is still stale state, and -e would follow the link.
    check "pi: no stale mise shim (dangling links count)" \
        bash -c 'p="$HOME/.local/share/mise/shims/pi"; [[ ! -e "$p" && ! -L "$p" ]]'

    check "pi: managed install marker present" \
        test -f "$HOME/.pi/agent/install/managed-install.json"

    check "pi: launcher exports PI_MANAGED_INSTALL_ROOT (self-update path)" \
        grep -q 'PI_MANAGED_INSTALL_ROOT' "$HOME/.pi/agent/bin/pi"

    # A live settings file whose default provider is magpie needs a magpie binary
    # on PATH; without it every new pi session fails at its first request. Host-level
    # only (CI has no ~/.pi), and skipped when the live file routes elsewhere.
    if [ -f "$HOME/.pi/agent/settings.json" ]; then
        check "pi: live defaultProvider magpie has a magpie binary on PATH" \
            python3 -c '
import json, shutil, sys
s = json.load(open(sys.argv[1]))
if s.get("defaultProvider") == "magpie" and not shutil.which("magpie"):
    sys.exit("live settings default to magpie but no magpie is on PATH (pi sessions will fail)")
' "$HOME/.pi/agent/settings.json"
    fi
else
    _skip "pi: managed install (PATH resolution, marker, launcher)" \
        "pi not installed on this machine"
fi

# ── pi-use: variant switcher between upstream pi and pi-bolt ────────────────
# Both variants share ~/.pi/agent; pi-use owns only the ~/.local/bin/pi symlink
# plus a state file, so a flip changes which binary runs, nothing else.  Checks
# split the way pi's own do: repo-level always, host-level only where the thing
# is installed (CI runners have neither).
_PI_USE="$DOTFILES/base/pi/.local/bin/pi-use"
_PI_PIG="$DOTFILES/base/pi/.local/bin/pi-pig"
check "pi-use: exists in the pi stow package" test -f "$_PI_USE"
check "pi-use: is executable" test -x "$_PI_USE"
check_not "mise: pi-bolt is NOT mise-managed (its own installer + pi-use own it)" \
    '^pi-bolt[[:space:]]*=' "$MISE_CFG"

# pi-bolt is the DEFAULT `pi` binary and shares ~/.pi/agent, so it needs no
# provisioning of its own — only its install and the variant convergence, both
# asserted. Bootstrap must never move its version (that is agents-update's
# deliberate, eval-paired act), and must never fight a recorded choice.
check "bootstrap: ensure_bolt defined" \
    grep -q '^ensure_bolt()' "$DOTFILES/bootstrap.sh"
check "bootstrap: ensure_variant_default defined" \
    grep -q '^ensure_variant_default()' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: pi-bolt install is non-interactive (PIBOLT_YES)" \
    'PIBOLT_YES=1' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: the variant default is converged after ensure_pi" \
    '^[[:space:]]*ensure_variant_default$' "$DOTFILES/bootstrap.sh"
# Installing bolt AFTER the flip would leave the host on upstream until the next
# run, and flipping before it exists makes pi-use bolt fail.
check_has "bootstrap: pi-bolt is installed after ensure_pi, before the flip" \
    '^[[:space:]]*ensure_bolt$' "$DOTFILES/bootstrap.sh"
# The fork-default's one long-term risk is silent drift from upstream pi; the
# status line must keep saying where bolt sits, so the mechanism is asserted.
check_has "pi-use: status reports bolt's pi alignment against upstream" \
    "aligned: pi" "$_PI_USE"
check_has "bootstrap: a recorded variant choice is recognised by link shape" \
    '_pi_use_link_matches' "$DOTFILES/bootstrap.sh"
check_has "pi-use: accepts the installer layout (release tree beside the binary)" \
    'examples/extensions/subagent' "$_PI_USE"
check_has "pi-use: bolt flip names the non-interactive installer" \
    'PIBOLT_YES=1' "$_PI_USE"
# The OTHER Go rewrite that ships a binary called `pig` is tombstoned, not
# provisioned. Its name is assembled here on purpose: the repo-wide scan two
# checks down looks for the JOINED name, so an unsplit mention in this file would
# make check.sh its own allowlist entry and the scan would prove nothing.
# (Naming rule: docs/AGENT-SAFETY.md §7. "pig" here means MichaelKinsy/PiG.)
_ZORO_IMPOSTOR='Zoro''Space'
check_not "pig: never provisioned (no mise entry names the other Go rewrite)" \
    "${_ZORO_IMPOSTOR}/pig" "$MISE_CFG"
check_not "pig: bootstrap never installs the other Go rewrite" \
    "${_ZORO_IMPOSTOR}/pig" "$DOTFILES/bootstrap.sh"
# Repo-wide, so a NEW file cannot start depending on it: every mention has to sit
# in one of the files that must name it — the naming rule (spec + gotchas), the
# README section that tells a reader which project is meant, and the one refusal that
# quotes the discriminator. Anywhere else is a review event. TODO.md left this list
# when its WSL-migration item went; re-add it rather than a new file if it names it again.
check_has "naming: the spec carries the naming rule (impostor named once, by name)" \
    "$_ZORO_IMPOSTOR" "$DOTFILES/docs/AGENT-SAFETY.md"
check_has "naming: gotchas carry the one-command discriminator" \
    "$_ZORO_IMPOSTOR" "$DOTFILES/docs/GOTCHAS.md"
_ZORO_ALLOW="base/pi/README.md base/pi/.local/bin/pi-use docs/AGENT-SAFETY.md docs/GOTCHAS.md"
_zoro_hits=$(git -C "$DOTFILES" grep -l -- "$_ZORO_IMPOSTOR" 2>/dev/null || true)
_zoro_extra=$(printf '%s\n' "$_zoro_hits" | grep -vxF "$(printf '%s\n' $_ZORO_ALLOW)" || true)
[[ -n "$_zoro_extra" ]] && printf '      %s\n' "$_zoro_extra"
check "pig: every mention of the impostor is inside the allowlist" \
    test -z "$_zoro_extra"
check_has "bootstrap: ensure_pi honours a deliberate pi-bolt flip" \
    'pi-variant' "$DOTFILES/bootstrap.sh"

# pig links the pi-pig LAUNCHER (a same-dir name, shipped in the same stow package),
# because shared mode has to be set at exec: PIG_USE_PI_DIRS=1 is what makes PiG read
# ~/.pi/agent, and a fish-only export left cron, launchd and the Paseo daemon running
# it unshared. The binary requirements (identity, resolution) still gate the flip; the
# target changed. The launcher's own behaviour is asserted below.
check_has "pi-use: pig links the launcher, not the binary" \
    'flip_link "\$pig_target"' "$_PI_USE"
check_has "pi-use: the pig launcher must exist before the flip (no half-wired host)" \
    'bin_dir/\$pig_target' "$_PI_USE"
check_has "pi-use: the link is swapped by rename, so it is never absent mid-flip" \
    'mv -f "\$link_tmp"' "$_PI_USE"
check_has "pi-use: recognises an absolute pig link target as the pig variant" \
    'is_pig_target' "$_PI_USE"

if command -v pi-use >/dev/null 2>&1; then
    check "pi-use: stowed live at ~/.local/bin/pi-use" \
        bash -c '[[ "$(readlink -f "$HOME/.local/bin/pi-use")" == "$1" ]]' _ "$_PI_USE"

    # Behavioural, on a fake binary — PiG's preconditions ARE the contract. The flip
    # must link the launcher (a same-dir name, so it works from any PATH), leave the
    # link runnable, record the choice, and read back as pig. `env -u` matters: shared
    # mode is no longer the caller's job, so the flip must succeed with the variable
    # unset — that is the launchd/cron case this launcher exists for. $0 is the script
    # path, passed by check().
    check_full "pi-use: pig flip links the launcher with PIG_USE_PI_DIRS unset" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/.local/bin" "$tmp/.pi/agent/bin" "$tmp/toolbin"
        printf "#!/bin/sh\nexit 0\n" >"$tmp/.pi/agent/bin/pi"
        printf "#!/bin/sh\necho 0.7.0+1.5.0\n" >"$tmp/toolbin/pig"
        printf "#!/bin/sh\nexport PIG_USE_PI_DIRS\n" >"$tmp/.local/bin/pi-pig"
        chmod +x "$tmp/.pi/agent/bin/pi" "$tmp/toolbin/pig" "$tmp/.local/bin/pi-pig"
        ln -s ../../.pi/agent/bin/pi "$tmp/.local/bin/pi"
        HOME="$tmp" PATH="$tmp/toolbin:$PATH" env -u PIG_USE_PI_DIRS "$0" pig >/dev/null 2>&1 || exit 1
        [ "$(readlink "$tmp/.local/bin/pi")" = "pi-pig" ] || exit 2
        [ -x "$tmp/.local/bin/pi" ] || exit 3
        [ "$(cat "$tmp/.pi/agent/pi-variant" 2>/dev/null)" = pig ] || exit 4
        [ "$(HOME="$tmp" PATH="$tmp/toolbin:$PATH" "$0" current)" = pig ] || exit 5
    ' "$_PI_USE"

    # A mise shim is not a symlink to the tool: it is the mise binary in disguise, so
    # resolving one yields `mise` and the version probe reads mise's own --version.
    # That is a CORRECT refusal wearing a broken-install costume — it once made a
    # working host look like "pi-use pig did not work". mise knows the real path, so
    # ask it before falling back to resolution.
    check_full "pi-use: pig flip asks mise for the real binary (a shim is not the tool)" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/.local/bin" "$tmp/.pi/agent/bin" "$tmp/real/0.7.0/bin" "$tmp/shim" "$tmp/bin"
        printf "#!/bin/sh\nexit 0\n" >"$tmp/.pi/agent/bin/pi"
        printf "#!/bin/sh\necho 0.7.0+1.5.0\n" >"$tmp/real/0.7.0/bin/pig"
        printf "#!/bin/sh\necho 2026.10.14 macos-arm64\n" >"$tmp/shim/pig"
        chmod +x "$tmp/.pi/agent/bin/pi" "$tmp/real/0.7.0/bin/pig" "$tmp/shim/pig"
        ln -s ../../.pi/agent/bin/pi "$tmp/.local/bin/pi"
        # mise answers `which pig` with the install path, exactly as the real one does.
        printf "#!/bin/sh\necho \"$tmp/real/0.7.0/bin/pig\"\n" >"$tmp/bin/mise"
        chmod +x "$tmp/bin/mise"
        printf "#!/bin/sh\nexport PIG_USE_PI_DIRS\n" >"$tmp/.local/bin/pi-pig"; chmod +x "$tmp/.local/bin/pi-pig"
        out=$(HOME="$tmp" PATH="$tmp/bin:$tmp/shim:$PATH" "$0" pig 2>&1) || exit 2
        [ "$(readlink "$tmp/.local/bin/pi")" = "pi-pig" ] || exit 3
        printf "%s" "$out" | grep -q "0.7.0+1.5.0" || exit 4
    ' "$_PI_USE"

    # The launcher is a product, not a fixture, so it is tested directly: a caller with
    # the variable unset (launchd, cron, the Paseo daemon) and a caller that sets it to
    # something else both have to reach PiG with the exact value 1. That is the whole
    # reason pi-pig exists, so it is asserted rather than described. `mise` is faked so
    # the test never depends on the host's install.
    check_full "pi-pig: exports PIG_USE_PI_DIRS=1 whatever the caller env says" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/bin"
        cat >"$tmp/bin/pig" <<"EOS"
#!/bin/sh
[ "$1" = version ] && { echo "pig: 0.9.0"; echo "upstream pi: 1.7.0"; exit 0; }
printf %s "${PIG_USE_PI_DIRS:-unset}"
EOS
        printf "#!/bin/sh\necho \"$tmp/bin/pig\"\n" >"$tmp/bin/mise"
        chmod +x "$tmp/bin/pig" "$tmp/bin/mise"
        [ "$(env -u PIG_USE_PI_DIRS PATH="$tmp/bin:/usr/bin:/bin" "$0")" = 1 ] || exit 2
        [ "$(PIG_USE_PI_DIRS=0 PATH="$tmp/bin:/usr/bin:/bin" "$0")" = 1 ] || exit 3
        [ "$(PIG_USE_PI_DIRS=true PATH="$tmp/bin:/usr/bin:/bin" "$0")" = 1 ] || exit 4
    ' "$_PI_PIG"

    # PiG comes from mise, never from PATH: a `pig` earlier on PATH can be the OTHER Go
    # rewrite, which has no extension system, so running it would drop the safety stack
    # silently. mise is asked first even when a pig is right there.
    check_full "pi-pig: takes the binary from mise, not from a pig earlier on PATH" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/bin"
        printf "#!/bin/sh\necho from-pig-on-path\n" >"$tmp/bin/pig"
        printf "#!/bin/sh\ncase \" \$* \" in *\" version \"*) printf \"pig: 0.9.0\\nupstream pi: 1.7.0\\n\";; *) echo from-mise;; esac\n" >"$tmp/bin/realpig"
        printf "#!/bin/sh\necho \"$tmp/bin/realpig\"\n" >"$tmp/bin/mise"
        chmod +x "$tmp/bin/pig" "$tmp/bin/realpig" "$tmp/bin/mise"
        [ "$(PATH="$tmp/bin:/usr/bin:/bin" "$0")" = from-mise ] || exit 2
    ' "$_PI_PIG"

    # Resolution happens at every exec now, so the flip and the launcher must ask mise the
    # SAME question: a project-local mise.toml could otherwise get a cwd-relative answer
    # while `pi` later runs the $HOME one, validating one binary and executing another.
    # The fake mise answers differently on purpose; the impostor half has no PiG identity,
    # so a flip that asks the wrong question is refused outright (exit 2).
    check_full "pi-use: the pig flip asks mise the same question the launcher does" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/.local/bin" "$tmp/.pi/agent/bin" "$tmp/bin"
        printf "#!/bin/sh\nexport PIG_USE_PI_DIRS\n" >"$tmp/.local/bin/pi-pig"; chmod +x "$tmp/.local/bin/pi-pig"
        printf "#!/bin/sh\nexit 0\n" >"$tmp/.pi/agent/bin/pi"
        printf "#!/bin/sh\necho 1.5.0\n" >"$tmp/bin/impig"
        printf "#!/bin/sh\ncase \" \$* \" in *\" version \"*) printf \"pig: 0.9.0\\nupstream pi: 1.7.0\\n\";; *) echo 1.7.0;; esac\n" >"$tmp/bin/realpig"
        chmod +x "$tmp/.pi/agent/bin/pi" "$tmp/bin/impig" "$tmp/bin/realpig"
        cat >"$tmp/bin/mise" <<EOS
#!/bin/sh
if [ "\$1" = -C ]; then echo "$tmp/bin/realpig"; else echo "$tmp/bin/impig"; fi
EOS
        chmod +x "$tmp/bin/mise"
        out=$(HOME="$tmp" PATH="$tmp/bin:/usr/bin:/bin" "$0" pig 2>&1) || exit 2
        printf "%s" "$out" | grep -q "0.9.0" || exit 3
        [ "$(readlink "$tmp/.local/bin/pi")" = "pi-pig" ] || exit 4
    ' "$_PI_USE"

    # No mise on PATH is the launchd/cron path: the shim fallback has to work, and has
    # to refuse a stale or untrusted shim (mise's own message would be the only error
    # otherwise, and nothing would say which pin failed). Both halves in one fixture.
    check_full "pi-pig: the no-mise fallback runs a real PiG and refuses a stale shim" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/.local/share/mise/shims"
        cat >"$tmp/.local/share/mise/shims/pig" <<"EOS"
#!/bin/sh
[ "$1" = version ] && { echo "pig: 0.9.0"; echo "upstream pi: 1.7.0"; exit 0; }
printf %s "${PIG_USE_PI_DIRS:-unset}"
EOS
        chmod +x "$tmp/.local/share/mise/shims/pig"
        [ "$(env -u PIG_USE_PI_DIRS HOME="$tmp" PATH=/usr/bin:/bin "$0")" = 1 ] || exit 2
        printf "#!/bin/sh\necho \"config files are not trusted\"\n" >"$tmp/.local/share/mise/shims/pig"
        out=$(HOME="$tmp" PATH=/usr/bin:/bin "$0" 2>&1) && exit 3
        printf "%s" "$out" | grep -q "not a usable PiG" || exit 4
    ' "$_PI_PIG"

    # Identity is what a bin dir cannot fake. Until 0.8 the banner discriminated
    # (<pig>+<pi> vs the impostor's bare 1.5.0); 0.9 prints a bare version too, so
    # the fixture below answers no `version` line either — both shapes must be
    # refused. Flipping the impostor in drops the secret-path guard and the rest of
    # the extension stack silently, so the refusal must name it.
    check_full "pi-use: pig flip refuses a binary with no PiG identity (names the impostor, nothing changed)" bash -c '
        tmp=$(mktemp -d); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/.local/bin" "$tmp/.pi/agent/bin" "$tmp/toolbin"
        printf "#!/bin/sh\nexit 0\n" >"$tmp/.pi/agent/bin/pi"
        printf "#!/bin/sh\necho 1.5.0\n" >"$tmp/toolbin/pig"
        chmod +x "$tmp/.pi/agent/bin/pi" "$tmp/toolbin/pig"
        ln -s ../../.pi/agent/bin/pi "$tmp/.local/bin/pi"
        out=$(HOME="$tmp" PATH="$tmp/toolbin:$PATH" PIG_USE_PI_DIRS=1 "$0" pig 2>&1) && exit 1
        printf "%s" "$out" | grep -q "Zoro""Space" || exit 2
        [ "$(readlink "$tmp/.local/bin/pi")" = "../../.pi/agent/bin/pi" ] || exit 3
        [ ! -e "$tmp/.pi/agent/pi-variant" ] || exit 4
    ' "$_PI_USE"

    # The accept side, which the refusal fixture above cannot cover: PiG 0.9 prints
    # a bare --version, so a binary is admitted on its `version` surface alone. If
    # upstream ever renames that line, every real PiG gets refused — the suite must
    # go red for that, not stay green on the refusal path only.
    check_full "pi-use: pig flip accepts a bare --version that answers PiG's version surface" bash -c '
        tmp=$(cd "$(mktemp -d)" && pwd -P); trap "rm -rf \"$tmp\"" EXIT
        mkdir -p "$tmp/.local/bin" "$tmp/.pi/agent/bin" "$tmp/toolbin"
        printf "#!/bin/sh\nexit 0\n" >"$tmp/.pi/agent/bin/pi"
        printf "#!/bin/sh\ncase \$1 in version) printf \"pig: 0.9.0\\nupstream pi: 1.7.0\\n\";; *) echo 1.7.0;; esac\n" >"$tmp/toolbin/pig"
        chmod +x "$tmp/.pi/agent/bin/pi" "$tmp/toolbin/pig"
        printf "#!/bin/sh\nexport PIG_USE_PI_DIRS\n" >"$tmp/.local/bin/pi-pig"; chmod +x "$tmp/.local/bin/pi-pig"
        ln -s ../../.pi/agent/bin/pi "$tmp/.local/bin/pi"
        HOME="$tmp" PATH="$tmp/toolbin:$PATH" "$0" pig >/dev/null 2>&1 || exit 1
        [ "$(readlink "$tmp/.local/bin/pi")" = "pi-pig" ] || exit 2
        [ "$(cat "$tmp/.pi/agent/pi-variant" 2>/dev/null)" = pig ] || exit 3
    ' "$_PI_USE"

    check "pi-use: no drift between the recorded variant and the pi symlink" \
        pi-use status

    if [ "$(cat "${HOME}/.pi/agent/pi-variant" 2>/dev/null)" = pig ]; then
        # Host-level, because every assertion above reads the repo's copy. A pig host
        # whose live entry is the old binary link runs unshared from launchd and cron,
        # and `pi-use status` would be the only place that said so.
        check "pig: the live entry is the pi-pig launcher, not the binary" \
            bash -c '[ "$(readlink "$HOME/.local/bin/pi")" = pi-pig ]'
        check "pig: the live launcher exports PIG_USE_PI_DIRS=1 (stowed copy)" \
            bash -c 'grep -qx "export PIG_USE_PI_DIRS" "$HOME/.local/bin/pi-pig"'
    fi

    # Under an active pi-bolt default, the pieces that make the flip real are not
    # optional: a half-wired host must fail here, not at pi's first start.
    if [ "$(cat "${HOME}/.pi/agent/pi-variant" 2>/dev/null)" = bolt ]; then
        check "bolt: the pi link is a runnable pi-bolt" \
            bash -c '[[ -x "$(readlink -f "$HOME/.local/bin/pi")" ]]'
        check "bolt: upstream pi stays installed as the rollback path" \
            test -f "$HOME/.pi/agent/install/managed-install.json"
        check "bolt: the release tree ships version-matched subagent examples" \
            bash -c '[[ -f "$(dirname "$(readlink -f "$HOME/.local/bin/pi-bolt")")/examples/extensions/subagent/index.ts" ]]'
        check "bolt: the extension stack still loads (shared ~/.pi/agent)" \
            test -f "$HOME/.pi/agent/settings.json"
        check "bolt: status reports its pi alignment (drift visibility)" \
            bash -c 'pi-use status | grep -q "^aligned: pi"'
    fi

    # The gate moved from the flip to the launcher: that is the whole point of pi-pig,
    # and a regression here (the export silently dropped, or written without `export`)
    # would restore the fish-only behaviour with every other assertion still green.
    check_has "pi-pig: sets PIG_USE_PI_DIRS=1 (the exact enabling value)" \
        '^PIG_USE_PI_DIRS=1$' "$_PI_PIG"
    check_has "pi-pig: exports it, not a shell-local assignment" \
        '^export PIG_USE_PI_DIRS$' "$_PI_PIG"
    check "pi-pig: exists in the pi stow package and is executable" test -x "$_PI_PIG"
    check_full "pi-pig: shellcheck clean as POSIX sh" shellcheck -S warning -s sh "$_PI_PIG"
    check_has "pi-pig: resolves through mise pinned to HOME, not the current directory" \
        'mise -C "\$HOME" which pig' "$_PI_PIG"

    # Host probe for the binary itself: the two facts every assertion above assumes.
    # PiG 0.9's --version is a bare pi version, the impostor's shape, so identity is
    # read from `pig version` (its upstream-pi pin) instead of the banner; and
    # `~/.pig/agent` means some session ran unshared — both are the failure this
    # whole section guards.
    if command -v pig >/dev/null 2>&1; then
        check "pig: PIG_VERSION_FORMAT=pi prints a bare pi version (base pin readable)" \
            bash -c 'env PIG_VERSION_FORMAT=pi pig --version 2>/dev/null | grep -qE "^[0-9]+\.[0-9]+\.[0-9]+$"'
        check "pig: its own version surface names the upstream pi pin (this is PiG)" \
            bash -c 'env -u PIG_VERSION_FORMAT pig version 2>/dev/null | grep -qE "^upstream pi: [0-9]+\.[0-9]+\.[0-9]+"'
        check "pig: no unshared state dir (~/.pig/agent means shared mode never ran)" \
            test ! -e "$HOME/.pig/agent"
        # The export is the shell's half of shared mode, so it is read through a real
        # login shell rather than by grepping the file the fish section already pins.
        if [ -e "$HOME/.config/fish/conf.d/pig.fish" ]; then
            check "pig: a login fish exports PIG_USE_PI_DIRS=1 (shared mode is live)" \
                bash -c 'env -i HOME="$HOME" PATH="$PATH" TERM=dumb fish -l -c "test \"\$PIG_USE_PI_DIRS\" = 1"'
        else
            _skip "pig: a login fish exports PIG_USE_PI_DIRS=1 (shared mode is live)" \
                "conf.d/pig.fish is not stowed yet (stow --no-folding -d base -t ~ fish)"
        fi
    else
        _skip "pig: shared-mode host probes (version shapes, no ~/.pig/agent, shell export)" \
            "pig is not installed on this host (mise install; the pin is github:MichaelKinsy/PiG)"
    fi

    if [ -e "$HOME/.local/bin/pi-bolt" ]; then
        # Three supported shapes: the curl installer's release tree (which is what
        # `pi update --self` rewrites in place and what ships version-matched
        # examples), npm's launcher, which needs its sibling install.sh, and a
        # `.start` wrapper script that execs the release tree beside itself.
        check "pi-bolt: recognised install shape (release tree, npm launcher or .start wrapper)" \
            bash -c 'r=$(readlink -f "$HOME/.local/bin/pi-bolt"); [[ -x "$r" ]] && [[ -f "${r%/*}/../install.sh" || -f "${r%/*}/examples/extensions/subagent/index.ts" || -f "${r%.start}/examples/extensions/subagent/index.ts" ]]'
    fi
fi

# ── pi trust: the deliberate entries, in the ONE store every variant reads ──
# A trust store is a flat {"/abs/path": true|false}; resolution walks UP from
# the cwd to the nearest key, so a PREFIX key covers every repo beneath it —
# present and future — which is why the checkout roots are stored as roots and
# never enumerated per project. There is exactly ONE store: under
# PIG_USE_PI_DIRS=1 PiG reads ~/.pi/agent/trust.json, the same file pi and pi-bolt
# read, so a second store would only describe the unshared mode `pi-use` refuses to
# flip into. Assert on it when it exists — CI and a fresh host have none.
_PI_TRUST_ENTRIES="personal lelapa"   # prefix roots only — see README → Project trust
_PI_TRUST_STORE="$HOME/.pi/agent/trust.json"
if [ -e "$_PI_TRUST_STORE" ]; then
    check "pi trust: the shared store trusts the source roots (pi|pi-bolt|PiG)" \
        python3 -c '
import json, os, sys
store, home, entries = sys.argv[1], sys.argv[2], sys.argv[3].split()
want = {os.path.realpath(os.path.join(home, "src", e)) for e in entries}
# Keys are compared RAW on purpose: PiG and pi match a CANONICALISED cwd against
# the stored key, so a non-canonical key (e.g. written through a symlinked $HOME)
# trusts nothing — realpath-ing the keys here would hide exactly that drift.
with open(store) as fh:
    have = {k for k, v in json.load(fh).items() if v is True}
sys.exit(0 if want <= have else 1)
' "$_PI_TRUST_STORE" "$HOME" "$_PI_TRUST_ENTRIES"
else
    _skip "pi trust: the shared store trusts the source roots (pi|pi-bolt|PiG)" \
        "no ~/.pi/agent/trust.json (fresh host / pi state not initialised)"
fi

# ── Claude Code installation method ──────────────────────────────────────────
# Same ownership rule as pi, for the same reasons (AGENTS.md): claude is NOT
# mise-managed.  A mise/aqua copy (2.1.294) shadowed the native install (2.1.193)
# and could never self-update — Claude Code's updater only touches the native
# layout under ~/.local/share/claude/versions.  ensure_claude() runs the upstream
# installer (checksum-verified) and keeps an existing install on latest via
# `claude update`.  Host-local assertions are skipped on machines without claude
# (CI runners).
section "Claude Code installation method"

check_not "mise: claude is NOT mise-managed (native install owns it)" \
    '^claude[[:space:]]*=' "$MISE_CFG"

check_has "bootstrap: ensure_claude defined" \
    '^ensure_claude\(\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_claude runs the native installer" \
    'claude\.ai/install\.sh' "$DOTFILES/bootstrap.sh"

check "bootstrap: ensure_claude is called after ensure_mise (curl + jq available)" \
    bash -c "grep -A2 -- 'ensure_mise\$' '$DOTFILES/bootstrap.sh' | grep -q 'ensure_claude'"

if command -v claude >/dev/null 2>&1; then
    check "claude: resolves to the native install, not a mise copy" \
        bash -c 'case "$(command -v claude)" in "$HOME/.local/share/mise/"*) exit 1;; *) exit 0;; esac'

    check "claude: no stale mise install directory" \
        test ! -d "$HOME/.local/share/mise/installs/claude"

    # Symmetric with ensure_claude's -L || -e guard: a dangling shim is stale too.
    check "claude: no stale mise shim (dangling links count)" \
        bash -c 'p="$HOME/.local/share/mise/shims/claude"; [[ ! -e "$p" && ! -L "$p" ]]'

    # The native layout is what the updater keys off, so assert it directly
    # rather than trusting the version string.
    check "claude: resolves inside the native versions tree" \
        bash -c 'case "$(realpath "$(command -v claude)")" in "$HOME/.local/share/claude/"*) exit 0;; *) exit 1;; esac'
else
    _skip "claude: native install (PATH resolution, layout, shim, mise leftovers)" \
        "claude not installed on this machine"
fi

# ── Paseo ──────────────────────────────────────────────────────────────────
# macOS: Paseo Desktop bundles its own daemon and CLI (self-updating), so the
# repo owns only the host daemon config (hosts/mbpm3) plus desktop settings
# (os/macos). Linux/WSL: the CLI/daemon comes from mise (npm:@getpaseo/cli,
# linux); the shared systemd --user unit is stowed from os/linux/paseo, WSL's
# loopback daemon config from os/wsl/paseo, x13yg2's from hosts/x13yg2/paseo, and
# desktop settings from os/linux/paseo-desktop (Windows copy pushed by
# os/wsl/up.sh). The daemon reads its
# intent from config.json (listen, hostnames, providers, profiles) and writes
# back only on explicit edits (`paseo daemon config set` / app Settings panes).
section "Paseo (daemon config + desktop settings)"

# Shared daemon-config assertions, run once per host/platform config. macOS
# keeps daemon.listen on the host's Tailscale name (hosts/mbpm3); WSL listens
# on 127.0.0.1:6768 for the Windows desktop app's localhost connection.
_check_paseo_common() {
    local label="$1" cfg="$2" launcher="$3"
    check "$label daemon config is valid JSON" \
        python3 -m json.tool "$cfg"

    # The agent profile picks the harness and thinking effort, not the model: pi's
    # template owns model intent (docs/STACK.md), and the bundled schema marks
    # agentProfiles[].model optional (app.asar, measured 2026-12).
    # The profile carries no model so pi's template default applies at launch. Per-session
    # model and thinking overrides from the Paseo app (phone included, `update_agent`
    # settings) are runtime state and stay allowed — the ban is on the profile default.
    check "$label agentProfiles carry no model field (pi template owns model intent)" \
        python3 -c '
import json, sys
profiles = (json.load(open(sys.argv[1])).get("daemon") or {}).get("agentProfiles") or []
if not profiles:
    sys.exit("no daemon.agentProfiles entries")
bad = [p.get("id") for p in profiles if "model" in p]
if bad:
    sys.exit("agentProfiles declare a model: %r" % (bad,))
' "$cfg"
    # Effort is the one model-adjacent fact Paseo owns at launch, so it must equal pi's
    # template default: flipping defaultThinkingLevel must not leave Paseo sessions on
    # the old level silently.
    check "$label agentProfiles keep provider pi and match pi's default thinking level" \
        python3 -c '
import json, sys
profiles = (json.load(open(sys.argv[1])).get("daemon") or {}).get("agentProfiles") or []
want = json.load(open(sys.argv[2])).get("defaultThinkingLevel")
if not any(p.get("provider") == "pi" and p.get("thinkingOptionId") == want
           for p in profiles):
    sys.exit("no agentProfile with provider=pi thinkingOptionId=%r: %r"
             % (want, [{k: p.get(k) for k in ("provider", "thinkingOptionId")} for p in profiles]))
' "$cfg" "$DOTFILES/base/pi/.pi/agent/settings.desired.json"
    check "$label only pi and claude are active; built-in providers stay explicitly disabled" \
        python3 -c '
import json, sys
agents = json.load(open(sys.argv[1])).get("agents") or {}
prov = agents.get("providers") or {}
for name in ("codex", "copilot", "opencode", "antigravity", "muse"):
    if (prov.get(name) or {}).get("enabled") is not False:
        sys.exit("%s must keep enabled:false (missing defaults to enabled in Paseo 0.21.5)" % name)
for name in ("pi", "claude"):
    if not (prov.get(name) or {}).get("command"):
        sys.exit("%s provider command missing" % name)
if "metadataGeneration" in agents:
    sys.exit("paseo empty metadataGeneration block returned")
' "$cfg"

    # `paseo daemon set-password` writes a bcrypt hash into
    # daemon.auth.password in THIS file (docs: configuration.md, "Password
    # authentication"), and the file is tracked: a password set on the host would be
    # one `git add` away from the repo in the clear. The structured check names the
    # path to unset; the second pass is the backstop for the hash landing anywhere
    # else in the file (a nested key, a renamed field).
    check "$label no daemon password hash is committed" \
        python3 -c '
import json, re, sys
d = json.load(open(sys.argv[1]))
auth = (d.get("daemon") or {}).get("auth") or {}
if auth.get("password"):
    sys.exit("daemon.auth.password is committed — remove it before tracking this file")
blob = open(sys.argv[1]).read()
if re.search(r"\$2[aby]\$[0-9]{2}\$", blob):
    sys.exit("a bcrypt hash appears in the file outside daemon.auth.password")
' "$cfg"

    # Each daemon.listen entry may be a comma-separated list of host:port
    # addresses (e.g. loopback plus a tailnet name). daemon.hostnames must cover
    # every non-loopback host the daemon binds, or the app connects and gets
    # refused; IP literals are always allowed by Paseo's host check.
    check "$label daemon.hostnames covers the daemon.listen host" \
        python3 -c '
import ipaddress, json, sys
d = json.load(open(sys.argv[1])).get("daemon", {})
listen = d.get("listen") or ""
entries = [entry.strip() for entry in listen.split(",") if entry.strip()]
if not entries:
    sys.exit("daemon.listen is unset — nothing to bind")
hostnames = d.get("hostnames")
for entry in entries:
    host = entry.rsplit(":", 1)[0] if entry else ""
    if not host:
        sys.exit("daemon.listen entry %r has no host" % (entry,))
    if host in ("127.0.0.1", "0.0.0.0", "localhost", "::1"):
        continue
    try:
        ipaddress.ip_address(host.strip("[]"))
        continue
    except ValueError:
        pass
    if hostnames is True:
        continue
    if host not in (hostnames or []):
        sys.exit("daemon.listen host %r is missing from daemon.hostnames %r" % (host, hostnames))
' "$cfg"

    # The daemon starts under launchd/systemd with no direnv hook, so both enabled
    # harnesses launch through paseo-agent-env, which hands an agent the .envrc scope
    # of the directory it starts in and no wider (docs/AGENT-SAFETY.md §5, 2026-12-17).
    # A provider without it either fails MCP auth or, under a blanket `direnv exec`,
    # leaks the work credentials into ~/dotfiles.
    check "$label pi and claude both launch through ~/bin/paseo-agent-env" \
        python3 -c '
import json, sys
p = json.load(open(sys.argv[1]))["agents"]["providers"]
launcher = sys.argv[2]
for name in ("pi", "claude"):
    cmd = p.get(name, {}).get("command") or []
    if cmd[:1] != [launcher] or len(cmd) < 2:
        sys.exit("%s.command does not start with the launcher %r: %r" % (name, launcher, cmd))
' "$cfg" "$launcher"

    # A plugin install from the Paseo UI lands in the stowed daemon config under the
    # schema's top-level plugins/pluginRegistries/pluginsEnabled keys. Tolerated (no
    # key-set pin) and shape-checked when present.
    check "$label plugin registries are https URLs and plugin blocks parse" \
        python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
regs = d.get("pluginRegistries")
if regs is not None:
    if not isinstance(regs, list) or not all(isinstance(x, str) and x.startswith("https://") for x in regs):
        sys.exit("pluginRegistries must be a list of https URLs: %r" % (regs,))
for k in ("plugins", "pluginsEnabled"):
    if k in d and not isinstance(d[k], (list, dict, bool)):
        sys.exit("%s has an unexpected type: %s" % (k, type(d[k]).__name__))
' "$cfg"
}

# hosts/mbpm3, not base: daemon.listen is the machine's Tailscale name and
# daemon.hostnames repeats it, so one shared copy would make a second host's
# daemon fail to bind. The macOS host layer is stowed wholesale (bootstrap), so
# adding this package needed no stow-list edit.
_PASEO_CFG="$DOTFILES/hosts/mbpm3/paseo/.paseo/config.json"

check "paseo: daemon config ships in hosts/mbpm3 (tailnet listen is per-machine)" \
    test -f "$_PASEO_CFG"
_check_paseo_common "paseo:" "$_PASEO_CFG" "/Users/sett/bin/paseo-agent-env"

# Every other file in ~/.paseo is runtime state (agents/, projects/, schedules/,
# worktrees/, logs, pid, credential keys). Tracking one of those would commit a
# machine's live sessions; the intent lives in config.json alone.
check "paseo: only config.json is tracked from ~/.paseo" \
    bash -c 'test "$(git -C "$1" ls-files hosts/mbpm3/paseo)" = "hosts/mbpm3/paseo/.paseo/config.json"' \
    _ "$DOTFILES"

# WSL daemon config: os/wsl/paseo is loopback-only (127.0.0.1:6768) so the
# Windows desktop app reaches it via WSL2 localhost forwarding; relay off, no
# plugins. The shared os/linux/paseo package is the systemd --user unit only.
_PASEO_WSL_CFG="$DOTFILES/os/wsl/paseo/.paseo/config.json"
_PASEO_LINUX_UNIT="$DOTFILES/os/linux/paseo/.config/systemd/user/paseo.service"
check "paseo (WSL): daemon config ships in os/wsl/paseo" \
    test -f "$_PASEO_WSL_CFG"
_check_paseo_common "paseo (WSL):" "$_PASEO_WSL_CFG" "/home/sett/bin/paseo-agent-env"
check "paseo (WSL): daemon listens only on 127.0.0.1:6768" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1])).get("daemon") or {}
if d.get("listen") != "127.0.0.1:6768":
    sys.exit("WSL daemon.listen must be 127.0.0.1:6768, got %r" % (d.get("listen"),))
' "$_PASEO_WSL_CFG"
check "paseo (WSL): relay is disabled" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1])).get("daemon") or {}
if (d.get("relay") or {}).get("enabled") is not False:
    sys.exit("WSL daemon.relay.enabled must be false: %r" % (d.get("relay"),))
' "$_PASEO_WSL_CFG"
check "paseo (WSL): no plugins block ships in the WSL daemon config" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
if "plugins" in d or "pluginRegistries" in d or d.get("pluginsEnabled") not in (None, False):
    sys.exit("WSL config carries plugin state: %r" % ({k: d.get(k) for k in ("plugins", "pluginRegistries", "pluginsEnabled")},))
' "$_PASEO_WSL_CFG"
check "paseo (WSL): only config.json is tracked from os/wsl/paseo" \
    bash -c 'test "$(git -C "$1" ls-files --cached --others --exclude-standard os/wsl/paseo | sort)" = "os/wsl/paseo/.paseo/config.json"' \
    _ "$DOTFILES"

# Native Linux daemon configs live in the host layer (per-machine MagicDNS
# name); the shared os/linux/paseo package owns the systemd unit. Both hosts
# keep loopback first so local clients survive tailscaled being down, and add
# the MagicDNS name as a second listener. UI-installed plugins live in the
# config where installed (x1eg2 starts without x13yg2's per-host plugin paths;
# WSL keeps its config plugin-free).
for _paseo_host in x13yg2 x1eg2; do
    _PASEO_CFG="$DOTFILES/hosts/$_paseo_host/paseo/.paseo/config.json"
    check "paseo ($_paseo_host): daemon config ships in hosts/$_paseo_host/paseo" \
        test -f "$_PASEO_CFG"
    _check_paseo_common "paseo ($_paseo_host):" "$_PASEO_CFG" "/home/sett/bin/paseo-agent-env"
    check "paseo ($_paseo_host): listens on loopback plus the MagicDNS tailnet name" \
        python3 -c '
import json, sys
host = sys.argv[2]
d = json.load(open(sys.argv[1])).get("daemon") or {}
want = "127.0.0.1:6768,%s.tailc118c.ts.net:6768" % host
if d.get("listen") != want:
    sys.exit(host + " daemon.listen must be loopback + MagicDNS name, got %r" % (d.get("listen"),))
' "$_PASEO_CFG" "$_paseo_host"
    check "paseo ($_paseo_host): relay is disabled" \
        python3 -c '
import json, sys
d = json.load(open(sys.argv[1])).get("daemon") or {}
if (d.get("relay") or {}).get("enabled") is not False:
    sys.exit(sys.argv[2] + " daemon.relay.enabled must be false: %r" % (d.get("relay"),))
' "$_PASEO_CFG" "$_paseo_host"
    check "paseo ($_paseo_host): only config.json is tracked from hosts/$_paseo_host/paseo" \
        bash -c 'test "$(git -C "$1" ls-files --cached --others --exclude-standard "hosts/$2/paseo" | sort)" = "hosts/$2/paseo/.paseo/config.json"' \
        _ "$DOTFILES" "$_paseo_host"
done
unset _paseo_host _PASEO_CFG

check "paseo (Linux): systemd --user unit exists and starts the mise paseo daemon" \
    test -f "$_PASEO_LINUX_UNIT"
check_has "paseo (Linux): unit runs 'paseo daemon run --home %h/.paseo' via the mise shim" \
    '^ExecStart=%h/.local/share/mise/shims/paseo daemon run --home %h/\.paseo$' "$_PASEO_LINUX_UNIT"
check_has "paseo (Linux): unit is Type=simple with Restart=on-failure" \
    '^Restart=on-failure$' "$_PASEO_LINUX_UNIT"
check_has "paseo (Linux): unit installs into default.target" \
    '^WantedBy=default\.target$' "$_PASEO_LINUX_UNIT"
check "paseo (Linux): only the systemd unit is tracked from os/linux/paseo" \
    bash -c 'test "$(git -C "$1" ls-files --cached --others --exclude-standard os/linux/paseo | sort)" = "os/linux/paseo/.config/systemd/user/paseo.service"' \
    _ "$DOTFILES"

# Desktop-app settings (releaseChannel, notification sound, daemon
# manageBuiltInDaemon/keepRunningAfterQuit). os/macos, not hosts/: no value is
# per-machine and only the path is macOS-specific. Unlike the daemon config the
# app writes this file via tempfile+rename with no realpath (0.21.5 app.asar,
# desktop-settings.js), so an in-app toggle breaks the stow link — see the live
# link check below and docs/GOTCHAS.md.
_PASEO_DSK="$DOTFILES/os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json"

check "paseo: desktop settings ship in os/macos (no per-machine values)" \
    test -f "$_PASEO_DSK"

check "paseo: desktop settings is valid JSON, schema version 1" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
sys.exit(0 if d.get("version") == 1 else "unknown schema version")
' "$_PASEO_DSK"

check "paseo: only desktop-settings.json is tracked from ~/Library/Application Support/Paseo" \
    bash -c 'test "$(git -C "$1" ls-files os/macos/paseo)" = "os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json"' \
    _ "$DOTFILES"

# WSL Windows GUI: the app's built-in daemon must stay off so only the WSL
# daemon on 127.0.0.1:6768 serves sessions. up.sh pushes this file to
# %APPDATA%\Paseo\desktop-settings.json before the app's first launch.
_PASEO_DSK_WSL="$DOTFILES/os/wsl/windows/paseo/desktop-settings.json"
check "paseo (WSL): Windows desktop settings ship in os/wsl/windows/paseo" \
    test -f "$_PASEO_DSK_WSL"
check "paseo (WSL): Windows desktop settings valid JSON, built-in daemon off, no keep-running" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
if d.get("version") != 1:
    sys.exit("unknown schema version: %r" % (d.get("version"),))
daemon = (d.get("settings") or {}).get("daemon") or {}
if daemon.get("manageBuiltInDaemon") is not False:
    sys.exit("settings.daemon.manageBuiltInDaemon must be false: %r" % (daemon,))
if daemon.get("keepRunningAfterQuit") is not False:
    sys.exit("settings.daemon.keepRunningAfterQuit must be false: %r" % (daemon,))
' "$_PASEO_DSK_WSL"
check "paseo (WSL): only desktop-settings.json is tracked from os/wsl/windows/paseo" \
    bash -c 'test "$(git -C "$1" ls-files --cached --others --exclude-standard os/wsl/windows/paseo)" = "os/wsl/windows/paseo/desktop-settings.json"' \
    _ "$DOTFILES"
check_has "up.sh: pushes Paseo desktop settings to %APPDATA%/Paseo" \
    'PASEO_DSK_WIN=.*WIN_APPDATA/Paseo/desktop-settings\.json' "$DOTFILES/os/wsl/up.sh"
check_has "up.sh: Paseo desktop settings source is os/wsl/windows/paseo" \
    'PASEO_DSK_SRC=.*paseo/desktop-settings\.json' "$DOTFILES/os/wsl/up.sh"
check_has "up.sh: copies Paseo desktop settings idempotently (cp -f)" \
    'cp -f "\$PASEO_DSK_SRC" "\$PASEO_DSK_WIN"' "$DOTFILES/os/wsl/up.sh"

# Native Linux desktop GUI: same settings contract as WSL, at
# ~/.config/Paseo/desktop-settings.json. Own os/linux package so WSL's explicit
# os/linux stow list never receives the Linux app's settings.
_PASEO_DSK_LINUX="$DOTFILES/os/linux/paseo-desktop/.config/Paseo/desktop-settings.json"
check "paseo (Linux): desktop settings ship in os/linux/paseo-desktop" \
    test -f "$_PASEO_DSK_LINUX"
check "paseo (Linux): desktop settings match the WSL/Windows copy" \
    cmp -s "$_PASEO_DSK_LINUX" "$_PASEO_DSK_WSL"
check "paseo (Linux): desktop settings valid JSON, built-in daemon off, no keep-running" \
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
if d.get("version") != 1:
    sys.exit("unknown schema version: %r" % (d.get("version"),))
daemon = (d.get("settings") or {}).get("daemon") or {}
if daemon.get("manageBuiltInDaemon") is not False:
    sys.exit("settings.daemon.manageBuiltInDaemon must be false: %r" % (daemon,))
if daemon.get("keepRunningAfterQuit") is not False:
    sys.exit("settings.daemon.keepRunningAfterQuit must be false: %r" % (daemon,))
' "$_PASEO_DSK_LINUX"
check "paseo (Linux): only desktop-settings.json is tracked from os/linux/paseo-desktop" \
    bash -c 'test "$(git -C "$1" ls-files --cached --others --exclude-standard os/linux/paseo-desktop)" = "os/linux/paseo-desktop/.config/Paseo/desktop-settings.json"' \
    _ "$DOTFILES"

# Shared agent launcher used by both configs (macOS /Users/sett, WSL /home/sett).
_PAE="$DOTFILES/base/paseo/bin/paseo-agent-env"
check "paseo-agent-env: is executable (Paseo execs it directly)" test -x "$_PAE"
# No .sh suffix, so the shellcheck pass over every script never sees it.
check "paseo-agent-env: parses (sh -n)" sh -n "$_PAE"
check_full "paseo-agent-env: shellcheck clean as POSIX sh" shellcheck -S warning -s sh "$_PAE"

# Behaviour, on a sandboxed HOME with a stub direnv first on PATH (the real one needs an
# allow, and the mise shim breaks under a fake HOME — GOTCHAS). The stub sources the
# directory's .envrc and execs, which is all the launcher asks of direnv. The layout is
# the real one in miniature: a work repo under a workspace .envrc, a wt worktree inside
# it and a Paseo-managed worktree under .paseo/worktrees with no .envrc above it, a
# personal repo with none, and a $HOME/.envrc that must never count. Physical paths, or
# macOS's /var alias hides HOME.
_pae_d=$(cd "$(mktemp -d)" && pwd -P)
_pae_h="$_pae_d/home"
_pae_bin="$_pae_d/stub"
mkdir -p "$_pae_bin" "$_pae_h/work/repo" "$_pae_h/personal/repo" "$_pae_h/.paseo/worktrees/x"
printf '#!/bin/sh\n[ "$1" = exec ] || exit 64\nd=$2; shift 2\nset -a; . "$d/.envrc"; set +a\nexec "$@"\n' \
    > "$_pae_bin/direnv"
printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done\n' > "$_pae_bin/fakebin"
chmod +x "$_pae_bin/direnv" "$_pae_bin/fakebin"
printf 'export PAE_MARK=work\n' > "$_pae_h/work/.envrc"
printf 'export PAE_MARK=home\n' > "$_pae_h/.envrc"
HOME="$_pae_h" git init -q -b main "$_pae_h/work/repo"
HOME="$_pae_h" git -C "$_pae_h/work/repo" -c commit.gpgsign=false -c user.email=c@example.invalid \
    -c user.name=c commit -q --allow-empty -m init
HOME="$_pae_h" git -C "$_pae_h/work/repo" worktree add -q "$_pae_h/.paseo/worktrees/x/slug" -b slug
HOME="$_pae_h" git -C "$_pae_h/work/repo" worktree add -q "$_pae_h/work/repo/__worktrees/slug" -b inslug
HOME="$_pae_h" git init -q -b main "$_pae_h/personal/repo"
# $1 = directory the agent starts in, $2 = HOME, $3 = stub dir, $4 = launcher, $5 = value
# PAE_MARK must have ("" = absent), $6 = optional PASEO_AGENT_CWD.
_pae_mark='out=$(cd "$1" && env -i HOME="$2" PATH="$3:/usr/bin:/bin" ${6:+PASEO_AGENT_CWD="$6"} \
        "$4" sh -c "printf %s \"\${PAE_MARK-}\"") && test "$out" = "$5"'
check "paseo-agent-env: a Paseo-managed worktree outside the workspace gets nothing" \
    bash -c "$_pae_mark" _ "$_pae_h/.paseo/worktrees/x/slug" "$_pae_h" "$_pae_bin" "$_PAE" ""
check "paseo-agent-env: a wt workstream under the workspace gets the work .envrc" \
    bash -c "$_pae_mark" _ "$_pae_h/work/repo/__worktrees/slug" "$_pae_h" "$_pae_bin" "$_PAE" work
check "paseo-agent-env: a repo with no .envrc below \$HOME gets nothing (\$HOME's own ignored)" \
    bash -c "$_pae_mark" _ "$_pae_h/personal/repo" "$_pae_h" "$_pae_bin" "$_PAE" ""
check "paseo-agent-env: PASEO_AGENT_CWD, not the daemon's cwd, decides the scope" \
    bash -c "$_pae_mark" _ "$_pae_h/personal/repo" "$_pae_h" "$_pae_bin" "$_PAE" work \
    "$_pae_h/work/repo/__worktrees/slug"
check "paseo-agent-env: argv reaches the harness intact" \
    bash -c 'out=$(cd "$1" && env -i HOME="$2" PATH="$3:/usr/bin:/bin" "$4" "$3/fakebin" --version "a b") &&
        test "$out" = "$(printf -- "--version\na b")"' \
    _ "$_pae_h/.paseo/worktrees/x/slug" "$_pae_h" "$_pae_bin" "$_PAE"
rm -rf "$_pae_d"

# Paseo installs its agent skills into ~/.agents/skills/ and records what it owns
# in .paseo-managed-files.json beside them, then rewrites those files on update;
# ~/.local/bin/paseo is a symlink into the app bundle, made by the app. Both are
# the app's own install: a repo-owned link would fight the updater or dangle
# after an app move. Stated as repo intent (the index), so it holds in CI too.
check "paseo: the app's own install (skills, ~/.local/bin/paseo) is not tracked" \
    bash -c '! git -C "$1" ls-files | grep -qE "(\.agents/skills/paseo|\.local/bin/paseo)"' \
    _ "$DOTFILES"

# The daemon writes config.json in place (measured 2026-11-17 on a throwaway
# --home: `paseo daemon config set` kept the symlink and wrote through it), which
# is what makes stowing it safe. A future release writing via tempfile+rename
# would replace the link with a plain file and the repo copy would go stale
# without an error — catch that here. Absent on CI, hence the skip.
if [[ -e "$HOME/.paseo/config.json" || -L "$HOME/.paseo/config.json" ]]; then
    if grep -qi microsoft /proc/version 2>/dev/null; then
        _PASEO_LIVE_TRACKED="$DOTFILES/os/wsl/paseo/.paseo/config.json"
    elif [ -e "$DOTFILES/hosts/$HOST/paseo/.paseo/config.json" ]; then
        _PASEO_LIVE_TRACKED="$DOTFILES/hosts/$HOST/paseo/.paseo/config.json"
    else
        _PASEO_LIVE_TRACKED=""
    fi
    if [[ -n "$_PASEO_LIVE_TRACKED" ]]; then
        check "paseo: live ~/.paseo/config.json is still the stow link (no rename-write)" \
            bash -c '[ -L "$1" ] && python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "$1" | grep -qF "$2"' \
            _ "$HOME/.paseo/config.json" "$_PASEO_LIVE_TRACKED"
    else
        _skip "paseo: live ~/.paseo/config.json is still the stow link (no rename-write)" \
            "no stowed daemon config for this host"
    fi
else
    _skip "paseo: live ~/.paseo/config.json is still the stow link (no rename-write)" \
        "no live paseo home on this host (CI)"
fi

# The Linux daemon (native Linux and WSL alike) is owned by the stowed systemd
# --user unit. Gate on the live pieces so CI and non-Paseo hosts skip instead of
# failing on absent systemd.
if command -v systemctl >/dev/null 2>&1 \
    && [[ -e "$HOME/.config/systemd/user/paseo.service" || -L "$HOME/.config/systemd/user/paseo.service" ]]; then
    check "paseo (Linux): systemd --user paseo.service is active" \
        bash -c 'XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
            systemctl --user is-active --quiet paseo.service'
    check "paseo (Linux): live unit is the stow link into os/linux/paseo" \
        bash -c '[ -L "$1" ] && python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "$1" | grep -qF "$2"' \
        _ "$HOME/.config/systemd/user/paseo.service" "$_PASEO_LINUX_UNIT"
else
    _skip "paseo (Linux): live systemd unit active and stowed" \
        "no paseo systemd unit on this host (CI)"
fi

# The desktop settings store has no realpath before its rename, so the first
# in-app Settings toggle (or a new migration flag on app update) replaces this
# link with a plain file. Accepted: fail here, copy the value into the repo file,
# delete the plain file, restow.
_PASEO_DSK_LIVE="$HOME/Library/Application Support/Paseo/desktop-settings.json"
if [[ -e "$_PASEO_DSK_LIVE" || -L "$_PASEO_DSK_LIVE" ]]; then
    check "paseo: live desktop-settings.json is still the stow link (app rename-wrote it?)" \
        bash -c '[ -L "$1" ] && python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "$1" | grep -qF "$2"' \
        _ "$_PASEO_DSK_LIVE" "$_PASEO_DSK"
else
    _skip "paseo: live desktop-settings.json is still the stow link (app rename-wrote it?)" \
        "no live paseo desktop settings on this host (CI)"
fi

_PASEO_DSK_LINUX_LIVE="$HOME/.config/Paseo/desktop-settings.json"
if [[ -e "$_PASEO_DSK_LINUX_LIVE" || -L "$_PASEO_DSK_LINUX_LIVE" ]]; then
    check "paseo (Linux): live desktop-settings.json is still the stow link (app rename-wrote it?)" \
        bash -c '[ -L "$1" ] && python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "$1" | grep -qF "$2"' \
        _ "$_PASEO_DSK_LINUX_LIVE" "$_PASEO_DSK_LINUX"
else
    _skip "paseo (Linux): live desktop-settings.json is still the stow link (app rename-wrote it?)" \
        "no live paseo desktop settings on this host (CI)"
fi


# A UI write to desktop-settings.json replaces the stow link with a plain file
# (its writer has no realpath). paseo-promote folds those bytes back and relinks.
_PASEO_PROMOTE="$DOTFILES/base/fish/.config/fish/functions/paseo-promote.fish"
check "paseo-promote: function exists in base/fish" test -f "$_PASEO_PROMOTE"
if command -v fish >/dev/null 2>&1; then
    check "paseo-promote: parses (fish -n)" fish -n "$_PASEO_PROMOTE"
fi
check "paseo-promote: the function file is not git-ignored" \
    bash -c '! git -C "$1" check-ignore -q --no-index base/fish/.config/fish/functions/paseo-promote.fish' \
    _ "$DOTFILES"
if command -v stow >/dev/null 2>&1 && command -v fish >/dev/null 2>&1; then
    check "paseo-promote: a UI-written plain desktop-settings file is copied into the repo and relinked" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/os/macos/paseo/Library/Application Support/Paseo" "$d/home/Library/Application Support/Paseo"
            git -C "$d/repo" init -q
            tracked="$d/repo/os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json"
            live="$d/home/Library/Application Support/Paseo/desktop-settings.json"
            printf "%s" '\''{"version":1,"settings":{"releaseChannel":"stable"}}'\'' > "$tracked"
            printf "%s" '\''{"version":1,"settings":{"releaseChannel":"beta"}}'\'' > "$live"
            env HOME="$d/home" DOTFILES="$d/repo" fish --no-config -c "source $1; paseo-promote" >/dev/null 2>&1 || exit 1
            grep -q beta "$tracked" || exit 1
            test -L "$live" || exit 1
            python3 -c "import os,sys; sys.exit(0 if os.path.samefile(sys.argv[1], sys.argv[2]) else 1)" "$live" "$tracked" || exit 1' \
        _ "$_PASEO_PROMOTE"
    check "paseo-promote: an already-linked live file is a no-op and exits 0" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/os/macos/paseo/Library/Application Support/Paseo" "$d/home/Library/Application Support/Paseo"
            git -C "$d/repo" init -q
            tracked="$d/repo/os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json"
            live="$d/home/Library/Application Support/Paseo/desktop-settings.json"
            printf "%s" '\''{"version":1}'\'' > "$tracked"
            ln -s "$tracked" "$live"
            out=$(env HOME="$d/home" DOTFILES="$d/repo" fish --no-config -c "source $1; paseo-promote" 2>&1) || exit 1
            case "$out" in *"nothing to repair"*) ;; *) exit 1;; esac
            test -L "$live" || exit 1' \
        _ "$_PASEO_PROMOTE"
    check "paseo-promote: a UI-written Linux desktop-settings file is copied into the repo and relinked" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/repo/os/linux/paseo-desktop/.config/Paseo" "$d/home/.config/Paseo"
            git -C "$d/repo" init -q
            tracked="$d/repo/os/linux/paseo-desktop/.config/Paseo/desktop-settings.json"
            live="$d/home/.config/Paseo/desktop-settings.json"
            printf "%s" '\''{"version":1,"settings":{"releaseChannel":"stable"}}'\'' > "$tracked"
            printf "%s" '\''{"version":1,"settings":{"releaseChannel":"beta"}}'\'' > "$live"
            env HOME="$d/home" DOTFILES="$d/repo" fish --no-config -c "source $1; paseo-promote" >/dev/null 2>&1 || exit 1
            grep -q beta "$tracked" || exit 1
            test -L "$live" || exit 1
            python3 -c "import os,sys; sys.exit(0 if os.path.samefile(sys.argv[1], sys.argv[2]) else 1)" "$live" "$tracked" || exit 1' \
        _ "$_PASEO_PROMOTE"
else
    _skip "paseo-promote: functional tests" "stow + fish not both callable in this env"
fi

# bootstrap's stow preflight removes a plain file that conflicts with a stow
# package. Paseo creates config.json on first launch, so on a host that ran the
# app before this package landed, that `rm` would drop the live settings (listen,
# profiles, possibly a password hash). _ensure_paseo_config moves it aside first.
check_has "bootstrap: _ensure_paseo_config defined" \
    '^_ensure_paseo_config\(\)' "$DOTFILES/bootstrap.sh"
check "bootstrap: _ensure_paseo_config runs before _stow_preflight, not just the stow" \
    bash -c 'c=$(grep -n "^ *_ensure_paseo_config$" "$1" | tail -1 | cut -d: -f1)
        p=$(grep -n "^ *_stow_preflight$" "$1" | tail -1 | cut -d: -f1)
        test -n "$c" && test -n "$p" && test "$c" -lt "$p"' _ "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_paseo_daemon defined" \
    '^ensure_paseo_daemon\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_paseo_daemon reloads and enables systemd --user paseo.service" \
    'systemctl --user enable --now paseo\.service' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_paseo_daemon refuses Windows-interop paseo" \
    'bin.*== /mnt/c/\*' "$DOTFILES/bootstrap.sh"
check "bootstrap: ensure_paseo_daemon called from main after ensure_mise" \
    bash -c 'c=$(grep -n "^ *ensure_paseo_daemon$" "$1" | tail -1 | cut -d: -f1)
        m=$(grep -n "^ *ensure_mise$" "$1" | head -1 | cut -d: -f1)
        test -n "$c" && test -n "$m" && test "$c" -gt "$m"' _ "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_paseo_desktop_linux defined" \
    '^ensure_paseo_desktop_linux\(\)' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_paseo_desktop_linux pins the 0.22.1 deb checksum" \
    '1704993893ce8b3cd9d76267cd703e2d7bc80c3b2d3315d3b5e96ac3685855b1' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: ensure_paseo_desktop_linux skips when dpkg says installed" \
    'dpkg-query -W -f=.*paseo.*install ok installed' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: main calls ensure_paseo_desktop_linux" \
    '^ *ensure_paseo_desktop_linux$' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: _ensure_paseo_config pairs Linux desktop settings" \
    'os/linux/paseo-desktop/\.config/Paseo/desktop-settings\.json' "$DOTFILES/bootstrap.sh"
check_has "bootstrap: _ensure_paseo_config pairs WSL config from os/wsl" \
    'os/wsl/paseo/\.paseo/config\.json' "$DOTFILES/bootstrap.sh"
# End-to-end for the ordering above: a plain ~/.paseo/config.json is a FATAL
# conflict for _stow_preflight, so a run WITHOUT the backup aborts and one with
# it proceeds. Both halves are asserted, or the test would pass on a preflight
# that simply got loosened.
if command -v stow >/dev/null 2>&1; then
    _PASEO_E2E=$(mktemp -d)
    check_full "bootstrap: paseo backup unblocks the fatal plain-file preflight" bash -c '
        d="$2"
        mkdir -p "$d/dotfiles/hosts/h/paseo/.paseo" "$d/.paseo"
        printf "%s" "{\"daemon\": {\"listen\": \"tracked\"}}" > "$d/dotfiles/hosts/h/paseo/.paseo/config.json"
        sed "/^main \"\$@\"$/d" "$1" > "$d/bootstrap.sh" || exit 1
        # 1. without the backup: preflight aborts on the plain file (rc != 0)
        cp "$d/dotfiles/hosts/h/paseo/.paseo/config.json" "$d/.paseo/config.json"
        printf "%s" "{\"daemon\": {\"listen\": \"live\"}}" > "$d/.paseo/config.json"
        if env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _stow_preflight" >/dev/null 2>&1; then
            echo "preflight passed with a conflicting plain file — the test is not measuring the abort"; exit 1
        fi
        # 2. with the backup: same fixture, preflight green
        if ! env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _ensure_paseo_config; _stow_preflight" >/dev/null 2>&1; then
            echo "backup did not clear the fatal conflict"; exit 1
        fi
        ls "$d"/.paseo/config.json.pre-dotfiles-* >/dev/null 2>&1 || { echo "live bytes were not kept"; exit 1; }
        exit 0' _ "$DOTFILES/bootstrap.sh" "$_PASEO_E2E"
    rm -rf "$_PASEO_E2E"
else
    _skip "bootstrap: paseo backup unblocks the fatal plain-file preflight" "stow not installed"
fi
# Functional, through the real function: differing live bytes survive in the
# backup path, and an identical copy is left for stow to replace without a
# backup (no clutter per bootstrap).
check_full "bootstrap: _ensure_paseo_config backs up a differing live config" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        mkdir -p "$d/dotfiles/hosts/h/paseo/.paseo" "$d/.paseo"
        printf "%s" "{\"daemon\": {\"listen\": \"tracked\"}}" > "$d/dotfiles/hosts/h/paseo/.paseo/config.json"
        printf "%s" "{\"daemon\": {\"listen\": \"live\"}}" > "$d/.paseo/config.json"
        sed "/^main \"\$@\"$/d" "$1" > "$d/bootstrap.sh" || exit 1
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _ensure_paseo_config" >/dev/null 2>&1 || exit 1
        test ! -e "$d/.paseo/config.json" || exit 1
        b=$(ls "$d"/.paseo/config.json.pre-dotfiles-* 2>/dev/null | head -1)
        test -n "$b" || exit 1
        grep -q "live" "$b" || exit 1
        printf "%s" "{\"daemon\": {\"listen\": \"tracked\"}}" > "$d/.paseo/config.json"
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _ensure_paseo_config" >/dev/null 2>&1 || exit 1
        # Identical bytes are still a FATAL preflight conflict, so they must be
        # dropped too — nothing is lost (the tracked copy holds them) and no
        # second backup appears.
        test ! -e "$d/.paseo/config.json" || exit 1
        test "$(ls "$d"/.paseo/config.json.pre-dotfiles-* | wc -l)" -eq 1 || exit 1
        # …and the preflight the migration serves is now green for this host.
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _stow_preflight" >/dev/null 2>&1 || exit 1
        exit 0' _ "$DOTFILES/bootstrap.sh"

# Functional, through the real function: the second pair backs up differing
# desktop-settings bytes and drops an identical copy. No preflight-abort half
# here — the config.json E2E above already covers the fatal preflight, and that
# wording is stow-version-specific.
if command -v stow >/dev/null 2>&1; then
    _PASEO_DSK_E2E=$(mktemp -d)
    check_full "bootstrap: _ensure_paseo_config backs up differing desktop settings" bash -c '
        d="$2"
        live="$d/Library/Application Support/Paseo"
        tracked="$d/dotfiles/os/macos/paseo/Library/Application Support/Paseo"
        mkdir -p "$tracked" "$live"
        printf "%s" "{\"version\": 1, \"settings\": {\"releaseChannel\": \"stable\"}}" > "$tracked/desktop-settings.json"
        sed "/^main \"\$@\"$/d" "$1" > "$d/bootstrap.sh" || exit 1
        printf "%s" "{\"version\": 1, \"settings\": {\"releaseChannel\": \"live\"}}" > "$live/desktop-settings.json"
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _ensure_paseo_config" >/dev/null 2>&1 || exit 1
        test ! -e "$live/desktop-settings.json" || exit 1
        b=$(ls "$live"/desktop-settings.json.pre-dotfiles-* 2>/dev/null | head -1)
        test -n "$b" || exit 1
        grep -q "live" "$b" || exit 1
        # …and the preflight it serves is green afterwards.
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _stow_preflight" >/dev/null 2>&1 || exit 1
        # A byte-identical copy is dropped, not backed up again.
        printf "%s" "{\"version\": 1, \"settings\": {\"releaseChannel\": \"stable\"}}" > "$live/desktop-settings.json"
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=macos; _ensure_paseo_config" >/dev/null 2>&1 || exit 1
        test ! -e "$live/desktop-settings.json" || exit 1
        test "$(ls "$live"/desktop-settings.json.pre-dotfiles-* | wc -l)" -eq 1 || exit 1
        exit 0' _ "$DOTFILES/bootstrap.sh" "$_PASEO_DSK_E2E"
    rm -rf "$_PASEO_DSK_E2E"
else
    _skip "bootstrap: _ensure_paseo_config backs up differing desktop settings" "stow not installed"
fi

# WSL uses the os/wsl/paseo loopback config; the Windows desktop settings are
# pushed by up.sh, so the macOS/Linux desktop-settings pairs are ignored there.
check_full "bootstrap: _ensure_paseo_config uses os/wsl config on WSL and ignores desktop settings" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        mkdir -p "$d/dotfiles/os/wsl/paseo/.paseo" "$d/dotfiles/os/macos/paseo/Library/Application Support/Paseo" "$d/dotfiles/os/linux/paseo-desktop/.config/Paseo" "$d/.paseo" "$d/Library/Application Support/Paseo" "$d/.config/Paseo"
        printf "%s" "{\"daemon\": {\"listen\": \"tracked-wsl\"}}" > "$d/dotfiles/os/wsl/paseo/.paseo/config.json"
        printf "%s" "{\"version\": 1}" > "$d/dotfiles/os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json"
        printf "%s" "{\"version\": 1}" > "$d/dotfiles/os/linux/paseo-desktop/.config/Paseo/desktop-settings.json"
        printf "%s" "{\"daemon\": {\"listen\": \"live-wsl\"}}" > "$d/.paseo/config.json"
        printf "%s" "{\"version\": 1, \"settings\": {}}" > "$d/Library/Application Support/Paseo/desktop-settings.json"
        printf "%s" "{\"version\": 1, \"settings\": {}}" > "$d/.config/Paseo/desktop-settings.json"
        sed "/^main \"\$@\"$/d" "$1" > "$d/bootstrap.sh" || exit 1
        env HOME="$d" DOTFILES="$d/dotfiles" bash -c "source \"$d/bootstrap.sh\"; host=h; platform=wsl; _ensure_paseo_config" >/dev/null 2>&1 || exit 1
        test ! -e "$d/.paseo/config.json" || exit 1
        b=$(ls "$d"/.paseo/config.json.pre-dotfiles-* 2>/dev/null | head -1)
        test -n "$b" || exit 1
        grep -q "live-wsl" "$b" || exit 1
        test -f "$d/Library/Application Support/Paseo/desktop-settings.json" || exit 1
        test -f "$d/.config/Paseo/desktop-settings.json" || exit 1
        exit 0' _ "$DOTFILES/bootstrap.sh"

# Claude Code reports turn/session events to the daemon through its hooks, but
# only inside a Paseo terminal: PASEO_TERMINAL_ID is set there and nowhere else,
# so an ungated (or inverted-gate) hook would run `paseo hooks` in every terminal
# on every host. Matching the whole command, not a substring: `hooks claude Stop`
# is a prefix of StopFailure, and a comment could satisfy a substring test.
check "claude: paseo hooks cover five events and are gated on PASEO_TERMINAL_ID" \
    python3 -c '
import json, sys
hooks = (json.load(open(sys.argv[1])).get("hooks") or {})
want = ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd", "Notification"]
missing = [e for e in want if e not in hooks]
if missing:
    sys.exit("no paseo hook for: " + ", ".join(missing))
for event in want:
    expected = ("if [ -n \"$PASEO_TERMINAL_ID\" ]; then \"${PASEO_HOOK_CLI:-paseo}\" "
                "hooks claude " + event + "; fi")
    cmds = [h.get("command", "") for m in hooks[event] for h in (m.get("hooks") or [])]
    if expected not in cmds:
        sys.exit(event + ": expected hook command not found, got: " + repr(cmds))
' "$DOTFILES/base/claude/.claude/settings.json"

# Claude Code's native guards from base/claude (docs/AGENT-SAFETY.md §1 residual):
# deny reads of any secrets/ dir and run the repo-pinned cc-safety-net hook on every
# tool call. Exact matcher/command/timeout: a narrowed matcher or longer timeout
# silently changes what the hook covers. The five Paseo hooks above stay.
_CLAUDE_SETTINGS="$DOTFILES/base/claude/.claude/settings.json"
_CLAUDE_CCSN_HOOK="$DOTFILES/base/claude/.local/bin/cc-safety-net-claude-hook"
check "claude: permissions.deny blocks reads of any secrets/ directory" \
    python3 -c '
import json, sys
deny = ((json.load(open(sys.argv[1])).get("permissions") or {}).get("deny") or [])
if "Read(**/secrets/**)" not in deny:
    sys.exit("permissions.deny lacks Read(**/secrets/**): %r" % (deny,))
' "$_CLAUDE_SETTINGS"
# A published artifact is class (c) in docs/AGENT-SAFETY.md, and Claude Code's own
# Artifact tool sends a page to claude.ai. `enableArtifact: false` is the feature-level
# switch the /config row writes (docs: Share session output as artifacts); a bare
# `Artifact` deny only covered the built-in tool and left the mcp__claude-artifacts__*
# path open (measured 2026-12-17: sessions call both).
check "claude: artifacts are off (enableArtifact false, not a per-tool deny)" \
    python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
if s.get("enableArtifact") is not False:
    sys.exit("enableArtifact must be false: %r" % (s.get("enableArtifact"),))
deny = ((s.get("permissions") or {}).get("deny") or [])
if "Artifact" in deny:
    sys.exit("redundant Artifact deny alongside enableArtifact false: %r" % (deny,))
' "$_CLAUDE_SETTINGS"
check "claude: PreToolUse runs the cc-safety-net wrapper on every tool (matcher *, timeout 30)" \
    python3 -c '
import json, sys
hooks = json.load(open(sys.argv[1])).get("hooks") or {}
entries = hooks.get("PreToolUse") or []
want_cmd = "\"$HOME/.local/bin/cc-safety-net-claude-hook\""
hits = [h for m in entries if m.get("matcher") == "*"
        for h in (m.get("hooks") or [])
        if h.get("type") == "command" and h.get("command") == want_cmd
        and h.get("timeout") == 30]
if len(hits) != 1:
    sys.exit("PreToolUse ccsn hook missing or not exact: %r" % (hits,))
' "$_CLAUDE_SETTINGS"
check "claude: cc-safety-net wrapper exists and is executable" \
    test -x "$_CLAUDE_CCSN_HOOK"
check "claude: cc-safety-net wrapper parses (sh -n)" sh -n "$_CLAUDE_CCSN_HOOK"
# Fail-closed is the whole point of a wrapper: no module under this HOME exits 2 with
# a message on stderr, so Claude Code blocks the call rather than running unguarded.
check "claude: cc-safety-net wrapper fails closed (exit 2) when its module is missing" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        out=$(printf "%s" "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git status\"}}" | HOME="$d" "$1" 2>&1)
        rc=$?
        test $rc -eq 2 || exit 1
        case "$out" in *blocking*) ;; *) exit 1;; esac' _ "$_CLAUDE_CCSN_HOOK"
_CCSN_PKG="$HOME/.pi/agent/npm/node_modules/cc-safety-net"
# A temp HOME has no mise shim at the path the wrapper tries first; pass the real
# node binary into the fixture so node resolution does not depend on the host HOME.
_CCSN_NODE=$(mise which node 2>/dev/null || command -v node || true)
if [ -n "$_CCSN_NODE" ] && [ -f "$_CCSN_PKG/dist/bin/cc-safety-net.js" ]; then
    check "claude: cc-safety-net wrapper maps a failing guard to exit 2 (fails closed)" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/home/.pi/agent/npm/node_modules/cc-safety-net/dist/bin" "$d/home/.local/share/mise/shims"
            printf "%s\n" "process.exit(1)" > "$d/home/.pi/agent/npm/node_modules/cc-safety-net/dist/bin/cc-safety-net.js"
            ln -s "$2" "$d/home/.local/share/mise/shims/node"
            printf "%s" "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git status\"},\"cwd\":\"/tmp\"}" | HOME="$d/home" "$1" >/dev/null 2>&1
            test $? -eq 2' _ "$_CLAUDE_CCSN_HOOK" "$_CCSN_NODE"
    check "claude: cc-safety-net wrapper denies git reset --hard (block fixture)" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/home/.pi/agent/npm/node_modules" "$d/home/.local/share/mise/shims"
            ln -s "$2" "$d/home/.pi/agent/npm/node_modules/cc-safety-net"
            ln -s "$3" "$d/home/.local/share/mise/shims/node"
            out=$(printf "%s" "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git reset --hard HEAD\"},\"cwd\":\"/tmp\"}" | HOME="$d/home" "$1")
            test $? -eq 0 || exit 1
            printf "%s" "$out" | python3 -c "import json,sys; o=json.load(sys.stdin).get(\"hookSpecificOutput\",{}); sys.exit(0 if o.get(\"permissionDecision\")==\"deny\" else 1)"' \
            _ "$_CLAUDE_CCSN_HOOK" "$_CCSN_PKG" "$_CCSN_NODE"
    check "claude: cc-safety-net wrapper allows git status (allow fixture)" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/home/.pi/agent/npm/node_modules" "$d/home/.local/share/mise/shims"
            ln -s "$2" "$d/home/.pi/agent/npm/node_modules/cc-safety-net"
            ln -s "$3" "$d/home/.local/share/mise/shims/node"
            out=$(printf "%s" "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git status\"},\"cwd\":\"/tmp\"}" | HOME="$d/home" "$1")
            test $? -eq 0 || exit 1
            case "$out" in *deny*) exit 1;; esac' \
            _ "$_CLAUDE_CCSN_HOOK" "$_CCSN_PKG" "$_CCSN_NODE"
else
    _skip "claude: cc-safety-net block and allow fixtures" \
        "node or repo-pinned cc-safety-net not installed on this host"
fi

# ── Agent safety layers ─────────────────────────────────────────────────────
# docs/AGENT-SAFETY.md is the contract: each layer names the file that makes it real,
# and this section asserts those files exist and behave. A layer whose file never
# landed is red here, never believed — a spec that describes intent as fact is how
# the next session inherits a hole it thinks is covered.
section "Agent safety layers (docs/AGENT-SAFETY.md)"

_SAFETY_SPEC="$DOTFILES/docs/AGENT-SAFETY.md"
_EXT="$DOTFILES/base/pi/.pi/agent/extensions"

check "safety: the spec exists (every layer row cites a file in it)" \
    test -f "$_SAFETY_SPEC"
check_has "safety: the spec carries its dated verification log" \
    'Verification log \(2026-11-16\)' "$_SAFETY_SPEC"
# Claude Code's guards and magpie's governance are recorded in the contract so a
# reader cannot assume pi's L2-L4 covers other harnesses or that magpie is a safety
# layer. Short stable phrases, not a sentence pin.
check "safety: the spec credits Claude Code's native deny rule and PreToolUse hook" \
    bash -c 'for p in "L2-equivalent" "permissions.deny" "cc-safety-net" "PreToolUse" "L4 stays pi-only"; do grep -q -- "$p" "$1" || exit 1; done' \
    _ "$_SAFETY_SPEC"
check "safety: the spec records magpie as governed infrastructure (not a layer, telemetry noted)" \
    bash -c 'for p in "governed infrastructure" "not a layer" noAutoUpdate agents-update telemetry "accounts discovery"; do grep -q -- "$p" "$1" || exit 1; done' \
    _ "$_SAFETY_SPEC"
# A settled question must stay settled in the SPEC, not just in the plan: the pwt
# forwarding question is closed in §5 (creds per command, docs/WT.md), and the section
# survives as the record of decisions rather than being deleted with the argument.
check_has "safety: the spec keeps its settled-questions section" \
    'Settled policy questions' "$_SAFETY_SPEC"
check_not "safety: no pwt forwarding claim survives in the spec" \
    'pwt forwards|__pwt_forward_env' "$_SAFETY_SPEC"
check_has "safety: the spec records the measured bypass (probeA.sh, residual 5)" \
    'probeA\.sh' "$_SAFETY_SPEC"
# Session-scoped working notes are host-local scratch (.pi/plans is gitignored, never
# committed) and must never be cited by the contract: a stale plan reads as ground
# truth to the next session, which is what the capture tiers exist to prevent.
check_not "safety: the contract cites no host-local plan (.pi/plans is scratch)" \
    '\.pi/plans' "$_SAFETY_SPEC"

# L2 — the secret-path gate, now the only custom guard. The infra write gate
# (infra-safety.ts + lib/{mutation-guard,classify,infra-tables,shell-parse,
# script-expand,shell-tools}.ts) was deleted 2026-12: L3's rulebooks fire on
# `hypa_shell` itself and read the script body, so the verb tables were a second
# implementation of one policy. Measured before deleting — `terraform destroy`,
# `aws s3 rm s3://…`, `gcloud projects delete` and `sh /tmp/probeA.sh` all block
# through the pi adapter, on `hypa_shell` exactly as on `bash`.
#
# The shell-tool list now lives in publish-guard.ts, its only remaining reader. It
# is asserted there because an L4 wired to one shell name is bypassed by the other.
check_has "safety: SHELL_TOOLS is declared once, in publish-guard.ts" \
    'const SHELL_TOOLS = \["bash", "hypa_shell"\] as const' "$_EXT/publish-guard.ts"
_sh_only=$(grep -rlE 'isToolCallEventType\([[:space:]]*["'"'"']hypa_shell' \
    "$_EXT"/*.ts "$_EXT"/optional/*.ts 2>/dev/null || true)
[[ -n "$_sh_only" ]] && printf '      %s\n' "$_sh_only"
check "safety: no hook hard-codes hypa_shell (both shells stay gated)" \
    test -z "$_sh_only"
# The optional axis is one DIRECTORY, because that is how a downstream appliance
# strips it: `rm -rf extensions/optional`. A root-level extension importing from
# optional/ would leave that appliance holding a file whose import it deleted — the
# startup-crash class, in a form no appliance-side list can see.
_opt_imported=$(grep -rnE "(from|import)[[:space:]]*\(?[[:space:]]*['\"]\./optional/" \
    "$_EXT"/*.ts 2>/dev/null || true)
[[ -n "$_opt_imported" ]] && printf '      %s\n' "$_opt_imported"
check "pi extensions: nothing in the required core imports from optional/" \
    test -z "$_opt_imported"
# 4e used to be L2's job (expandScripts). L3 does it now: it reads a script the
# command names, and refuses an unverifiable pipe (`cat x | sh`). Measured 2026-12
# before deleting lib/script-expand.ts and lib/shell-parse.ts.

# L2's second half — the secret-path gate (owner decision 2026-11-16, spec §2.1a,
# §5). Probe E measured the gap: L3 allows `hypa_read` of secrets/env.fish, because
# the file is git-crypt'd rather than `.env`-shaped. The gate is on the FILE tools
# only; the shell stays with the classifier and with L3, because this repo's own
# scanners run `grep secrets/leak-patterns`. Three checks: the wiring names every
# file tool and no shell tool, the pure suite runs with a pinned count, and the
# decision is driven end to end (deny the credential store, allow the corpus).
check "safety: L2 wires the secret-path gate to the FILE tools only" bash -c '
    ext="$1/optional/secret-path-guard.ts"; mod="$1/lib/secret-paths.ts"
    grep -q "secretPathBlock(event.toolName" "$ext" || exit 1
    for t in read hypa_read grep hypa_grep find hypa_find edit write; do
        grep -qE "^  \"$t\",\$" "$mod" || exit 1
    done
    ! grep -qE "^  \"(bash|hypa_shell)\",\$" "$mod"
' _ "$_EXT"
if [[ "$_CAN_STRIP_TS" -eq 1 ]]; then
    check_full "safety: L2 secret-path suite passes $_TS_PIN_SECRET_PATHS/$_TS_PIN_SECRET_PATHS (count pinned)" \
        _ts_suite_count secret-paths.test.ts "$_TS_PIN_SECRET_PATHS"
    check_full "safety: L2 denies hypa_read of secrets/env.fish, allows secrets/leak-patterns" \
        node --experimental-strip-types --input-type=module -e '
const { secretPathBlock } = await import(process.argv[1]);
const cwd = process.argv[2];
const deny = secretPathBlock("hypa_read", { path: "secrets/env.fish" }, cwd);
const allow = secretPathBlock("hypa_read", { path: "secrets/leak-patterns" }, cwd);
const shell = secretPathBlock("hypa_shell", { command: "cat secrets/env.fish" }, cwd);
const sane = deny && deny.block === true && /^secret-path: blocked/.test(deny.reason);
process.exit(sane && allow === null && shell === null ? 0 : 1);
' "$_EXT/lib/secret-paths.ts" "$DOTFILES"
else
    _skip "safety: L2 secret-path suite passes $_TS_PIN_SECRET_PATHS/$_TS_PIN_SECRET_PATHS (count pinned)" \
        "node build lacks --experimental-strip-types TS support (need v23+ or TS-compiled build)"
    _skip "safety: L2 denies hypa_read of secrets/env.fish, allows secrets/leak-patterns" \
        "node build lacks --experimental-strip-types TS support (need v23+ or TS-compiled build)"
fi

# L4 — the publish guard. The message names the rule or the variable and never the
# matched value; that is the whole point, because the value is already in context.
check_has "safety: L4 block template names the rule, never the matched value" \
    'publish-guard: blocked — outgoing text matches' "$_EXT/lib/publish-scan.ts"
check_has "safety: L4 asks the scanner to redact its own report" \
    '"--redact"' "$_EXT/publish-guard.ts"
check_has "safety: L4 hooks the web tools (their arguments leave the host)" \
    'fetch_content' "$_EXT/publish-guard.ts"
# The identifier corpus (secrets/leak-patterns) belongs to .githooks/pre-commit and
# the leak-patterns scan above: it names internal hosts and customer identifiers, not
# credential shapes, so L4 must not quietly become a second owner of it.
check_not "safety: L4 does not borrow the pre-commit identifier corpus" \
    'leak-patterns' "$_EXT/publish-guard.ts"
check_not "safety: L4's pure core does not borrow the identifier corpus either" \
    'leak-patterns' "$_EXT/lib/publish-scan.ts"

# L3 — cc-safety-net. Its config and rules are TRACKED in base/cc-safety-net, and
# written out as REAL files by bootstrap (_ensure_ccsn_config) — never stowed: the
# loader opens the policy with O_NOFOLLOW and a symlink makes the whole user scope
# inert. Rulebooks are pinned to a commit: a floating `#main` means the rules that run
# are whatever upstream pushed that morning.
_CCSN_BASE="$DOTFILES/base/cc-safety-net/.cc-safety-net"
_CCSN_RULE="$_CCSN_BASE/rules/rule.json"
_CCSN_PROJ="$DOTFILES/.cc-safety-net/rules/rule.json"
_CCSN_BOOK="$DOTFILES/.cc-safety-net/rules/dotfiles-rules/rulebook.json"
check "safety: L3 user config ships in base/cc-safety-net (tracked source, reviewable)" \
    test -f "$_CCSN_RULE"
# The user rule config DECLARES "hypa_shell" as a command tool. Measured 2026-12 on
# 2.8.1's pi adapter: the adapter routes an unknown tool name down its `unknown` path,
# and the core then promotes a name found in `command_tools` to a real command
# invocation — so `hypa_shell` + `terraform destroy` blocks (probe, docs/AGENT-SAFETY
# L3). The declaration is load-bearing, not intent: it is the only thing that makes a
# `hypa_*` call a command, and it is what a non-pi adapter would read.
check_has "safety: L3 declares the hypa shell tool (its promotion to a command)" \
    '"hypa_shell"' "$_CCSN_RULE"
# Kubernetes has no official rulebook — the catalogue is terraform, aws, gcloud and
# azure — so the destructive subset lives in a LOCAL book. Assert the source stays
# declared: a `rule update` or a hand edit that drops it silently unguards kubectl,
# which is how the deletion of L2's KUBECTL verb table went unnoticed the first time.
check_has "safety: L3 declares the local kubectl rulebook (no official one exists)" \
    '"kubectl"' "$_CCSN_RULE"
# Magpie's provider store holds both OpenCode keys; the user policy adds it (and
# its automatic .bak sibling) to secret_protection.deny_paths, so the shell
# analyzer refuses reads even after `cd` or inside a Python -c string. The policy
# is proposal-only for agents; check.sh asserts the tracked source and the
# library's decision, not a live edit.
check "safety: L3 policy denies magpie's provider store and its backup" \
    python3 -c '
import json, sys
paths = json.load(open(sys.argv[1])).get("secret_protection", {}).get("deny_paths", [])
want = {"~/.config/magpie/providers.json", "~/.config/magpie/providers.json.bak"}
sys.exit(0 if want.issubset(paths) else 1)
' "$_CCSN_BASE/policy.json"
check_not "safety: L3 pins its rulebooks (no floating #main/#master/#HEAD)" \
    '#\((main|master|HEAD)\)' "$_CCSN_RULE"
check_not "safety: L3 project rules pin their rulebook too" \
    '#\((main|master|HEAD)\)' "$_CCSN_PROJ"
check "safety: every L3 rulebook ref is pinned to a 40-hex commit" \
    python3 -c "
import json, re, sys
# A bare name is a LOCAL source (kubectl, dotfiles-rules) and needs no pin; only a
# remote owner/repo#ref/name does.
bad = []
for path in sys.argv[1:]:
    try:
        refs = json.load(open(path)).get('rules', [])
    except Exception as exc:
        bad.append('%s: %s' % (path, exc))
        continue
    for ref in refs:
        if '#' in ref and not re.search(r'#[0-9a-f]{40}/[a-z0-9-]+\$', ref):
            bad.append('%s: %s' % (path, ref))
if bad:
    sys.stderr.write('\n'.join(bad))
sys.exit(1 if bad else 0)
" "$_CCSN_RULE" "$_CCSN_PROJ"
# Step 3's project rules (the L1 --no-verify bypass, forced pushes, forced adds) are
# only useful if they are shown to block, and only trustworthy if they also show what
# they let through — a rulebook of deny-everything passes half of this fixture.
check "safety: every rulebook that ships fixtures covers each rule (+ an allow case)" \
    python3 -c "
import json, sys
bad = []
for path in sys.argv[1:]:
    try:
        d = json.load(open(path))
    except Exception as exc:
        bad.append('%s: %s' % (path, exc))
        continue
    rules = {r.get('name') for r in d.get('rules', [])}
    tests = d.get('tests', [])
    blocked = {t.get('rule') for t in tests if t.get('expect') == 'blocked'}
    allows = [t for t in tests if t.get('expect') == 'allowed']
    missing = rules - blocked
    if missing:
        bad.append('%s: no blocked fixture for %s' % (path, ', '.join(sorted(missing))))
    if not rules or not allows:
        bad.append('%s: needs at least one rule and one allowed fixture' % path)
if bad:
    sys.stderr.write('\n'.join(bad))
sys.exit(1 if bad else 0)
" "$_CCSN_BOOK" "$_CCSN_BASE/rules/kubectl/rulebook.json"

# Host half of L3, skipped where the layer is not installed/stowed (CI, a fresh host).
# The package is declared in the settings template, so a host that dropped it has L3
# gone silently — the one failure mode the spec names for this layer.
_CCSN_LIVE="$HOME/.cc-safety-net"
_CCSN_PIN=$(python3 -c "
import json, sys
for p in json.load(open(sys.argv[1])).get('packages', []):
    if p.startswith('npm:cc-safety-net'):
        print(p); break
" "$DOTFILES/base/pi/.pi/agent/settings.desired.json")
# Run whenever either live file exists at all: present-but-drifted and
# present-as-a-symlink are both failures worth naming, and absence is the only
# state that means "not provisioned on this host".
if [ -e "$_CCSN_LIVE/rules/rule.json" ] || [ -L "$_CCSN_LIVE/rules/rule.json" ] \
    || [ -e "$_CCSN_LIVE/policy.json" ] || [ -L "$_CCSN_LIVE/policy.json" ]; then
    # Real files, byte-identical to the tracked source, with the vendored rulebooks.
    # A stow SYMLINK anywhere here makes the whole user scope inert — cc-safety-net
    # opens the policy with O_NOFOLLOW and then reports "Unable to access user policy
    # filesystem safely" (measured 2026-12: the same bytes as a real file read
    # Configured, as a symlink Invalid). A missing rulebook is the other failure:
    # the scope goes Invalid naming the file, and `rule tool list` still shows the
    # declared command tool, which is how a half-configured layer looks healthy.
    check "safety: the live L3 config is a real copy of base/cc-safety-net" \
        bash -c 'find "$1" -type l | grep -q . && exit 1
            diff -r --exclude=logs --exclude=compile-cache "$2" "$1" >/dev/null' \
            _ "$_CCSN_LIVE" "$_CCSN_BASE"
    # Probe C: a declared `npm:` package is auto-installed into <agent-dir>/npm. The
    # pin is only real if the INSTALLED copy matches it, or L3 runs older rules than
    # the file this repo asserts.
    _CCSN_INSTALLED=""
    for _cand in "$HOME"/.pi/agent/npm/node_modules/cc-safety-net "$HOME"/.pi/agent/npm/cc-safety-net; do
        [ -f "$_cand/package.json" ] && { _CCSN_INSTALLED="$_cand"; break; }
    done
    if [ -n "$_CCSN_INSTALLED" ]; then
        check "safety: the installed cc-safety-net matches the pinned version" \
            python3 -c "
import json, re, sys
pin = re.fullmatch(r'npm:cc-safety-net@([0-9]+\.[0-9]+\.[0-9]+)', sys.argv[1])
installed = json.load(open(sys.argv[2])).get('version')
sys.exit(0 if pin and installed == pin.group(1) else 1)
" "$_CCSN_PIN" "$_CCSN_INSTALLED/package.json"
        # Probe A, as a library call rather than a session: the layer must deny the
        # one destructive verb it is trusted for and must not deny an ordinary read
        # (deny-by-default would be a different product, and unusable).
        check_full "safety: L3 library denies 'git reset --hard' and allows 'ls'" \
            node --input-type=module -e '
import { pathToFileURL } from "node:url";
const { checkCommand } = await import(pathToFileURL(`${process.argv[1]}/dist/api.js`).href);
const deny = checkCommand({ command: "git reset --hard", cwd: process.env.HOME });
const allow = checkCommand({ command: "ls", cwd: process.env.HOME });
process.exit(deny.kind === "deny" && allow.kind === "allow" ? 0 : 1);
' "$_CCSN_INSTALLED"
        # Drive the policy through the installed library with a throwaway
        # CC_SAFETY_NET_HOME, so this asserts the shipped deny_paths and the
        # analyzer's cd/relative handling without depending on live policy apply.
        _CCSN_POLICY_TMP=$(mktemp -d)
        mkdir -p "$_CCSN_POLICY_TMP/rules"
        printf '%s\n' '{"version":1,"rules":[],"transparent_wrappers":[],"command_tools":["hypa_shell"]}' \
            > "$_CCSN_POLICY_TMP/rules/rule.json"
        cp "$_CCSN_BASE/policy.json" "$_CCSN_POLICY_TMP/policy.json"
        check_full "safety: L3 denies shell reads of magpie's provider store and backup" \
            env CC_SAFETY_NET_HOME="$_CCSN_POLICY_TMP" node --input-type=module -e '
import { pathToFileURL } from "node:url";
const { checkCommand } = await import(pathToFileURL(`${process.argv[1]}/dist/api.js`).href);
const home = process.env.HOME;
const store = `${home}/.config/magpie/providers.json`;
const deny = [
  "cd ~/.config/magpie && cat providers.json",
  `python3 -c "print(open(\x27${store}\x27).read())"`,
  `cat ${store}.bak`,
];
const ok = deny.every((command) => checkCommand({ command, cwd: home }).kind === "deny")
  && checkCommand({ command: "magpie providers", cwd: home }).kind === "allow";
process.exit(ok ? 0 : 1);
' "$_CCSN_INSTALLED"
        rm -rf "$_CCSN_POLICY_TMP"
    else
        _skip "safety: the installed cc-safety-net matches the pinned version" \
            "no installed copy under ~/.pi/agent/npm (pi install it from the settings package)"
        _skip "safety: L3 library denies 'git reset --hard' and allows 'ls'" \
            "cc-safety-net is not installed under ~/.pi/agent/npm"
        _skip "safety: L3 denies shell reads of magpie's provider store and backup" \
            "cc-safety-net is not installed under ~/.pi/agent/npm"
    fi
else
    _skip "safety: the live L3 config is a real copy of base/cc-safety-net" \
        "L3 user config is not provisioned on this host (bootstrap.sh _ensure_ccsn_config)"
    _skip "safety: the installed cc-safety-net matches the pinned version" \
        "L3 config is not stowed, so the layer is not installed on this host"
    _skip "safety: L3 library denies 'git reset --hard' and allows 'ls'" \
        "L3 config is not stowed, so the layer is not installed on this host"
    _skip "safety: L3 denies shell reads of magpie's provider store and backup" \
        "L3 config is not stowed, so the layer is not installed on this host"
fi

# L0 — no credential is exported at shell startup. Two halves, because either alone is
# a prose pin: (a) the static guarantee that `source secrets/env.fish` never comes back
# into a STARTUP file, and (b) a behavioural probe that a clean login shell exports
# none of the names that file defines (printed names only, never values).
# L0's other half, now that a workstream window is an ordinary shell: nothing may forward
# the values into a tmux server or a window any more (the old spawn path used `tmux -e`),
# and `creds` must stay one-shot — a child fish that EXECs, so nothing lands in the calling
# shell. Together these are what makes the settled §5 answer quotable without an asterisk.
check_not "safety: nothing forwards a credential into a tmux server or window" \
    'secrets/env\.fish|tmux -e ' "$DOTFILES/base/tmux/.config/tmux/tmux.conf"
check_has "safety: creds execs in a child fish (one-shot, never an export)" \
    'command fish --no-config -c.*exec \$argv' "$DOTFILES/base/fish/.config/fish/config.fish"
# A git-crypt-locked store is readable ciphertext: name the lock rather than hand
# fish binary as code. Fake store under a throwaway HOME, no real values read.
if command -v fish >/dev/null 2>&1; then
    check_full "safety: creds names a locked store instead of sourcing ciphertext" \
        bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
            mkdir -p "$d/dotfiles/secrets"
            printf "\0GITCRYPT\0\n" >"$d/dotfiles/secrets/env.fish"
            HOME="$d" fish --no-config -c "source $1; creds" 2>&1 >/dev/null | grep -q "git-crypt locked"' \
        _ "$FISH_CFG"
else
    _skip "safety: creds names a locked store instead of sourcing ciphertext" \
        "fish is not installed on this host"
fi
check_not "safety: L0 — config.fish never sources the secrets file at startup" \
    '^[[:space:]]*[^#]*source[[:space:]]+[^ ]*secrets/env\.fish' "$FISH_CFG"
_l0_confd=$(grep -lE '^[[:space:]]*[^#]*source[[:space:]]+[^ ]*secrets/env\.fish' \
    "$DOTFILES"/base/fish/.config/fish/conf.d/*.fish 2>/dev/null || true)
[[ -n "$_l0_confd" ]] && printf '      %s\n' "$_l0_confd"
check "safety: L0 — no conf.d file sources the secrets file at startup" \
    test -z "$_l0_confd"
_L0_SECRETS="$DOTFILES/secrets/env.fish"
if [ ! -r "$_L0_SECRETS" ] || head -c 16 "$_L0_SECRETS" 2>/dev/null | grep -aq GITCRYPT; then
    _skip "safety: L0 — a clean login shell exports no secret name" \
        "secrets/env.fish is locked/absent (git-crypt unlock runs the behavioural probe)"
elif ! command -v fish >/dev/null 2>&1; then
    _skip "safety: L0 — a clean login shell exports no secret name" \
        "fish is not installed on this host"
else
    check_full "safety: L0 — a clean login shell exports no secret name" bash -c '
        names=$(sed -nE "s/^[[:space:]]*set[[:space:]]+-[A-Za-z]*x[A-Za-z]*[[:space:]]+([A-Za-z_][A-Za-z0-9_]*).*/\1/p" "$1" | sort -u)
        [ -n "$names" ] || exit 1
        exported=$(env -i HOME="$HOME" PATH="$PATH" TERM=dumb fish -l -c env 2>/dev/null \
            | sed -n "s/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p")
        leak=$(printf "%s\n" "$exported" | grep -xF "$names" || true)
        [ -z "$leak" ] || { printf "      exported at startup: %s\n" "$leak" >&2; exit 1; }
    ' _ "$_L0_SECRETS"
fi

# ── Agent upgrade routine (deliberate) ───────────────────────────────────────
# pi and claude install themselves (sections above), but bootstrap must NOT
# upgrade them.  An upgrade swaps the harness under the prompts this repo ships,
# so it has to be paired with the pi-smoke / PROMPT-EVAL pass
# that only a human can judge.  `agents-update` is that deliberate pairing; the
# tombstones below keep a forced update from creeping back into bootstrap.
# They match invocation lines only — prose about updating starts with '#', so a
# comment saying "upgrades live in agents-update" cannot trip them.
section "Agent upgrade routine (deliberate)"

check_not "bootstrap: no forced pi upgrade (deliberate, not a bootstrap step)" \
    '^[[:space:]]*pi (update|upgrade)' "$DOTFILES/bootstrap.sh"

check_not "bootstrap: no forced claude upgrade (deliberate, not a bootstrap step)" \
    '^[[:space:]]*claude (update|upgrade)' "$DOTFILES/bootstrap.sh"

# magpie's auto-update is pinned off in the template, so a forced update in
# bootstrap is the same regression class as pi/claude above: agents-update owns it.
check_not "bootstrap: no forced magpie update (agents-update owns it)" \
    '^[[:space:]]*magpie update' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: shared _ensure_self_managed helper defined" \
    '^_ensure_self_managed\(\)' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_pi delegates to the shared helper" \
    '_ensure_self_managed pi' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: ensure_claude delegates to the shared helper" \
    '_ensure_self_managed claude' "$DOTFILES/bootstrap.sh"

check_has "bootstrap: the skip message names the upgrade path" \
    'upgrade: agents-update' "$DOTFILES/bootstrap.sh"

_AGENTS_UPDATE="$DOTFILES/base/fish/.config/fish/functions/agents-update.fish"
check "agents-update: function exists in base/fish" \
    test -f "$_AGENTS_UPDATE"
if command -v fish >/dev/null 2>&1; then
    check "agents-update: parses (fish -n)" \
        fish -n "$_AGENTS_UPDATE"
fi
check_has "agents-update: updates pi via its own updater" \
    'pi update --self' "$_AGENTS_UPDATE"
check_has "agents-update: updates Claude Code via its own updater" \
    'claude update' "$_AGENTS_UPDATE"
# PiG has no `update` subcommand, so mise is its only updater and `--bump` is what
# rewrites the pinned line in the (tracked, stowed) config.toml — the version move
# arrives as a reviewable diff instead of floating with every `mise upgrade`. The
# old refusal (`test "$variant" = pig`) is gone because it is no longer true of the
# target: under PiG `pi` IS the harness mise just bumped.
check_has "agents-update: bumps the PiG pin through mise (--bump, the reviewable diff)" \
    "mise upgrade --bump 'github:MichaelKinsy/PiG'" "$_AGENTS_UPDATE"
check_not "agents-update: the old 'refuses to self-update under pig' branch is gone" \
    'test "\$variant" = pig' "$_AGENTS_UPDATE"
check_not "agents-update: no vendored pin left to compare" \
    '@ pi ' "$_AGENTS_UPDATE"
check_has "agents-update: names the smoke eval a harness move owes" \
    'pi-smoke' "$_AGENTS_UPDATE"
# magpie's auto-update is pinned off in its template, so it updates deliberately
# here, reports the version move, fails soft offline, and joins `moved` so the
# same pi-smoke / PROMPT-EVAL pass fires for the serving binary.
check_has "agents-update: runs magpie update deliberately" \
    'if not magpie update' "$_AGENTS_UPDATE"
check "agents-update: captures magpie version before and after" \
    bash -c 'test "$(grep -cF -- "magpie --version" "$1")" -ge 2' _ "$_AGENTS_UPDATE"
check_has "agents-update: reports a failed magpie update softly (offline)" \
    'magpie update failed.*offline' "$_AGENTS_UPDATE"
check "agents-update: a magpie version move joins the moved list (feeds pi-smoke)" \
    python3 -c '
import sys
s = open(sys.argv[1]).read()
if "set -a moved \"magpie $magpie_before -> $magpie_after" not in s or "pi-smoke" not in s:
    sys.exit("magpie move does not feed the moved list / pi-smoke report")
' "$_AGENTS_UPDATE"

# The extension is not a copy any more: it resolves pi's own example from the
# active release at load time, which is what dropped the re-vendor ritual.  Both
# halves are asserted — resolves the release, and carries no vendored header.
check_has "pi: subagent extension loads from the active pi release" \
    'current-version' "$DOTFILES/base/pi/.pi/agent/extensions/subagent/index.ts"
check_not "pi: subagent extension is not a vendored copy" \
    'Vendored from pi examples' "$DOTFILES/base/pi/.pi/agent/extensions/subagent/index.ts"

# The counters are only readable next to what produced them, and a baseline that
# cannot name its prompt or harness is what made the 2026-10-09 numbers useless.
check_has "pi-smoke: stamps harness provenance into the outdir" \
    'provenance\.txt' "$DOTFILES/pi-smoke.sh"

check_has "pi-smoke: stamps the prompt identity (words + hash)" \
    'prompt       APPEND_SYSTEM' "$DOTFILES/pi-smoke.sh"

# Measured 2026-11-05: the provider answered 429/overloaded for 12 of 30 arm-B runs, and
# the summarizer counted each as an ordinary "0 edits" run — trivial read as 6/10 when
# all six answered runs made their one edit. A run that never got an answer is an
# infrastructure failure, not a prompt result: excluded, and shouted about.
#
# A behavioural self-test, not a grep pin: a pin on the word "auto_retry_end" still
# passes if both functions are deleted and the comment above them survives. The fixtures
# cover three classes — retries exhausted, an empty answer with no retry event (the hard
# error the first cut of this classifier missed), and a valid run — and require the
# valid run's tool call to be counted exactly once.
check_full "pi-smoke: classifier self-test (retries exhausted, empty answer, valid run)" \
    env PI_SMOKE_SELFTEST=1 bash "$DOTFILES/pi-smoke.sh"

# --append-system-prompt REPLACES discovery of APPEND_SYSTEM.md (pi's resource-loader),
# so the prompt stamp above names a file the model never saw unless the override is
# stamped too. Without this, a flagged run's numbers are unattributable.
check_has "pi-smoke: stamps the override prompt when one is pinned" \
    'override     ' "$DOTFILES/pi-smoke.sh"
check_has "pi-smoke: a missing override file warns instead of vanishing" \
    'none of the prompt stamps above describe what ran' "$DOTFILES/pi-smoke.sh"



# Generic form of the same trap, so the next new own-file cannot slip through.
# Covers completions/ as well as conf.d/ and functions/: the .gitignore is an
# ALLOWLIST, so a new own-file in any of them is silently ignored and never
# committed. This test was on functions/ only until conf.d/mise.fish fell straight
# into it — same trap, one directory over — and completions/ was the third: its
# pattern was `completions/` (a DIRECTORY, which git cannot re-include from) rather
# than `completions/*`, so the negation below it did nothing.
check "fish: no own function, conf.d or completion file is untracked or ignored (allowlist trap)" \
    bash -c "cd '$DOTFILES' && test -z \"\$(git ls-files --others --exclude-standard base/fish/.config/fish/functions/ base/fish/.config/fish/conf.d/ base/fish/.config/fish/completions/; git ls-files --others --ignored --exclude-standard base/fish/.config/fish/functions/ base/fish/.config/fish/conf.d/ base/fish/.config/fish/completions/)\""

# The pin list is a file the owner edits by hand, and the first cut of this
# rewrite truncated it: a failed filter left an empty temp file and the mv ran
# anyway. One case is enough — comments and the other pins survive, the target
# appears exactly once, the new source lands, the old one is gone.
check "skills-add: the pin rewrite keeps comments and the other pins" \
    bash -c 'd=$(mktemp -d); trap "rm -rf \"$d\"" EXIT
        f="$d/pins"
        printf "# header\n# another\narchify\told.source\ngrill-me\tmattpocock/skills\n" > "$f"
        SRC="$1" PINS="$f" fish -c "source \$SRC; __skills_set_pin \$PINS archify archify.si" >/dev/null 2>&1 || exit 1
        grep -qx "# header" "$f" || exit 1
        grep -qx "# another" "$f" || exit 1
        grep -q "^grill-me" "$f" || exit 1
        test "$(grep -c "^archify" "$f")" -eq 1 || exit 1
        grep -q "archify.si" "$f" || exit 1
        ! grep -q "old.source" "$f"' _ "$DOTFILES/base/fish/.config/fish/functions/__skills_set_pin.fish"

# fish autoloads a function ONLY from a file named after it. A helper defined
# inside another function's file is therefore an unknown command until that file
# happens to be sourced — how the (since retired, now workbench/scripts/auth.sh)
# work-login called three helpers that existed only after work-status had run in
# the same shell, silently probing nothing. Any
# `__helper` a functions/ file calls must be defined in that file, or have its own
# <helper>.fish somewhere in a functions dir.
_autoload_bad="$(python3 - "$DOTFILES" <<'PY'
import os, re, subprocess, sys
root = sys.argv[1]
tracked = [f for f in subprocess.run(['git', '-C', root, 'ls-files', '*/functions/*.fish'],
           capture_output=True, text=True).stdout.split('\n') if f]

def strip_comments(t):
    out, q, c = [], None, False
    for ch in t:
        if c:
            if ch == '\n':
                c = False; out.append(ch)
        elif q:
            if ch == q: q = None
            out.append(ch)
        elif ch in '\'"': q = ch; out.append(ch)
        elif ch == '#': c = True
        else: out.append(ch)
    return ''.join(out)

body = {f: strip_comments(open(os.path.join(root, f), errors='ignore').read()) for f in tracked}
defined = {f: set(re.findall(r'^[ \t]*function[ \t]+([^ \t\r\n;]+)', b, re.M)) for f, b in body.items()}
where = {n: f for f, ns in defined.items() for n in ns}
autoloadable = {os.path.basename(f)[:-5] for f in tracked}
for f, b in body.items():
    for name in sorted(set(re.findall(r'(?<![\w./-])(__[A-Za-z0-9_]+)(?![\w./-])', b))):
        if name in defined[f] or name in autoloadable:
            continue
        owner = where.get(name)
        print(f"{f}: calls '{name}'" + (f" — defined only in {owner}, so it is missing until that file is sourced" if owner else " — defined nowhere in a functions dir"))
PY
)"
[[ -n "$_autoload_bad" ]] && printf '      %s\n' "$_autoload_bad"
check "fish: every cross-file __helper is autoloadable (one function per file)" \
    test -z "$_autoload_bad"

# ══════════════════════════════════════════════════════════════════════════════
# FIX PINS — one per finding from the 2026-11-20 repo audit. Each pin fails if
# the fix is reverted, and names the failure it prevents.
# ══════════════════════════════════════════════════════════════════════════════
section "Audit fixes (2026-11-20)"

# A fresh Mac runs `bash bootstrap.sh` with /bin/bash 3.2, where a bash-4
# associative array is a parse-time crash halfway through a privileged run.
check_not "bootstrap.sh: no bash-4 associative arrays (fresh macOS has bash 3.2)" \
    '^[[:space:]]*declare -A' "$DOTFILES/bootstrap.sh"
# A key path the user named but that cannot be read must be an error, not a
# silent fall-through to the interactive prompt.
check_has "bootstrap.sh: a set-but-unreadable DOTFILES_KEY is reported" \
    'DOTFILES_KEY is set but is not a readable file' "$DOTFILES/bootstrap.sh"
# /etc/wsl.conf is root-owned and hand-tuned on real machines: keep the old one.
check_has "bootstrap.sh: /etc/wsl.conf is backed up before it is replaced" \
    'wsl.conf.bak-' "$DOTFILES/bootstrap.sh"

# The Windows-side SSH dir is shared with the Windows user; never wipe it.
check_has "up.sh: rescues a hand-edited Windows ssh config.d before the copy" \
    'config.d.bak-' "$DOTFILES/os/wsl/up.sh"
# A renamed/imported WSL distro must not leave a dead default terminal profile.
check_has "up.sh: VSCodium profile distro comes from WSL_DISTRO_NAME" \
    'WSL_DISTRO_NAME' "$DOTFILES/os/wsl/up.sh"
check_has "vscodium settings: WSL terminal profile is a placeholder, not a distro" \
    '__WSL_DISTRO__' "$DOTFILES/os/wsl/windows/vscodium/settings.json"

# `^\+` alone matched the '+++ b/<path>' header, so a clean file whose NAME held a
# stem was blocked. Start the scan at the first hunk header instead.
check "pre-commit: leak scan starts at the hunk header (no filename hit)" \
    grep -qF "sed -n '/^@@/,\$p'" "$DOTFILES/.githooks/pre-commit"

# A crashed agent leaves its socket file behind; ssh-agent then refuses to bind
# and the dead path gets exported, silently breaking every ssh.
check_has "ssh-agent.fish: a proven-dead socket is removed before starting" \
    'rm -f "\$AUTH_SOCK"' "$DOTFILES/base/fish/.config/fish/conf.d/ssh-agent.fish"
# Without a controlling terminal `tty` prints 'not a tty', and that became GPG_TTY.
check_has "config.fish: GPG_TTY is only set when a terminal is attached" \
    'if test -t 0' "$DOTFILES/base/fish/.config/fish/config.fish"
check "config.fish: GPG_TTY is not exported unconditionally" bash -c \
    '! grep -qE "^set -gx GPG_TTY" "$1"' _ "$DOTFILES/base/fish/.config/fish/config.fish"

# `sed -i ''` is BSD-only: on GNU sed the digest rewrite never ran, yet the
# function still printed 'digests updated'.
check_not "tt.fish: no BSD-only in-place sed (GNU sed silently no-ops)" \
    "sed -i ''" "$DOTFILES/base/fish/.config/fish/functions/tt.fish"
# Pin the REWRITE, not any `string replace` (the digest *extraction* already used
# one before this fix, so matching that would pass on a revert). grep -F: the
# pattern is fish source, not a regex.
check "tt.fish: digests are rewritten fish-natively, not by sed" \
    grep -qF "string replace -r '(TT_BACKEND_IMAGE=" "$DOTFILES/base/fish/.config/fish/functions/tt.fish"
# $frontend_port was defined nowhere, so `tt up` always printed 13000.
check_not "tt.fish: no undefined frontend_port variable" \
    'set -l fp \$frontend_port' "$DOTFILES/base/fish/.config/fish/functions/tt.fish"
# A failed compose printed a green tick.
check_has "tt.fish: a failed compose call is reported, not celebrated" \
    'if not __tt_compose' "$DOTFILES/base/fish/.config/fish/functions/tt.fish"

# fish treats an empty value as set, so an early failed lookup poisoned the cache.
check_has "wsl.fish: the Windows path cache only stores a non-empty result" \
    'test -n "\$_localappdata"' "$DOTFILES/base/fish/.config/fish/conf.d/wsl.fish"
check_has "wsl.fish: the WSL guard does not fork uname on every shell" \
    'set -q WSL_DISTRO_NAME' "$DOTFILES/base/fish/.config/fish/conf.d/wsl.fish"

# pipefail + a grep that matched nothing killed the whole status script; the
# substring filter also hid real addresses like 192.168.127.5.
check_not "tmux-status: the address filter is not a substring match" \
    "grep -vE '127|172'" "$DOTFILES/base/tmux/bin/tmux-status"
# The runtime smoke check cannot see the Linux branch on a Mac; pin the guard that
# makes an all-filtered list a blank segment instead of a failure.
check "tmux-status: an all-filtered address list does not fail the segment" \
    grep -qF '|| true' "$DOTFILES/base/tmux/bin/tmux-status"
# Dead binding: C-a last-window replaced it three lines later.
check_not "tmux.conf: no dead C-a send-prefix binding" \
    '^bind C-a send-prefix$' "$DOTFILES/base/tmux/.config/tmux/tmux.conf"
check_has "tmux.conf: send-prefix is still reachable on its own key" \
    'a send-prefix' "$DOTFILES/base/tmux/.config/tmux/tmux.conf"
# The comment pointed at a binding that no longer does that job.
check_not "sesh.toml: the comment does not claim C-o does zoxide filtering" \
    'zoxide query -l --base-dir' "$DOTFILES/base/sesh/.config/sesh/sesh.toml"

# SUMMARY
# =============================================================================
printf '\n%b%s%b\n' "$(_c "$BLD")" \
    "── Results ────────────────────────────────" "$(_c "$RST")"

_profile_report

printf '  %b✓%b %-3d passed\n'  "$C_GRN" "$C_RST" "$PASS"
printf '  %b✗%b %-3d failed\n'  "$C_RED" "$C_RST" "$FAIL"
[[ $SKIP -gt 0 ]] && \
printf '  %b○%b %-3d skipped\n' "$C_YLW" "$C_RST" "$SKIP"
# Deferred is its OWN bucket, never folded into passed or skipped-with-needs: the
# count says how much of the suite this run did not execute.
[[ $DEFERRED -gt 0 ]] && \
printf '  %b○%b %-3d behavioural checks deferred (CHECK_FULL=1 or CI runs them)\n' \
    "$C_YLW" "$C_RST" "$DEFERRED"

if [[ ${#FAILED[@]} -gt 0 ]]; then
    printf '\n%bFailed tests:%b\n' "$(_c "$BLD")" "$(_c "$RST")"
    for f in "${FAILED[@]}"; do
        printf '  %b✗%b %s\n' "$(_c "$RED")" "$(_c "$RST")" "$f"
    done
fi

echo ""
[[ $FAIL -eq 0 ]]
