---
description: Finish the current session — verify, commit, merge to trunk, apply, housekeep, and leave the repo clean and the change live. Run it explicitly as /wrap-up.
---

Leave the repo clean, the change merged to trunk and live wherever it targets, and nothing half-done: a state you can safely stop in — close the terminal, sleep the machine, nothing lost, half-applied or ambiguous. Nothing here starts new work: a wrap-up that grows scope is a new session.

**Safe to stop is this checklist — six criteria, verified rather than assumed:**

1. **Clean** — working tree clean; nothing uncommitted, nothing stashed.
2. **Merged** — level with trunk: 0 ahead, 0 behind on the merged branch. A branch or an open PR is not a pass: merge on green by way of the PR where the repo requires one, and when the repo's convention requires human review, name that as the blocker.
3. **Green** — the gate CI runs is green at its tier locally, and green on CI for the merged commit. The fast local tier is not the gate.
4. **Live** — the change is applied where it targets: the repo's apply, deploy or promote step has run and been read back. The repo's `AGENTS.md` names that step and how it knows the change is live. Never infer it from a green build. A repo that names no apply step skips this criterion silently; an apply path that needs approval or a window is a stop-and-name, not a silent skip.
5. **No carry-over** — nothing a future session must rediscover. Every deferral names a trigger and the file it lives in.
6. **Nothing mid-flight on this host** — no background job that must complete, no half-applied stow or migration, no armed gate, no interrupted git operation, no decision that exists only in this conversation.

Missing one is a result to report, not something to smooth over.

**Budget: no new scope.** Sweep → quickfix → verify → commit/merge/apply → housekeep → record → report, in this order; each step gates the next. Batch independent reads into one call. Skip `reviewer` unless the uncommitted diff touches logic, safety, secrets or build config — the session already did the heavy thinking.

## 1 — Sweep (read-only, one call)
`git status --short`, `git diff --stat`, `git log --oneline -5`, `git fetch` then ahead/behind, stashes, `wt list` if the repo uses worktrees, `gh pr status` if a PR is open, plus anything the session left running: background jobs, servers, watchers, scratch paths. Read the repo's own definition of green and its apply path from `AGENTS.md`; if it names none, say which gate you used and that it is ad hoc.

## 2 — Quickfixes
Fix, do not file. Everything the session found and left undone that you can finish in this pass gets fixed now: a review finding that names its own fix, a warning, dead code, an unused import, a doc line that is now wrong, a stale comment. Only these defer: a fix needing the user's decision, a new dependency, user-visible behaviour, or a change beyond the code this session touched.

## 3 — Verify
Run the gate at its CI tier against the tree you are about to commit, quickfixes included. Green means the pass count too, not just exit 0.
- **Green** → commit.
- **Red from this session's changes** → fix, run it once more.
- **Red from pre-existing or host state** → name the failing checks, say they are untouched by this diff, do not claim green.

## 4 — Commit, merge, apply
- Inventory the interactive prereqs first: signing key unlocked, repo unlocked (`git-crypt status` when it encrypts), `ssh-add -l`, `gh auth status`. One missing → stop and name the single command that fixes it. Never silently drop the commit.
- One commit per coherent change; the message says why. Stage by path, never `git add -A` on a tree with unclassified files; scan what you stage for secrets and keys.
- Trunk moving under you is normal: rebase or merge, re-run the gate, then push. Never force-push a shared branch or rewrite pushed history.
- Push, then watch the run once (`gh run watch <id> --exit-status`, one blocking call, bounded). On green, merge to trunk — through the PR where the repo requires one; where review is required, that is the named blocker, never an armed merge left behind. CI red on the commit you pushed → fix or revert before handing back.
- After the merge, watch trunk's CI once (same one-blocking-call rule), then run the repo's apply step and read it back (criterion 4). Nothing stops between merge and apply: an armed-but-unmerged state is not an outcome.

## 5 — Housekeeping
- Delete what you created and no longer need: scratch scripts, drafts, debug logs, commented-out experiments. Leave alone user data, machine caches, and another session's worktree.
- Stop what you started: background jobs, watchers, dev servers. Walk the ancestry from `$$` before any kill — never kill the harness or its tmux server.
- Remove merged worktrees (`wt list` where used). An interrupted git operation is finished or aborted now, and you say which.
- Archive other sessions' agents and finished worktrees, never the one you are running.

## 6 — Record what is left
Strive for nothing. A carry-over is the cost this command exists to remove, so every item owes a reason it could not be a quickfix. Still-moving work → `.pi/plans/<slug>.md` with a `> **Status:**` header and next steps; analysis done, only doing left → the repo's TODO file. Every deferral names its trigger. Nothing outstanding → say so; do not invent a plan to look thorough.

## 7 — Report
The report is the checklist, not prose. One line of overall state, then the six criteria — ✓ or ✗ each, with one piece of evidence each: for the positive criteria a hash, a pass count, a run id or an apply read-back; for the negative ones (clean, carry-over, mid-flight) the sweep line that proves it. Then one line for what was fixed or deferred, then what you did not verify. Stop there; no offer to keep going.

## Stops
- Missing credential, signing key or unlocked repo → hand back with the one command that fixes it.
- A fix that does not green the check on the second run → hand over the failing output.
- CI red on the merged commit → fix or revert before handing back. A red trunk blocks every session, not only this one.
- Something that cannot be finished now → park it deliberately (abort the operation, revert the edit, stop the job) and name what you parked. Half-done is the one outcome that is not allowed.
