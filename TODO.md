<!-- Capture tier: TODO.md (analysis done, knock-off). See AGENTS.md §capture-tiers. -->

# TODO — open/deferred work

This file tracks only genuine open or deferred work; completed fixes were
removed — full implementation history lives in git. Shared-core behavior
(`base/`) is validated by `./check.sh`; run it before committing.

## Open — agent safety: the stack landed, the verification did not

Landed on `safety/pigg-mvs` (`e2cb4f3`, refactor `1b286c5`); spec is
`docs/AGENT-SAFETY.md`. Two verification gaps remain:

- [ ] **Remaining falsifiers** if any regress: throwing `tool_call` handler
  letting the call run; `@version` pins ignored at install time.
- [ ] **One "flag eats the next token" rule, three copies** in
  `base/pi/.pi/agent/extensions/lib/publish-targets.ts` (813 lines): `GLOBAL_VALUE_FLAGS`
  (L157), `VALUE_FLAGS` (L165), and two inline consumers at L678-681 and L748. They
  already disagree; today that only over-scans, so it is a maintenance seam, not a live
  hole. Merge into one `takesValue(flag, publishKey)` helper — roughly 10 lines
  lighter. Trigger: the next time a value-taking flag is added, or a publish shape is
  missed.

## Open — models: one catalog row, one deferred gateway decision

- [ ] **Drop the `hy4-flash` rows from `base/pi/.pi/agent/models.json` once PiG
  catches up.** PiG 0.9.0 carries pi 1.7.0's bundled catalog, which lists
  `hy4-flash-free` (retired server-side) and not `hy4-flash`, so
  `--model opencode-go/hy4-flash` fuzzy-matched onto the dead id and the plan
  answered 400; `reviewer.md` pins it, so every such subagent failed in PiG
  sessions. The `models[]` entries add the row back (`c54fb1e`) — three of them now,
  `auto/hy4-flash`, `opencode-go/hy4-flash` and `opencode-go-2/hy4-flash`. Delete all
  three when `pig version`'s `upstream pi:` line reports 1.8.0 or later, because 1.8.0
  ships the row itself: `pi --list-models hy4` before and after, then `bash check.sh`.
  Measured 2026-12-14: `pig: 0.9.0`, `upstream pi: 1.7.0`; `pi-use status` reports
  `upstream 1.8.0` as informational only, because PiG pins its Pi base per release.
- [ ] **Gateway-level model failover (magpie) — deferred by the owner (2026-12-14) to
  the magpie setup session.** The pi-side fallback stack was deleted 2026-12
  (`model-switch.ts`: status-driven twins, the text-driven provider hop, `/use`,
  `/cycle`, `/models`). Decision: nothing in pi replaces it — an unavailable or lapsed
  provider is handled at the gateway (magpie), not by the harness. Until that lands, a
  lapsed OpenCode Go subscription means every request 403s until a human changes the
  model, and `enabledModels` is curated to `opencode-go/*`, so the `opencode` twin is
  not offered by the picker either. The mechanism is already there:
  `magpie provider fallback <id> <provider/model>…` ("use these when it's out of quota
  or down"), and no provider has a fallback configured today. Because it keeps the
  model id the client asked for, `enabledModels` curation stays correct and the picker
  needs no change — the same guarantee the deleted `providerFallbacks` block gave.
  Providers and exposed models now live in `base/magpie/desired.json` (applied by
  `magpie-apply`; ownership map in `base/magpie/README.md`); fallbacks will join
  them once one is declared. Next
  action, in the magpie session: decide per-provider vs per-model, add the
  `fallback` list to that provider in the template, run `magpie-apply`, then
  record the outcome in `base/pi/README.md` §Model selection. Autostart is now
  set by bootstrap per platform (`magpie autostart on` on macOS, `magpie daemon
  install` on Linux/WSL), so the remaining work is the fallback decision, the
  free-tier call, then the pi model flip. The template currently mirrors
  the live providers' `hy4-flash-free` while check.sh's `-free` guard covers pi
  only — settle that before pi routes through magpie. The harness facts any such
  work depends on are in `docs/GOTCHAS.md` (`after_provider_response` never fires
  for a pre-stream HTTP error).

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
- [ ] **`extensions` is template-owned, unlike `packages` (2026-11-05).** The
  template now carries two `extensions` entries (`-builtin:usage` and the
  secret-path guard), and `pi-settings-apply` is template-wins for every key
  except `packages` — so a `pi-bolt config` toggle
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
  repos). Next action: choose the rung (a `wt`-adjacent habit, an `agents-update`-style
  alias, or a periodic prompt) and call it; keep the dry-run default.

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
  (b) a repeated-call watchdog in `hypa_shell` — the `loop` bug above is the prompt's
  stopping rules failing after two prompt-side fixes, so the next fix belongs in code;
  do it only after that bug's harness-vs-model split.
  (d) trim the repo `Workflows` block (~60-100 words) — only when the 1,251 ratchet
  bites. The 7 words of headroom are deliberate, not a squeeze to relieve.
  Dropped 2026-12-14: (a) `--no-context-files` for `worker` spawns.
