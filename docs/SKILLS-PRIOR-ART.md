# Third-party agent skills: what the ecosystem settled on

> **Status:** research note, 2026-12-07. Sources are primary: the spec, the CLI's
> own docs and lock format, vendor docs, one practitioner dotfiles write-up.
> **Superseded in one part:** "What this means for this repo" below proposed
> vendoring third-party skills into a project lock. That commits upstream's code
> into this repo, so it was rejected — a third-party skill is pinned by SOURCE
> instead. `docs/SKILLS.md` is the shipped design.

## The gist

Two standards emerged, and only one of them is about a *format*.

- **Format:** the Agent Skills spec at [agentskills.io](https://agentskills.io/specification).
  A skill is a directory with a `SKILL.md` carrying `name` + `description`
  frontmatter; everything else is optional. Originally Anthropic's, released open
  (Apache-2.0), and the spec is silent on where skills install and how they are
  distributed.
- **Distribution:** [`vercel-labs/skills`](https://github.com/vercel-labs/skills) —
  `npx skills` — has become the de-facto package manager. It copies the npm model
  exactly: a committed `skills-lock.json`, content hashes, git commit pinning,
  `install` restore, `--frozen-lockfile` in CI, `check` as a drift gate, and a
  registry at [skills.sh](https://skills.sh).

Nothing found manages *third-party* skills from a dotfiles repo as a first-class
case. Practitioners vendor skill folders into the dotfiles repo by hand and
symlink them into each agent's directory. The lockfile workflow belongs to the
project repo, not the dotfiles repo — that split is the gap this repo has to
bridge itself.

## The format standard

The spec defines structure and progressive disclosure, nothing about install.

- Required: `name` (1–64 chars, `a-z0-9-`, no leading/trailing/doubled hyphen,
  must match the parent directory) and `description` (1–1024 chars). Optional:
  `license`, `compatibility`, `metadata`, `allowed-tools` (experimental).
- Progressive disclosure is the point: `name`+`description` (~100 tokens) load at
  startup, the body loads on activation, `scripts/`/`references/`/`assets/` load on
  demand. The spec recommends a body under 5000 tokens / 500 lines.
- `skills-ref validate ./my-skill` is the reference validator.

The spec has no install path, no version field, no dependency concept. Every
distribution question is left to clients.

## The de-facto package manager

`npx skills` supports "Claude Code, Codex, Cursor, and 75 more" and installs by
copying or by symlinking agent dirs to one canonical `.agents/skills/<name>`.

| Command | What it does |
|---|---|
| `skills add <source> -s <name> -a <agents> [--copy]` | install from GitHub/GitLab/Azure/git URL, npm, a `/.well-known/agent-skills/` site, a direct SKILL.md or zip URL, or a local path; `@ref` pins a tag or commit |
| `skills install` | restore every skill recorded in `skills-lock.json` (npm `ci` equivalent); `--frozen-lockfile` fails on any hash mismatch |
| `skills sync` | link skills shipped inside npm dependencies (`skills/` dir or a `package.json` `skills` array) |
| `skills check` | report updates and local edits; **exits 1**, so it gates CI |
| `skills list` | per-skill status `tracked` / `modified` / `untracked` / `missing` |
| `skills update` | move pins forward; `--prune` removes project skills deleted upstream |
| `skills remove` | never deletes a folder the lock does not track |

`skills-lock.json` (v2) records per skill: `computedHash`, `installMode`,
`source`, `sourceType`, and for git sources `commit`. The hash algorithm is
specified in the README down to byte order, with test vectors. `skills install`
fetches the recorded `commit`, not the branch tip, so a restore still matches the
hash after upstream moves. `skills add` also runs skills.sh security audits and
refuses flagged skills unless `--bypass-audit`.

Scope: project installs land in `./.agents/skills/<name>/` with
`./skills-lock.json`; `-g` installs to `~/<agent>/skills/` with a host-local
global lock that has no content hash, so global installs cannot be frozen.

Measured on this machine, in a throwaway directory, `npx skills add ./src -a pi
--copy -y` produced exactly:

```
/tmp/skl-test/.agents/skills/my-skill/SKILL.md
/tmp/skl-test/skills-lock.json   # {"installMode": "copy", "source": "./src", "sourceType": "local", "computedHash": "…"}, version 2
```

No agent directory was created: the CLI classifies Pi as a *universal* agent that
reads `.agents/skills` itself. Agents that need a link get one.

## Agent directory facts that break the "one standard dir" assumption

- **Claude Code reads `~/.claude/skills/` and `.claude/skills/`.** Its docs never
  mention `.agents/`. The `skills` CLI bridges this by creating links under
  `.claude/skills/` pointing at the shared `.agents/skills/` copy.
  `base/pi/.pi/agent/AGENTS.md` in this repo says Claude Code reads
  `.agents/skills` directly; that claim is not supported by the docs.
- **PiG scans both** `~/.pig/agent/skills/` and `~/.agents/skills/`, plus project
  `.agents/skills/` and `.pig/skills/`, and does not scan `~/.pig/skills/`.
- **Codex needs per-skill links** into `~/.codex/skills/`, not a directory link,
  because it ships built-in `.system` skills in that directory.

## The vendor-blessed alternative: Claude Code plugins

Anthropic's distribution channel is the plugin marketplace: a plugin bundles
skills, agents, hooks and MCP servers, and enablement is per-scope through
`enabledPlugins` in `~/.claude/settings.json` (user), `.claude/settings.json`
(project) or `.claude/settings.local.json`. `anthropics/claude-plugins-official`
is the managed directory. Third-party marketplaces must be added explicitly and
do not auto-update by default. Skills from plugins are namespaced
`/plugin-name:skill-name`, which matters when the same skill also exists as a
loose folder.

This is a package manager in the sense of bundles and catalogues, not of
lockfiles: the pin lives in the plugin's own version, and the record lives in
Claude's settings, not in your repo.

## PiG's own channel

PiG treats skills as one resource kind inside a *package*:
`package.json` with a `pi.skills` glob list, installed by `pig install
npm:@scope/pkg` or `pig install git:…@v2#subdirectory=…`, and recorded in the
`packages` array of settings. Before 1.9-era `pi` this is the same model, and
this repo already uses it: the `ponytail` skills arrive from a package, which is
why they sit under `~/.pi/agent/git/github.com/…`. Duplicate skill names keep the
first definition and warn.

So this machine already has three delivery channels in play: pi/pig packages
(ponytail), stow (`make-it-so`, `pairing`, plus the `wrap-up`, `status` and
`second-opinion` prompts), and `npx skills` global installs
(`~/.agents/skills`).

## What dotfiles practitioners actually do

The one detailed public write-up,
[Jayanta Kurumathur, "Managing Five AI Coding Agents from a Single Dotfiles Repo"](https://www.jayantak.com/writing/managing-five-ai-agents-with-chezmoi/),
runs chezmoi with a dual model and hand-manages skills:

- Agent-editable config lives in `agents-source/`, listed in `.chezmoiignore`,
  reached through symlink targets so writes land in tracked files with no
  re-add step.
- One directory link covers skills for agents that read a whole dir:
  `~/.agents → agents-source`, then `~/.claude/skills → ../.agents/skills`,
  `~/.cursor/skills → ../.agents/skills`.
- Codex gets generated **per-skill** links from a `manifest.json`, because a
  directory link would collide with its built-in `.system` skills.
- A generator script (`dotfiles-sync-agent-links`) rebuilds the link templates and
  prunes stale ones; `--check` reports drift.
- Tracked vs ignored is drawn per file: `settings.json`, `CLAUDE.md`, `skills/`
  are tracked; `sessions/`, caches, `auth.json` are not.

Skills themselves are *vendored into the repo* and committed. Third-party skills
are not mentioned at all — the write-up assumes you write your own. The GNU stow
equivalent is the same chain built from stow packages instead of chezmoi
templates; the [stow-vs-chezmoi-vs-yadm comparison](https://www.bigiron.cc/guides/dotfiles-management-chezmoi-vs-stow-vs-yadm-vs-bare-git)
makes no different recommendation for agent skills.

## What this means for this repo

1. Do not invent a lock format. `base/skills` can be a *project* for
   `npx skills`: run `skills add` from `base/skills/` and the standard tool
   writes `base/skills/.agents/skills/<name>/` plus `base/skills/skills-lock.json`
   — tracked, hash-verified, restorable with `skills install --frozen-lockfile`,
   drift-gated with `skills check`.
2. Stowing `base/skills/.agents/skills` to `~/.agents/skills` reaches pi/pig and
   any universal agent, but **not** Claude Code, which needs `~/.claude/skills`
   links, and not Codex, which needs per-skill links. That fan-out is stow's job
   per host (`base/claude/.claude/skills/<name>` pointing at the shared copy), or
   the CLI's.
3. Skills too big to vendor cannot use the project lock at all: `--frozen-lockfile`
   hashes what is on disk. A 23M self-contained tool like `archify` stays a global
   `npx skills add -g`, and needs a tracked allowlist so a fresh host knows what to
   install.

## Not verified

- Whether Claude Code reads `.agents/skills` in practice despite the docs.
  Untested here; the docs say it does not.
- How widely the `package.json` `skills` array (the `antfu/skills-npm` spec) is
  adopted by package authors.
- Whether skills.sh audits cover non-GitHub sources. The add/update path is
  documented as auditing "public GitHub repository" skills only.
- Codex and Cursor directory behaviour beyond the practitioner write-up; neither
  vendor's docs were read for this note.
