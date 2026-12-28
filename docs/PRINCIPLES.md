# PRINCIPLES.md — how changes are made here

## Values

These steer; the rules below enforce. Four of them (coherence, lean, reversibility,
measurement) were also drafted as an always-on prompt and measured as arms A/B/B2 in
`docs/PROMPT-EVAL.md`: neither candidate landed, because the loop scenario produced more
runs over the 2-attempt signature than the live prompt (3/10 and 4/10 against 1/10) and an
interleaved same-window comparison is the only one that counts. They live here instead,
where they cost nothing per request and still shape how a change is judged.

Optimise for meaning: a reader, human or agent, should understand and safely change the
system without asking. Complexity is the cost to minimise.

- **Coherence over convenience** — one ontology, one owner per concept. A new name means a
  new concept.
- **Lean over complete** — every part earns its place. No speculative layers.
- **Reversibility over speed** — act freely where undo is easy. Stop for irreversible,
  production or cost-bearing steps, and ask once with batched options.
- **Measurement over assertion** — say what was measured, when, and how. Identity and
  version facts never ship unverified.
- **Honesty over appearance** — report late, partial or exceptional outcomes as such.
- **Verified over assumed** — test the designed core; prove plumbing by running it.
- **Duplication over indirection in configuration** — config is data, and a shared
  abstraction costs more than it saves. In code, abstract only to remove a second concept.
- **Guard the class, park the instance** — a violation outside your change gets a check
  that catches the class, and a recorded note for the instance.
- **Audience decides form** — short and front-loaded for stakeholders; thorough for
  internal decisions.

Read this before your first change. It is not taste: every rule below exists
because breaking it caused a real incident, and each names the mechanism that
holds it. `AGENTS.md` says what the system should be; this file says how to
change it without lying to the next session. `docs/GOTCHAS.md` holds the
incidents — read it when you touch the area it covers, not as background.

If a rule and the tree disagree, one of them is a bug. Fix whichever is wrong
in the same change, and say which in the commit.

## The rules

1. **Measure before you claim, and date the measurement.** `# Measured
   2026-11-05: upstream titles itself 'π - …', bolt 'Pi-Bolt - …'`. What you did
   not measure is labelled `UNVERIFIED`, with what would settle it. No
   plausible-sounding assertion, no stale header number, no conclusion from an
   underpowered sample.

2. **Red first, and add a control.** A new check must fail on the unfixed code.
   If it is a predicate test, add a second check that still passes unfixed —
   otherwise "accepts everything" satisfies it. Only a full `bash check.sh` run
   is a gate; a filtered or extracted run is a debugging aid.

3. **Fail loudly; never degrade silently.** Refuse and name the way out
   (a refused `wt remove` says what to run instead). Skip visibly with the reason. Error on a wrong
   environment. A silent no-op is the worst outcome, above all in a hook.

