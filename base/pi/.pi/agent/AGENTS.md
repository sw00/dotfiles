# Global rules

## Prose

Applies to everything a human reads: reports, comments, commit messages, docs,
including anything a skill or subagent writes.

- Lead with the gist, then the detail.
- Active voice: "the check fails the build", not "the build is failed".
- Name the file, command or number, not "the issue".
- One term per thing. Define a label you coin, or don't coin it.
- Short sentences, full ones. Keep "because" and "so".
- State real uncertainty once, including what you didn't verify. Cut other hedges.
- Bullets for parallel items only. Reasoning stays prose.
- No nested parentheticals.

## Web search hygiene

Never put secrets, proprietary code, internal hostnames, or client-identifying
details into search queries or fetched URLs. Generalize first: the library's
error, not your code; the public concept, not the project.

## Web retrieval routing

`fetch_content` for a known URL; empty = bot-blocking, report it, don't
retry. `auth: true` only on explicit request.

## Agent skills location

Project skills: `.agents/skills/`, never `.pi/skills/`. User skills: `~/.agents/skills/`;
Claude Code does not read that — link into `~/.claude/skills`; `docs/SKILLS.md`.

## Process safety

Before killing a process, walk ancestry from `$$`. If it is your own parent,
say what dies with it (this session, its tmux server) and let the user choose.

## Waiting on long-running work

One blocking call (`gh run watch --exit-status`), never a `sleep` loop; never
wait in an expensive-model session.