- [ ] **etckeeper config cleanup.** `base/git/.gitconfig-etckeeper` (disables
  GPG signing for `/etc` commits) is only useful on a native Linux host; none
  exists under `hosts/` today (mbpm3 = macOS, x13yg2/x1eg2 = WSL), and nothing
  provisions etckeeper (no `bootstrap.sh`, `Brewfile-base` or `os/` entry), so it is
  dead on every host. Remove it and its stow include in `base/git/.gitconfig`; the
  `check.sh` tombstone for the includeIf stays (it guards the Windows config).
- [ ] **git-crypt URL-hint dedup.** The URL-hint regex is copy-pasted across four
  alacritty configs (`base`, `os/wsl`, `os/linux`, `hosts/mbpm3`); move it to a shared
  imported file and add a `check.sh` parity test.

- [ ] **workmux trial — deferred (2026-10-11, revised 2026-11-18).** Worktrees, cleanup
  and the cross-repo view belong to `wt` (`docs/WT.md`), so the only workmux-only
  capability left is prompt injection. Revisit if manual bookkeeping costs >10 min/week
  or >=3 parallel mutating agents per repo become routine; a prebuilt `mise use -g
  github:raine/workmux` needs no Brewfile/check.sh parity work, and it must displace
  tmux-window-name plus its `libtmux` Python dependency to be net-negative surface.
  Rejected outright: herdr, which replaces tmux rather than consolidating it.

## Out of scope (deliberate non-goals)

- `bootstrap.sh` stow conflict-resolution dance is battle-tested; don't
  refactor for style.
- tmux config, aerospace/komorebi parity, mise tiering, and the check.sh
  stow-integrity suite are the strong core; keep.
- Work credentials and the work laptop's login/session friction: they belong to the
  workbench repo, which already carries `scripts/auth.sh`. This repo keeps no copy.

## Open — home config inventory leftovers (2026-11-26 audit)

- [ ] Deferred imports, selected but not yet done: btop.conf and htoprc
      (new base packages plus check.sh stow lists), flameshot.ini to
      os/macos/flameshot (savePath is platform-forced). All three files exist on
      mbpm3 today.
- Rejected after audit: lnav (stock samples), neofetch (stock dump), rnnoise
      (binary asset), opencode (config gone, likely retired). gh done (base/git).

## Open — agent skills (2026-12-09)

`docs/SKILLS.md` is the contract; third-party skills are pinned by source in
`base/skills/.agents/.skill-pins.txt`, never copied into the repo.

- [ ] `skills-sync` has never run against a fresh `HOME`, so "a new machine can
      restore every skill" is still a design argument. Test it with a throwaway
      HOME; it costs seven network installs.
- [ ] The pins are bare `owner/repo` (seven of them), so they follow upstream's
      default branch and two hosts can hold different content. Resolve the current
      commit per source and write `owner/repo@<sha>` if that drift matters.
- [ ] `pi-use` still carries 17 checks that no one has audited against
      PRINCIPLES.md rule 14; several look like value pins with no behavioural
      twin.
- [ ] Upstream `paseo-advisor/SKILL.md:54` tells the model to load a skill "via
      the Skill tool", which pi does not have. Same class as the `grill-me`
      stub that started this; the fix is upstream's, so it waits on a version
      bump rather than a local edit.
- [ ] The pinned `typst` skill ships `agents/typst-verify.md` and
      `agents/typst-package-qa.md`. pi loads project subagents from `.pi/agents`
      and user ones from `~/.pi/agent/agents`, so both are inert — and
      `typst-verify` pins `model: claude-sonnet-4-6`, which is in no configured
      roster. Copying them out means choosing a real model for them.

Decided 2026-12-14: no `GLOSSARY.md` and no `docs/adr/` here — this is a dotfiles
repo, not an application project. The `improve-codebase-architecture` skill's domain
half therefore stays inert in this repo, and `setup-matt-pocock-skills` is not run.
