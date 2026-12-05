---
name: wrap-up
description: Finish the current session — verify, commit and push, apply small deferred fixes, housekeep, and write down what is left. Run it explicitly as /skill:wrap-up.
disable-model-invocation: true
---

# wrap-up

Leave the repo committed and pushed, the host clean, and the remaining work written down. Nothing in this skill starts new work: a wrap-up that grows scope is a new session.

**Budget: a handful of turns,** in this order — sweep → quickfix → verify → commit/push → housekeep → record → report. Each step gates the next, so do not reorder them. Batch independent reads into one call. A lightweight read of the diff is enough: the session already did the heavy thinking, so skip `reviewer` unless the uncommitted diff touches logic, safety, secrets or build config.

## 1 — Sweep (read-only, one call)
`git status --short`, `git diff --stat`, `git log --oneline -5`, ahead/behind, stashes, `wt list` if the repo uses worktrees, `gh pr status` if a PR is open, plus anything the session left running: background jobs, servers, watchers, scratch paths it wrote. Read the repo's own definition of green before you run it (`bash check.sh` in this repo, whatever AGENTS.md names elsewhere); if the repo names nothing, say which command you used and that it is ad hoc.

## 2 — Quickfixes
Fix, do not file. Everything the session found and left undone that you can finish in this pass gets fixed now: a review finding that names its own fix, a warning, dead code, an unused import, a doc line that is now wrong, a stale comment. A few lines in a file you already understand, settled by the check you are about to run — that is a quickfix, not a decision, so do not ask about it and do not write it down.
Small is not a reason to defer: filing a small fix costs the next session the same reading you have already done, and the file has usually moved by then.
Only these reach step 6: a fix that needs a decision from the user, a new dependency, a behaviour the user would notice, or a change beyond the code this session touched. Report what you fixed, and what you deferred with the one line that says why.

## 3 — Verify
Run the repo's check against the tree you are about to commit, quickfixes included. Green means the pass count too, not just exit 0.
- **Green** → commit.
- **Red from this session's changes** → fix and run it once more.
- **Red from pre-existing or host state** → name the failing checks, say they are untouched by this diff, and do not claim green.

## 4 — Commit and push
- Inventory the interactive prereqs this repo has before touching the index: signing key unlocked, repo unlocked (`git-crypt status`), `ssh-add -l`, `gh auth status`. One missing → stop and tell the user the single command that fixes it. Never silently drop the commit.
- One commit per coherent change; the message says why. Repo conventions win (signed commits here; fixture commits pass `git -c commit.gpgsign=false`).
- Stage by path, never `git add -A` on a tree with unclassified files. Scan what you stage for secrets, keys and `.env` files.
- Push the branch. If a PR exists, align its title and body with what actually landed. Merge only when asked, only on green, and never force-push a shared branch or rewrite pushed history.

## 5 — Housekeeping
- Delete what you created and no longer need: scratch scripts, PR body drafts, generated reports, debug logs, commented-out experiments.
- Stop what you started: background jobs, watchers, dev servers, scheduled runs. Walk the ancestry from `$$` before any `kill` — never kill the harness or its tmux server.
- Worktrees, where the repo uses them: `wt list`, remove the merged ones. Re-stow if a stowed package changed — a new file is not live until `stow --restow --no-folding -d base -t ~ <pkg>`.
- Leave alone: user data, machine caches, and another session's worktree.
- Archive the other sessions' agents and finished worktrees, never the one you are running.

## 6 — Record what is left
- Still-moving work → `.pi/plans/<slug>.md`, with a current status header (`> **Status:** in-progress | landed (<commit>) | abandoned (<why>)`) and the next steps. Plans are never committed.
- Analysis done, only doing left → `TODO.md`.
- Nothing outstanding → say nothing is outstanding. Do not invent a plan to look thorough.

## 7 — Report
Lead with the state: commits and hashes, push result, check result with counts, what is live on the machine, what was deleted. Then what is left, who decides it, and what you did not verify. Stop there; no offer to keep going.

## Stops
- Missing credential, signing key or unlocked repo → hand back with the one command that fixes it.
- A fix that does not green the check on the second run → hand over the failing output.
- A "while I'm here" that needs a decision → write it down, do not do it.
