---
description: Finish the current session — verify, commit, push, quick-fix what is small, housekeep, and leave the repo clean, level with trunk and free of carry-over. Run it explicitly as /wrap-up.
---

Leave the repo clean, level with its trunk, and every change either merged or waiting in a branch another session can merge. Put plainly: a state you can safely stop in — close the terminal, sleep the machine, and nothing is lost, half-applied or ambiguous. Nothing here starts new work: a wrap-up that grows scope is a new session.

**Safe to stop means all five, verified rather than assumed:**

- The working tree is clean — nothing uncommitted, nothing stashed.
- Local is level with upstream on a merge-able branch: `git fetch`, then 0 ahead and 0 behind on the merged branch, or a pushed branch with an open PR that merges as it stands.
- The gate CI runs is green on the pushed commit. The fast local tier is not that gate.
- Nothing carries over that a future session would have to rediscover. Every deferral names a trigger and the file it lives in.
- Nothing is mid-flight on this host: no background job that must run to completion, no half-applied stow or migration, no armed gate, no interrupted git operation, and no decision that exists only in this conversation.

Missing one is a result to report, not something to smooth over. A local-only branch, a red trunk, a commit that only passed the fast tier, or a rebase left half-done is exactly the blocker this command exists to remove.

**Budget: a handful of turns,** in this order — sweep → quickfix → verify → commit/push → housekeep → record → report. Each step gates the next, so do not reorder them. Batch independent reads into one call. A lightweight read of the diff is enough: the session already did the heavy thinking, so skip `reviewer` unless the uncommitted diff touches logic, safety, secrets or build config.

## 1 — Sweep (read-only, one call)
`git status --short`, `git diff --stat`, `git log --oneline -5`, `git fetch` then ahead/behind, stashes, `wt list` if the repo uses worktrees, `gh pr status` if a PR is open, plus anything the session left running: background jobs, servers, watchers, scratch paths it wrote. Read the repo's own definition of green, and which tier of it gates a merge — whatever AGENTS.md names, such as `bash check.sh` in the dotfiles repo, at the tier CI runs it (there, `CHECK_FULL=1`, because the fast tier defers the behavioural checks). If the repo names nothing, say which command you used and that it is ad hoc.

## 2 — Quickfixes
Fix, do not file. Everything the session found and left undone that you can finish in this pass gets fixed now: a review finding that names its own fix, a warning, dead code, an unused import, a doc line that is now wrong, a stale comment. A few lines in a file you already understand, settled by the check you are about to run — that is a quickfix, not a decision, so do not ask about it and do not write it down.
Small is not a reason to defer: filing a small fix costs the next session the same reading you have already done, and the file has usually moved by then.
Only these reach step 6: a fix that needs a decision from the user, a new dependency, a behaviour the user would notice, or a change beyond the code this session touched. Report what you fixed, and what you deferred with the one line that says why.

## 3 — Verify
Run the gate against the tree you are about to commit, quickfixes included: the tier CI runs, not the one that finishes fastest. Green means the pass count too, not just exit 0.
- **Green** → commit.
- **Red from this session's changes** → fix and run it once more.
- **Red from pre-existing or host state** → name the failing checks, say they are untouched by this diff, and do not claim green.

A gate that only proves itself on the server has not been verified: after the push, watch the run once (`gh run watch <id> --exit-status`, one blocking call) and report its conclusion.

## 4 — Commit and push
- Inventory the interactive prereqs this repo has before touching the index: signing key unlocked, repo unlocked (`git-crypt status`, when the repo encrypts files), `ssh-add -l`, `gh auth status`. One missing → stop and tell the user the single command that fixes it. Never silently drop the commit.
- One commit per coherent change; the message says why. Repo conventions win (signed commits here; fixture commits pass `git -c commit.gpgsign=false`).
- Stage by path, never `git add -A` on a tree with unclassified files. Scan what you stage for secrets, keys and `.env` files.
- Trunk moving under you is normal — another session's commit, not an incident. Rebase or merge, re-run the gate, then push.
- Push the branch. If a PR exists, align its title and body with what actually landed. Merge only when asked, only on green, and never force-push a shared branch or rewrite pushed history.
- Finish on the level check: `git fetch`, then 0 ahead and 0 behind on a merged branch, or a pushed branch with an open PR a reviewer can merge as it stands. A branch that needs more work before it merges is a blocker — say so rather than calling the session done.

## 5 — Housekeeping
- Delete what you created and no longer need: scratch scripts, PR body drafts, generated reports, debug logs, commented-out experiments.
- Stop what you started: background jobs, watchers, dev servers, scheduled runs. Walk the ancestry from `$$` before any `kill` — never kill the harness or its tmux server.
- Worktrees, where the repo uses them: `wt list`, remove the merged ones. In a stow-managed repo, re-stow if a stowed package changed — a new file is not live until `stow --restow --no-folding -d base -t ~ <pkg>`.
- Leave alone: user data, machine caches, and another session's worktree.
- An interrupted git operation (rebase, merge, cherry-pick, revert, bisect) is never left for next time: finish it or abort it, and say which.
- Archive the other sessions' agents and finished worktrees, never the one you are running.

## 6 — Record what is left
Strive for nothing. A carry-over is a thing the next session has to rebuild from scratch, which is the cost this command exists to remove — so every item here owes a reason it could not be a quickfix in step 2.
- Still-moving work → `.pi/plans/<slug>.md`, with a current status header (`> **Status:** in-progress | landed (<commit>) | abandoned (<why>)`) and the next steps. Plans are never committed.
- Analysis done, only doing left → the repo's TODO file.
- Every deferral names a trigger: what would make someone pick it up. "Not now" with nothing that changes that is not a plan.
- Nothing outstanding → say nothing is outstanding. Do not invent a plan to look thorough.

## 7 — Report
Lead with the state: commits and hashes, push result, the gate's count and the CI conclusion, what is live on the machine, what was deleted. Then the four exit criteria, one line each — clean tree, level with trunk or a merge-able PR, gate green both locally and on CI, carry-over none or itemised with its trigger and where it lives. Then what you did not verify. Stop there; no offer to keep going.

## Stops
- Missing credential, signing key or unlocked repo → hand back with the one command that fixes it.
- A fix that does not green the check on the second run → hand over the failing output.
- CI red on the commit you pushed → fix it or revert it before handing back. A red trunk blocks every session, not only this one.
- Something that cannot be finished now → park it deliberately (abort the operation, revert the edit, stop the job) and name what you parked. Half-done is the one outcome that is not allowed.
- A "while I'm here" that needs a decision → write it down, do not do it.
