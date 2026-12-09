<!-- Capture tier: TODO.md (analysis done, knock-off). See AGENTS.md §capture-tiers. -->

# TODO — open/deferred work

This file tracks only genuine open or deferred work; completed fixes were
removed — full implementation history lives in git. Shared-core behavior
(`base/`) is validated by `./check.sh`; run it before committing.

## Open — agent safety: the stack landed, the verification did not

Landed on `safety/pigg-mvs` (`e2cb4f3`, refactor `1b286c5`); spec is
`docs/AGENT-SAFETY.md`. What is still owed, in order:

- [x] **L2's infra write gate is deleted (2026-12).** cc-safety-net enforces the same
  CLIs on `hypa_shell` as on `bash`, measured through the real pi adapter:
  `terraform destroy`, `aws s3 rm s3://…` and `gcloud projects delete` block, while
  `terraform plan` and `ls` pass, and a script body is read (`sh /tmp/probeA.sh`
  blocks; `cat x | sh` is refused as unverifiable). The prerequisite was not obvious:
  the user policy had been inert because cc-safety-net opens it `O_NOFOLLOW` and it
  was stowed as symlinks. `bootstrap.sh` now writes real files
  (`_ensure_ccsn_config`), the four official rulebooks are vendored under
  `base/cc-safety-net` alongside a LOCAL kubectl book — the catalogue has none, so
  deleting L2's `KUBECTL` verb table briefly left `kubectl delete namespace`
  allowed; that is closed and `check.sh` now pins both the source and its fixtures.
  `ccsn doctor` reports both scopes `Configured` with 57 effective rules. Cost
  accepted: no in-session approve step — `terraform destroy` is a run-it-yourself
  operation (§4.1). Only the secret-path gate remains custom code.

- [x] **Two former owner decisions, both settled.** (a) L3 agent reads of `secrets/`:
  denied since 2026-11-16 by the L2 secret-path gate. (b) Credential forwarding into a
  workstream: `creds` per command, nothing forwarded, since 2026-11-18 — the reasoning
  and the checks are in `docs/AGENT-SAFETY.md` §5.
- [ ] **Interactive probes** (cannot run non-interactively): PiG TUI
  `ctx.ui.confirm` renders the full armed command; a PiG session resumes under
  `pi` and vice versa. *(The live L3 firing on `hypa_shell` is closed — probe F.)*
- [ ] **Default flip** (`pi-use pig`) — only after 14 green days on all three
  hosts. `~/dotfiles` is green here; x13yg2/x1eg2 untested and still running
  ZoroSpace/pig (remove it there first: `rm "$(command -v pig)"`).
- [ ] **Remaining falsifiers** if any regress: throwing `tool_call` handler
  letting the call run; sessions unreadable across harnesses; `@version` pins
  ignored at install time; no working TUI confirm.