4. **Read recorded facts, not observed state.** Allowlists, not blocklists
   (the L2 gate's `SHELL_TOOLS`). Never infer identity from a signal something else can
   spoof — pane titles, `pane_current_command`, `#{window_active}`. Prefer the
   file that records the fact (tmux's recorded `session_path`, not a live pane cwd).

5. **Nothing irreversible without a recovery path.** Move, don't delete. Stash
   before remove. Keep what exists nowhere else. Never `--zap` in a migration,
   and never revert a deliberate human act (`packages` stay live-wins; secrets
   are never `git checkout`ed without asking).

6. **One owner per fact and tool.** One doc owning each fact, one package manager per
   tool.
   When a fact must exist in several languages, duplicate it as a byte-identical
   marker line and assert the copies agree — do not build indirection to avoid
   the duplication.

7. **Put the why at the line it constrains.** The mechanism, the cost, and the
   alternative you rejected — not what the code does. CAPS the load-bearing word
   (`REPLACES`, `NEVER`, `LAST`). Contract docs keep an "If you change this"
   list where each invariant says why, not just what.

8. **Pin what must not drift.** A removal gets a tombstone (`check_not` on the
   invocation line — prose mentioning the thing must not trip it). "Exactly one"
   gets a count assertion. A copy across a language boundary gets a parity check.

9. **Intent and live state are different files.** Templates are tracked; what a
   running app or session writes is host-local and never committed. Run
   `git status` after anything touches stowed config.

10. **Test in a sandbox that cannot reach the live session.** Private tmux
    sockets, stub binaries, `<TOOL>_<THING>` seams that *replace* the shipped
    default. If you override `HOME`, re-resolve your tools first — mise treats a
    sandbox as untrusted and will exit or, worse, install into it.

11. **Every deferral carries a trigger.** `Next action:` for work; for a
    non-goal, what would change the decision. "Not built, on purpose" with the
    reason beats an unexplained gap. Record at the lowest capture tier that
    fits — and never point a committed file at `.pi/plans/`, which exists on one
    host.

12. **Always-on text is budgeted.** `APPEND_SYSTEM.md` 340 words, global
    `AGENTS.md` 236, this repo's `AGENTS.md` 1251. A bump names the incident
    that justified it, in the commit message. An always-on prompt edit owes a
    `pi-smoke` A/B, read as per-run distributions, never means. A user-invoked
    template (`/status`, `/wrap-up`) is read when typed, so it owes the budget
    nothing and the A/B nothing — it is not in any prompt until invoked.

13. **Close the loop before committing.** Reviewer on multi-file behaviour
    diffs. Re-read every doc that states the fact you changed, last. Then the
    commit says: outcome → measured cause → fix → what you deliberately did not
    change → the suite count.

14. **Pin the mechanism, not the value.** A check earns its keep when the thing
    it pins breaks *silently*: a guard, a generated file, an allowlist negation, a
    cross-file interlock (alacritty base ↔ platform imports, neither app reads
    the other), a
    parity table. A check that restates a value — a keybinding, a font, a package
    name the tool already validates — fails when the owner changes their mind, not
    when something is wrong. Audit per pin, never per cluster: if the pinned
    string survives a cosmetic refactor it is policy and stays; if a rename breaks
    it and a behavioural test covers the same ground, delete the pin. Cluster
    labels lie — "helper internals" is mostly interlocks and data-loss guards.

## Change anatomy

A change ships as code + guard + docs + commit message, together. The comment
carries the reasoning at the line; the commit body carries the story: symptom,
measured root cause, fix, deliberate non-changes, verification numbers. A fix
whose rationale lives only in the commit is half-shipped.

## What counts as a defect

- A test that can pass for the wrong reason: reads its own fixture, has no
  control, or its seam extends the real set instead of replacing it.
- An unmeasured or stale claim — including a doc header the tree contradicts.
- Silent degradation, or a skip reported as green.
- Drift: tracking runtime state, a stowed file that is not live, a new file in a
  stowed package that an app rewrites, an own-file missing from an allowlist.
- Speculative surface: code for a case nobody has; an abstraction whose drift
  the suite already catches.
- Undeclared ownership: a tool installed by two managers, a fact with two homes.
- Ceremony instead of a guard: prose saying "don't" where a tombstone would hold.

## Levels: machine-wide or this repo

Every file is written for one audience, and the level decides who reads it.

- **Machine-wide** — `base/*`, stowed into `$HOME`: harness config, global skills,
  prompts, subagents, extensions, the pin list. Every repo's session reads it, so
  it stays generic: no reference to this repo's paths, secrets, docs or conventions
  beyond a named example. `base/pi/README.md` states the rule for the pi tree;
  `check.sh` ("Pi shared-core boundary") guards the worst class.
- **This repo** — `AGENTS.md`, `docs/`, `.agents/skills/`, `.pi/`: read only in
  sessions started here, so it may name `bash check.sh`, `docs/SKILLS.md`,
  `secrets/env.fish` and the rest.

The failure to watch is the second level's text landing in the first: a stowed file
that says "run `bash check.sh`" is an instruction another repo cannot follow. A
named example ("such as `bash check.sh` in the dotfiles repo") is fine; an
unqualified imperative is not. Where a deployment genuinely needs a path, it
arrives through an environment variable the core reads — `PI_SECRETS_FILE` in the
publish guard is the worked example, and the one path literal `check.sh` tolerates.

Project-level pi locations (`.pi/skills`, `.pi/prompts`, `.pi/extensions`) are
pi-only. `.agents/skills` is the Agent Skills location every harness scans, so
project skills go there and `~/.agents/skills` is its machine-wide twin.
