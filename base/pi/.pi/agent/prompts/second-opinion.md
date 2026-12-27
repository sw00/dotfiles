---
description: Get a second opinion (oracle or advisor), verify its claims, then decide
argument-hint: "[subject] [optional then-action]"
---
Get a second opinion from `oracle` — or from `advisor` when the ask is
independence rather than depth.

Arguments — subject and any follow-up: ${@:-none; infer the subject from the most recent plan, diff, claim or decision in this session}

Name the subject in one line before dispatching.

Dispatch `oracle` by default: it escalates inside the stack, deeper reasoning
on the same evidence. Dispatch `advisor` instead when the subject names a
second family (`claude`), or when the worry is that the whole stack shares one
blind spot — a design the roster converged on, a plan every rung liked, a
claim nobody checked from outside. The advisor is the cross-family peer of the
oracle; same briefing either way. Brief with
first-hand artifacts: exact command and output, file paths, numbers.
Hypothesis LAST and labelled unverified. Ask for a verdict, the assumption it
rests on, the cheapest check that would falsify it, and the smallest change it
would make instead.

On return: check its factual claims against the artifacts before adopting them —
both are read-only and cannot have run what you ran. Report agreement and
disagreement in your own words, say what you change as a result, and name
anything still unverified. Never relay its answer as your conclusion.

A follow-up named in the arguments (`then apply`, `then merge`, `then retry`)
runs after that synthesis, on whatever survived verification. Only an explicit
"if oracle agrees" / "if advisor agrees" — naming the dispatched agent — gates
it: state the proposition first, act on agreement, and on disagreement stop
and show both positions — don't split the difference silently. If it cannot
resolve it, ask me.

For an async or harness-agnostic advisor use `/paseo-advisor`; for a diff
review use the `reviewer` agent.