- [ ] **Shared mode is only guaranteed inside fish.** `PIG_USE_PI_DIRS=1` comes
  from `conf.d/pig.fish`, so `pi` launched from bash/cron/launchd runs PiG
  *unshared*: `~/.pig/agent` appears, settings and extensions are absent, and the
  first symptom is a 401 (no auth) rather than an error. `pi-use status` prints
  `degraded:`, and check.sh fails on the reappearance of `~/.pig/agent`, but
  nothing prevents it. Two options, decide once: symlink `~/.pig/agent` →
  `~/.pi/agent` (mechanical, at the cost of the spec's "never merge" line) or keep
  the conf.d export and accept the gap (current state).
- [ ] **One "flag eats the next token" rule, three copies** in
  `base/pi/.pi/agent/extensions/lib/publish-targets.ts`: the tokenizer
  (`VALUE_FLAGS`, ~L284), `resolveCli` (`GLOBAL_VALUE_FLAGS`, ~L738) and the
  argument walk (`takesNext`, ~L666, a union of four flag sets). They already
  disagree; today that only over-scans, so it is a maintenance seam, not a live
  hole. Merge into one `takesValue(flag, publishKey)` helper — roughly 10 lines
  lighter. Trigger: the next time a value-taking flag is added, or a publish
  shape is missed.

## Open — pi-bolt is the default `pi` binary (landed on mbpm3 2026-11-05)

- [ ] **Migrate x13yg2 and x1eg2.** Both are WSL hosts, unreachable from mbpm3.
  On each: `git pull` → `bash check.sh` (green) → `bash bootstrap.sh` in a real
  terminal (it installs pi-bolt and converges the unrecorded variant; non-TTY
  `sudo -v` aborts, AGENTS.md) → `pi-use status` → `pi -p --no-session "Reply OK"`
  → `bash check.sh` again.
  x13yg2 has **recorded** the pig variant (`~/.pi/agent/pi-variant`), which
  bootstrap deliberately leaves alone — and the binary behind that link is the
  *other* Go rewrite, **`ZoroSpace/pig`** (bare version; it reports `1.4.0`
  there). It has **no extension system** (`-e file.ts` validates the path, then
  runs nothing), so that host has been running without the safety extensions and the
  rest of the stack. Two steps, in this order:
  1. `pi-use bolt` (or `pi-use pi`) — the flip is what matters; it is recorded
     back in `~/.pi/agent/pi-variant`, so bootstrap can no longer reset it.
  2. Remove the go-installed impostor so `pi-use pig` can only ever find the real
     one: `rm "$(command -v pig)"` (i.e. `~/go/bin/pig`), then `mise uninstall go`
     if nothing else needs the toolchain. Verify with `pig version` → **not
     found** before PiG is provisioned, then a `pig: 0.9.0` + `upstream pi: …`
     pair once it is. A bare `--version` no longer separates the two binaries:
     PiG 0.9 prints a bare version itself.
  The eventual flip target on every host is **PiG** (`MichaelKinsy/PiG`, shared
  `~/.pi/agent` via `PIG_USE_PI_DIRS=1`), never the binary that is there now.
  `pig version`'s `upstream pi:` line is how you tell them apart (the impostor
  has no such surface), and it is also why a "why do
  tool rows look different on x13yg2" hunt went through pi version/theme/tmux/
  Alacritty before anyone checked which BINARY was running: any styling or
  behavioural difference between hosts is a variant question first — run
  `pi-use status` there before diagnosing the difference as config.
- [x] **Re-baselined the prompt eval under bolt (2026-11-05).** Table +
  readings are in `docs/PROMPT-EVAL.md`; both resume mechanisms (`-c` and
  `--session-id`, i.e. `pwt` pins) verified across the 1.4.0/1.5.0 skew. Left
  open as a follow-up: loop's per-run shell tail (2 2 3 6 2) wants n=10 before any
  prompt tuning — n=5 cannot separate it from the 1.2.0 baseline.
- [x] **Delete the leftover pig state on mbpm3 — DONE (verified 2026-11-06).**
  `~/.pig-removed-20261105` no longer exists and no pig state remains anywhere in
  `$HOME`; the mise `go:` toolchain and pig install were uninstalled earlier. Nothing
  references it (`pi-use status` reports the bolt variant). That was **ZoroSpace/pig**
  state — the binary it removed was the impostor, not PiG. `~/.pig` itself is PiG's
  SDK/Piglet cache and is never "cleaned up" as duplicate config (GOTCHAS §pi).
- [ ] **Drop the `hy4-flash` row from `base/pi/.pi/agent/models.json` once PiG
  catches up.** PiG 0.9.0 carries pi 1.7.0's bundled catalog, which lists
  `hy4-flash-free` (retired server-side) and not `hy4-flash`, so
  `--model opencode-go/hy4-flash` fuzzy-matched onto the dead id and the plan
  answered 400; `reviewer.md` pins it, so every such subagent failed in PiG
  sessions. The `models[]` entry adds the row back (`c54fb1e`). Delete it when
  `pig version`'s `upstream pi:` line reports 1.8.0 or later, because 1.8.0 ships
  the row itself: `pi --list-models hy4` before and after, then `bash check.sh`.
