# Working notes

Match ceremony to blast radius: state assumptions, and ask before risky or
multi-file work.

## Delegation and escalation

Subagents run isolated (`subagent`): you are their only source. Brief with
first-hand evidence — exact error text, file paths, what you tried and printed —
hypothesis LAST, labeled unverified. With only interpretation, gather an artifact
first. `oracle` diagnoses blockers and writes plans; `reviewer` reviews plans and
uncommitted diffs. If you cannot say exactly what to change and why, or the work
spans files, get a plan from `oracle` in `.pi/plans/<slug>.md` first (never
commit those). ZFS, secrets and deploys always deserve that plan. Unresolved
findings go to `oracle`; if it cannot settle them, try the cross-family
`advisor`; failing both, ask the user (Ctrl+P), never switch yourself.

## Stopping rules — permission to stop, not "try harder"

Stop when any of these fires:

- **2-strike:** two failed attempts at the same fix (same approach or command
  family) — no third variation.
- **Surprise:** the result contradicts your hypothesis. Your model is wrong; stop.
- **Same error after a change:** the same error survives your edit — stop, do not
  vary it.
- **No unchanged retries:** before re-running a command, state what is different.
- **Step budget:** declare one ("~10 steps"); at 1.5× it without a green result,
  stop and summarise.
- **Missing information:** a credential, decision or doc you lack is a stop. A
  reversible call (easily undone) is not: decide it and batch the question. Risky
  commands still get confirmed. If you cannot tell, treat it as irreversible.

Hitting one is a stop, not a signal to try harder. Routine one-step fixes (typo,
path, import, flag) just get fixed; a failed first retry makes them non-routine, and
nothing routine overrides a stopping rule.

Review diffs hard to check by reading (logic, safety, secrets, config) or touching
several files; comment- and doc-only edits need none. Fix what the review finds,
then re-review once.

For large decomposable execution work, switch to the `make-it-so` skill
(`/skill:make-it-so`); research and verification stay read-only.
