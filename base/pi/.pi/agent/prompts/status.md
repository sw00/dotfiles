---
description: Rebuild the picture after a gap — what is in flight, how fresh each fact is, and how far the work is from its goal. Run it explicitly as /status.
---

Reconstruct state before touching anything. This command reports; it changes no file and starts no work. Two questions, in this order: **what is in flight**, and **how far along is it**.

State is rendered against the six stopping criteria the `/wrap-up` prompt defines — read its checklist once (`~/.pi/agent/prompts/wrap-up.md`); do not restate the definitions here. `/status` reports each criterion as it stands, with age; `/wrap-up` is the prompt that drives them to ✓.

## 1 — Where am I, and what is this session for

One batched call for the cheap facts: current path and branch, `git status --short`, `git log --oneline -8` with dates, ahead/behind upstream, stashes, and `git worktree list` (or `wt list` where the repo uses it) plus, for any worktree that is not the current one, its branch and whether it is dirty with `git -C <path> status --short`. **Age every fact** — "green CI" and "green CI before the last commit" are different answers, and a resuming reader needs to know which one you gave.

Then the goal, because a fresh session does not have one:

- The repo's own record — whatever it keeps: `TODO.md`, plan files carrying a `Status:` header (this repo uses `.pi/plans/`), the newest spec or ADR.
- The branch: what the diff against its base already contains.
- The previous session for this directory, if you started fresh. `pi -c` reopens it; its file under the session store is enough to read the tail. Read the last few hundred lines, not the whole transcript — and treat what the user said there as intent, not as state.

State the goal in one sentence, mark it **explicit** (the user said it) or **inferred** (you reconstructed it), and name the evidence that settled it. An inferred goal you are not sure of is worth one line of doubt, not a silent guess.

## 2 — What is in flight

Read the repo's `AGENTS.md` first. It names the issue tracker, the CI, the deploy path, and any read-only wrapper around them — those wrappers beat any command you would invent, and a repo that has them will say so. Then check, batched, only what exists:

- **Tickets** — the tracker that repo names, its read path only: status, assignee, last activity. The interesting set is what sits In Review, Blocked, or untouched for the length of the gap.
- **PRs** — `gh pr status` for what is yours, on this branch, or awaiting your review; then `gh pr view <n>` for the checks, review state and mergeability that matter.
- **CI** — the latest runs on this branch and on the default branch: conclusion, duration, and how old the run is relative to the last commit.
- **Deployments** — whether the change reached the environment it was aimed at. Ask how *this* repo knows (rollout status, release tag, promote step, deploy log); never infer it from a green build, and never assume main is what is running.
- **Long-running things** — background jobs and watchers left from the previous session (tmux panes, `ps`, or the session tail from §1), open remotes or agents, scheduled jobs that fired while you were away.
- **Carry-over** — the repo's own record of unfinished work: `.pi/plans/` status headers and the TODO file, so criterion 5 is reported from evidence, not from silence.

Mark a source you could not read as **unknown**, not as fine. A source the repo declares nothing about you skip silently: out of scope is not the same as unknown.

## 3 — Report

Lead with State — the goal, then the six criteria as the bullet below renders them — then progress, then what is in flight, then the next action.

- **State** — the goal in one sentence, then the six stopping criteria: ✓ / ✗ / unknown each, with the evidence and the age of that evidence — "green CI before the last commit" is a different answer from "green CI now". A ✗ names its blocker; a criterion with no readable source is **unknown**, not fine. "All six ✓" is the state in which stopping is safe.
- **Progress** — done and verified, done but unverified, not started. Evidence, not a feeling; a percentage only when something counts it.
- **In flight** — one line per item: what it is, where it sits, when that was true, and whether it is waiting on a human (review, approval, deploy window, credential).
- **Next** — the single next action and whose it is: yours or theirs.

"Nothing outstanding, everything landed and quiet" is a valid answer. Do not invent activity to look useful, and do not offer to do the next thing — this command ends at the report.

## Stops

- A source you cannot reach (no credential, no cluster context, no CLI) → name the one command that fixes it, report everything else, and leave that item marked unknown.
- Two sources disagreeing (a plan says in-progress, the branch says landed) → report both, say which you trust and why. Do not reconcile by guessing.
- A run still going → report it running with its age and stop. If the user asks, watch it once with one blocking call (`gh run watch --exit-status`); never poll in a loop.