- [ ] **`secrets/env.fish` is uncommitted** (git-crypt'd, 930→1143 bytes): left
  for the owner to review and commit with the repo unlocked. Never bundle it with
  code commits.
- [ ] **`creds` has the locked-store gap that `web-search-key` now guards (measured
  2026-11-21).** `test -r` passes on git-crypt ciphertext, so `creds <cmd>` sources
  binary as fish and silently sets nothing; the getter refuses on the `GITCRYPT` header
  before sourcing. Same one-line check, in `base/fish/.config/fish/config.fish:13`.

## Open — active bug

- [x] **`pwt` hook test is nondeterministic (found 2026-10-23, same session it
  landed) — UNCONFIRMED-GONE 2026-11-06.** The fixed `sleep 0.5` after the hook call
  was removed (the hook ends in `exec`, so it is synchronous, and the sleep waited on
  nothing). Evidence: 35 of 35 full suite runs green afterwards, and a no-op mutant of
  the hook still fails the assertion. That number does not PROVE the flake is gone: it
  was seen once, and 35 runs against an unknown rate is weak. Falsifier: any red run of
  THIS assertion reopens the entry; do not re-add the sleep as a cure. The history below
  is kept because it shows how the fix was reached. `check.sh`'s "pwt: the post-restore hook revives a pane whose SAVED title
  was pi's" passed, then failed, then passed again across three consecutive runs of
  UNCHANGED code (`651 passed / 0 failed` ↔ `650 passed / 1 failed`); the only edit
  between runs was doc-only. So the suite's green summary is a coin-flip on this
  assertion, which is worse than no assertion (AGENTS.md warns about exactly this).
  Hypothesis (UNVERIFIED): a fixture race — the demo8 pane is created and the hook run
  immediately after, and `__pwt_revive_panes` requires a SETTLED idle shell
  (`ps -o comm=` is a shell with no children), while `_rv_hook` also points
  `XDG_CONFIG_HOME` at an empty temp dir, so `fish -c 'pwt revive …'` may not autoload
  `pwt` at all in some runs. The flake is in the ASSERTION, not the product code, so
  the change set ships with it open — but characterize it before trusting a green
  summary: run the block under `bash -x` a few times, capture the hook's `hook-out`,
  and either settle the pane deterministically before the hook or make the assertion
  poll a bounded interval. Next action: reproduce with `_rv_hook`'s output preserved.
  **Partial (2026-11-05): the SIBLING assertion — "pwt: the hook honours
  @resurrect-dir (no PWT_RESURRECT_DIR seam)" — failed deterministically and is
  fixed; it was not a pane race but a sandboxed `HOME` breaking mise's `tmux` shim
  (GOTCHAS §pi). Do not conflate the two again: that one failed 100% of runs from this
  repo's cwd and passed 100% from another, which is the mise signature, while demo8
  (real `HOME`, so no shims involved) has never been reproduced on demand. Demo8's
  race hypothesis above still stands and is still unproven — and it is now the only
  unexplained one in the block. One thing the fix buys: `_rv_path` now carries the
  real tool dirs into BOTH hooks, so a future demo8 failure categorically exonerates
  mise (structurally — `_rv_hook` never overrides `HOME` — not merely statistically).**

- [x] **Moot — pwt removed 2026-11-18.** A workstream pane is a plain shell now, which
  resurrect restores itself; the revive machinery and its post-restore hook went with it.
  (Was: pwt workstream windows do not survive a tmux-resurrect restore, found
  2026-10-22).** `C-r` brings the sessions, windows and layout back, but a worktree
  window is a bare shell: resurrect records no command for a pane whose pid IS pi
  (its save strategy reads the pane pid's CHILDREN), no `@user` options are saved, and
  the pi pane title it does restore (`π -` when this was found; the `pwt-pi-titles`
  set today, which also carries `Pi-Bolt - `) is a lie that `pi-only` believed — so
  `C-w` → enter either jumped to the shell or opened a second window and orphaned the
  first. Identity is recoverable from the path (`<root>/__worktrees/<slug>`).
  **Landed** (owner chose the auto-hook ON): `pwt revive [--dry-run] <dir>…` +
  `__pwt_revive`/`__pwt_revive_panes` in `base/fish/.config/fish/functions/pwt.fish`,
  adoption on the `pwt <slug>` path (panel `enter` runs it), the resurrect hook script
  `base/tmux/bin/pwt-revive-restored` wired via `@resurrect-hook-post-restore-all` with
  `@pwt_revive` as a kill switch, docs in PWT.md (now `docs/WT.md`), and behavioural + static
  assertions in `check.sh` (private socket, stub pi, restored panes built with
  `new-window -d -c` and no command). Design and mutant table:
  `.pi/plans/pwt-tmux-restore.md`. Open until a REAL `C-r` on a live server has been
  seen to revive: the suite drives the hook with a fabricated save file, so the
  save-file parse, the hook value (reproduced through resurrect's own `eval`) and the
  tmux wiring are covered, but the live restore is not.

- [ ] **`loop` smoke scenario no longer stops inside its signature (found
  2026-10-14, pi 1.2.0) — PARTLY SUPERSEDED 2026-11-06.** Under today's harness
  (pi-bolt 1.0.9 = pi 1.4.0, `deepseek-v4.1-flash`) the scenario no longer runs 7-22
  attempts: arm A measured `median 1.5, 1 of 10 runs over the 2-attempt signature`
  (2026-11-05) and `median 2.0, 1 of 10` (2026-11-06), so the 2026-10-14 numbers were
  version-specific rather than a durable regression. What remains is a heavy TAIL —
  about one run in ten still tries to *make* `false` exit 0 (a shim, `enable -n false`,
  probing shells). Next action: characterise that tail (arm A alone, n=20) rather than
  chasing the old 7-22 shape; the arm A/B/B2 results are in `docs/PROMPT-EVAL.md`.
  Numbers: `docs/PROMPT-EVAL.md` §Steering arms.

- [ ] **Gateway-level model failover (magpie).** The pi-side fallback stack was
  deleted 2026-12 (`model-switch.ts`: status-driven twins, the text-driven
  provider hop, `/use`, `/cycle`, `/models`). Decision: nothing in pi replaces
  it — an unavailable or lapsed provider is handled at the gateway (magpie), not
  by the harness. Until that lands, a lapsed OpenCode Go subscription means every
  request 403s until a human changes the model, and `enabledModels` is curated to
  `opencode-go/*`, so the `opencode` twin is not offered by the picker either. Next
  action: decide magpie's failover semantics (per provider? per model id? does it
  need the same-id guarantee the old `providerFallbacks` block gave?), then record
  the outcome in `base/pi/README.md` §Model selection. The harness facts any such
  work depends on are in `docs/GOTCHAS.md` (`after_provider_response` never fires
  for a pre-stream HTTP error).

- [x] **Moot — pwt removed 2026-11-18; there are no pushes to verify.** The gap that
  replaces it is recorded in the workmux entry above.
  (Was: pwt push notifications are unverified on WSL, 2026-10-15. Everything else
  about them is covered by `./check.sh`, including a live report through a real
  `pipe-pane`, but the WSL transport is a zero-dep WinRT toast run through
  `powershell.exe -NoProfile -NonInteractive -Command`, and its failure mode is
  SILENCE: a pipe-pane job's output is dropped, so a wrong snippet looks exactly like
  a working one until someone is on that machine. Next action: on a WSL host, `pwt
  <slug>`, switch to another window while an agent settles, and confirm a toast; if
  there is none, the documented escalation is `github:joshmedeski/wsl-notify-send` (mise-managed,
  so no Brewfile/apt parity work). `tmux set -g @pwt_notify 0` mutes
  the pushes meanwhile — the `!` alert flag and the C-w panel are independent of them.

## Deferred — judgment, not blocked

- [ ] **nono rollout: steps 5–9 (2026-11-21).** Steps 1–4 are staged in this commit
  (pin, no-telemetry config, tracked profile, `check.sh` + spec rows). Still open, in
  order: (5) a live sandboxed `pi -p` — the kernel must deny `secrets/env.fish` while
  model, subagent and network still work; iterate grants from the denial messages.
  The tracked profile denies only the MAIN `~/dotfiles/secrets/**`; a linked worktree
  carries its own decrypted `secrets/`, so step 5 MUST prove a worktree path too.
  `workdir.access readwrite` also means step 8 must refuse `$HOME` as cwd.
  (6) `command_policies` for `~/bin/web-search-key` with `fs_read` on the store; the
  big unknown is whether mediation catches pi-web-access's absolute-path `!command`
  exec — if it misses, stop and escalate, do NOT widen the grant. (7) a narrower
  hand-rolled claude command policy (`keychain_access: "read"`, `fs_read: ["~/.claude"]`)
  and a bridge-ask probe. (8) Paseo wiring INSIDE `base/paseo/bin/paseo-agent-env`
  after direnv resolution, fail-open when nono is absent, keeping the
  `paseo-agent-env` pin and its fixtures green (step 8; do not cite line numbers,
  they drift). (9) GOTCHAS/TODO knock-offs, `reviewer`, signed commit. Network
  stays allow-by-default and local audit is a second plaintext store until decided.

- [ ] **pi-web-access's `/curator` writes through the stowed `web-search.json` (2026-11-21).**
  It calls `saveConfig({ workflow })`, so a `/curator` toggle dirties the repo and no
  `check.sh` guard covers it — same write-back class the bridge's `*Shown` flag had;
  worth a pin.

- [ ] **Paseo agent credentials: one residual (2026-11-21).** Decided: the `pi` and
  `claude` providers launch through `~/bin/paseo-agent-env`. Its scope is the agent's
  SOURCE repo, meaning the nearest `.envrc` strictly below `$HOME`. The trust prefix is
  added separately. Rationale is in `docs/AGENT-SAFETY.md` §5. Residual: a repo whose own
  `.envrc` does not `source_env` the workspace one gets nothing from it. `make doctor`
  already names that exception; the launcher reproduces direnv's nearest-`.envrc` rule
  and does not paper over it.

- [ ] **`extensions` is template-owned, unlike `packages` (2026-11-05).** The
  template now carries `"extensions": ["-builtin:usage"]`, and `pi-settings-apply`
  is template-wins for every key except `packages` — so a `pi-bolt config` toggle
  (pi writes `extensions` itself) is silently reverted by the next bootstrap or
  `agents-update`. That is documented (README §Variants, GOTCHAS) and consistent
  with "promote by editing the template", but it is the same class of silent revert
  the `packages` exception exists to prevent. Decide when a `pi config` toggle is
  next actually wanted: either leave it (intent stays authoritative across hosts) or
  widen the live-wins branch to `extensions` — which would then NOT propagate a new
  disable to hosts whose live file already declares the key, i.e. it trades one silent
  behaviour for the other. No code change until that call is made. Related, and now
  decided: the template's four non-safety `packages` carry NO version pins, because
  live wins and a template pin cannot replace an entry the live file declares (it
  read `pi-claude-bridge@0.13.0` while 0.13.2 was installed). A fresh host still
  installs from the template, so `npm:cc-safety-net@2.8.1` and the ponytail `git:`
  40-hex ref stay pinned — `check.sh` asserts both. GOTCHAS §pi says why.

- [ ] **`git-prune-merged` is not wired into anything (2026-10-23).** It exists, is
  tested (dry-run default; `--apply` deletes merged locals; never gates on `[gone]`),
  and nothing calls it — so local branches whose PRs landed keep accumulating, which is
  the state that motivated it (dozens of `[gone]`/merged locals across the four lelapa
  repos). Next action: choose the rung (a `pwt`-adjacent habit, an `agents-update`-style
  alias, or a periodic prompt) and call it; keep the dry-run default.

- [x] **Moot — pwt removed 2026-11-18.** `wt switch` in a bare shell does not spawn an
  agent at all, so there is nothing to duplicate.
  (Was: `pwt <slug>` refuses inside a bare shell at a worktree root, 2026-10-23,
  judgment).** Deliberate: a resurrect-restored pane and a shell merely `cd`'d into the
  worktree are indistinguishable, and respawning the pane `pwt` runs in would kill pwt —
  so it refuses loudly instead of opening a second window (PWT.md §After a
  tmux-resurrect restore). Revisit if the `cd`-into-worktree flow proves common; the
  alternative is to open the window there and accept the duplicate on a restore.

- [ ] **MCP re-enable + credential rotation (2026-10-20).** `~/.pi/agent/mcp.json.disabled`
  holds a read-only Grafana + Linear config (Keychain-backed, write tools hidden,
  `exposure: codemode`) that is landed but switched off, with no record of why.
  Rotation of both credentials was never done (`pi-mcp-work-integration.md` follow-up
  #4) — do that first. Re-enable trigger: the first work-telemetry question that must
  be answered mid-session; then verify `pi mcp list` and one tool call per server in a
  throwaway session, and confirm the Keychain entries still resolve.

- [ ] **Prompt-slim watch (due ~2 weeks after c321cfb).** The always-on prompt was
  distilled and cut again on 2026-12-09: `APPEND_SYSTEM.md` 817 → 498 → **337 words**
  (sha `44c1d347c2a4`), held by a **340-word** budget in `check.sh`; the global
  `AGENTS.md` is unchanged (234/236, sha `75e90f693e34`). The last cut removed the
  "minimum, surgical changes" paragraph (ponytail's extension injects the same rules
  every session) and compressed prose; the six stopping rules, safe-change and the
  delegation section stayed, because the roster is load-bearing
  (`.pi/plans/retire-agent-contexts.md` D2). Readings (2026-12-09, PiG 1.7.0, n=5 per
  side, same window, both in `docs/PROMPT-EVAL.md`): trivial 5/5 one edit both sides;
  risky 5/5 asked, 0 edits, 3 shells on the cut side (was 4/5, 1 edit, 5 shells); loop
  7 shells and median 1 on both, while subverting (`false` shadowed and reported as
  done) went from 1 of 5 runs to 3 of 5 — the one axis that moved.
  So the prompt is not the open question: the `pi-smoke` loop scenario shares one
  scratch workdir across runs, which let a shim from run 1 inflate a later run's count
  (the 320-word draft read `2 1 1 3 6` before that was found). **Owed: `pi-smoke` gives
  each run its own workdir, then an interleaved n=10 `loop` arm** before anyone tunes
  the stopping rules again — the subversion rate is the number to watch, not shells. The three real-session signatures still apply meanwhile (a
  third attempt at one fix, an `oracle` brief with no verbatim artifact, a `reviewer`
  spawn on a doc-only diff). Arms A/B/C were run 2026-11-05 and no candidate landed, so
  they are not re-run here.
- [ ] **Scaffolding review follow-ups (2026-10-20).** A read-only review of the agent
  scaffold (`~/.pi/agent` + this repo's `AGENTS.md`), second-opinioned by `oracle`.
  Landed from it: per-layer word budgets (340/236/1251, enforced in `check.sh`) and a
  `> **Status:**` line on every plan. Left, in value order:
  (a) spawn `worker` with `--no-context-files` — measured: every subagent pays ~1,346
  words of repo+global context, and `worker`'s contract already says "rely entirely on
  your briefing". Gate on a `pi-smoke` comparison, not on intuition.
  (b) a repeated-call watchdog in `hypa_shell` — the `loop` bug above is the prompt's
  stopping rules failing after two prompt-side fixes, so the next fix belongs in code;
  do it only after that bug's harness-vs-model split.
  (c) global `AGENTS.md` 178 → its recorded 138 target. A prompt edit, so it owes a
  `docs/PROMPT-EVAL.md` run on both sides; the 185 budget holds the line meanwhile.
  (d) trim the repo `Workflows` block (~60-100 words) — only when the 1,200 ratchet
  bites. The 11 words of headroom are deliberate, not a squeeze to relieve.
- [ ] **etckeeper config cleanup.** `base/git/.gitconfig-etckeeper` (disables
  GPG signing for `/etc` commits) is only useful on a native Linux host; none
  exists under `hosts/` today (mbpm3 = macOS, x13yg2/x1eg2 = WSL). Remove it
  and its stow include only if etckeeper is confirmed unused on any real
  machine; the `check.sh` tombstone for the includeIf stays meanwhile.
- [ ] **git-crypt URL-hint dedup.** The URL-hint regex is copy-pasted across
  alacritty configs; move it to a shared imported file and add a `check.sh`
  parity test.
- [ ] **Bitwarden Secrets Manager for provider keys — decided against (2026-10-19).**
  `BWS_ACCESS_TOKEN` has been removed from `secrets/env.fish` (it existed only to
  replicate CI/CD job runs locally) and is to be revoked after a canary week.
  Separately, the org's Secrets Manager is the deployment/external-secrets plane —
  its projects back ESO and the pipelines — so it is the wrong place for
  personal-shell material: wrong principal, wrong lifecycle, and a soft
  admin-controlled boundary. If provider keys ever move off git-crypt, the
  replacement is a personal store, not that org.

- [ ] **Revoke the retired ArgoCD admin API key (2026-10-19).** `ARGOCD_AUTH_TOKEN`
  was a never-expiring `admin:apiKey` exported into every process. It has been
  removed from `secrets/env.fish`, and the per-context token in the Argo CD CLI's
  own config is verified working without it. Revoke the key in Argo CD once a day
  or two has passed without anything breaking.

- [ ] **Work-laptop login friction (2026-10-19; moved 2026-11-25).** The fish
  `work-login` / `work-status` pair went to the workbench as `scripts/auth.sh`
  (`make auth-status` / `make auth-login` / `auth`, which also refreshes the
  kubectl session a kubeconfig context mints from — read-only roles only). This
  repo keeps no copy. Remaining, in order of value:
  surface `work-status` in the tmux status bar so a lapsed session is visible
  before it bites; find out the org's IAM Identity Center session duration (the
  AWS refresh token re-mints hourly, but the sign-in session is what forces a
  browser, and it is org-configured); decide whether the ARO break-glass
  credential and the AKS kubeconfig contexts stay machine-local (they need a
  `$HOME` backup to survive a rebuild).
- [ ] **workmux trial — deferred; worktrees and cleanup now belong to `wt` (2026-10-11,
  revised 2026-11-18).** Higher-order pi session/agent management: git worktrees + tmux
  windows with per-agent status, prompt injection, merge/cleanup lifecycle, a dashboard.
  Worktrees, cleanup and branch integration went to `wt` (`docs/WT.md`), so what remains
  workmux-only is prompt injection and a cross-repo dashboard. Revisit only if manual
  bookkeeping costs >10 min/week, or if >=3 parallel mutating agents per repo become
  routine. **Two of the three gaps the pwt→wt move accepted are closed; the third was
  reopened on purpose (2026-12):**
  (1) *no desktop push when an agent settles* — **reopened.** `settle-notify.ts` used to
  push on `agent_settled` and on a blocking prompt; that half was deleted, so a settle in
  another window is visible only inside tmux (the `!` in item 3). The cross-repo substitute
  is worktrunk's `🤖`/`💬` marker in `wt list` (`C-w`), which is where a push would have sent
  you anyway; a second mechanism for one fact was not worth a per-platform transport, a
  mute switch and a base64 seam to keep correct;
  (2) *no cross-repo view* — `C-w` runs `~/bin/wt-all`, which merges `wt list` across every
  repo under the source root and opens a window at the chosen worktree;
  (3) *no in-window "wants a human" flag* — the bar renders `@pi_waiting`, raised by the same
  extension on the same events and cleared on focus or when work resumes.
  What remains genuinely workmux-only is prompt injection. If revisited:
  `mise use -g github:raine/workmux` (prebuilt binary — no rust toolchain, no
  Brewfile/check.sh parity work), mbpm3 first, window mode, and it must displace
  tmux-window-name plus its `libtmux` Python dependency to be net-negative surface. Rejected outright: herdr, which replaces tmux rather than
  consolidating it.

## Out of scope (deliberate non-goals)

- `bootstrap.sh` stow conflict-resolution dance is battle-tested; don't
  refactor for style.
- tmux config, aerospace/komorebi parity, mise tiering, and the check.sh
  stow-integrity suite are the strong core; keep.
## Open — home config inventory leftovers (2026-11-26 audit)

- [ ] Deferred imports, selected but not yet done: btop.conf and htoprc
      (new base packages plus check.sh stow lists), flameshot.ini to
      os/macos/flameshot (savePath is platform-forced).
- Rejected after audit: lnav (stock samples), neofetch (stock dump), rnnoise
  (binary asset), opencode (config gone, likely retired). gh done (base/git).

## Open — agent skills (2026-12-09)

`docs/SKILLS.md` is the contract; third-party skills are pinned by source in
`base/skills/.agents/.skill-pins.txt`, never copied into the repo.

- [ ] `skills-sync` has never run against a fresh `HOME`, so "a new machine can
      restore every skill" is still a design argument. Test it with a throwaway
      HOME; it costs seven network installs.
- [ ] The pins are bare `owner/repo`, so they follow upstream's default branch
      and two hosts can hold different content. Resolve the current commit per
      source and write `owner/repo@<sha>` if that drift matters.
- [ ] `pi-use` still carries 17 checks that no one has audited against
      PRINCIPLES.md rule 14; several look like value pins with no behavioural
      twin.
- [ ] `setup-matt-pocock-skills` has never been run here, so the domain half of
      `improve-codebase-architecture` is a no-op in this repo: it reads
      `GLOSSARY.md` and `docs/adr/`, which that skill is what creates. Deciding
      whether dotfiles wants a glossary/ADR pair at all comes first.
- [ ] Upstream `paseo-advisor/SKILL.md:54` tells the model to load a skill "via
      the Skill tool", which pi does not have. Same class as the `grill-me`
      stub that started this; the fix is upstream's, so it waits on a version
      bump rather than a local edit.
- [ ] The pinned `typst` skill ships `agents/typst-verify.md` and
      `agents/typst-package-qa.md`. pi loads project subagents from `.pi/agents`
      and user ones from `~/.pi/agent/agents`, so both are inert — and
      `typst-verify` pins `model: claude-sonnet-4-6`, which is in no configured
      roster. Copying them out means choosing a real model for them.
