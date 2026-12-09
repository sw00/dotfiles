# Skills: what the repo records, and how a host gets it

> **Status:** current as of 2026-12-09. Prior art and sources:
> [`docs/SKILLS-PRIOR-ART.md`](SKILLS-PRIOR-ART.md).

A skill is a directory with a `SKILL.md`: YAML frontmatter carrying `name` (equal
to the directory name) and `description`, then the instructions. User-scope
skills are third-party prompt text that runs with full agent permissions.

**The repo records where a third-party skill came from, never a copy of it.**
Committing a skill's files would fork upstream code that nobody here updates, so
the record is one line in `base/skills/.agents/.skill-pins.txt`. A skill written
*for* this repo is the opposite case: it is our code, so it lives in a stow
package and is committed.

## Three owners, and nothing else

| owner | where the content lives | what the repo records | fits |
|---|---|---|---|
| **pinned** | `~/.agents/skills/<name>/`, installed by the skills CLI | a line in `.skill-pins.txt` | third-party skills |
| **authored** | a stow package, e.g. `base/pi/.pi/agent/skills/<name>/` | the skill itself | `make-it-so`, `pairing` — pi-native, they call `subagent` |
| **app** | `~/.agents/skills/paseo*`, written by Paseo | nothing — `check.sh` exempts the `paseo*` prefix | the app's own six |

`check.sh` fails on a `~/.agents/skills` directory with no owner, and on a shared
skill Claude Code cannot see. That is the enforcement surface.

An authored skill that other harnesses must read would be stowed from a package
into `~/.agents/skills`; none exists yet, so `base/skills` currently ships only
the pin list.

## Skill, or prompt template?

Both become a `/` command, so what decides is what the text needs. A **prompt
template** (`base/pi/.pi/agent/prompts/`, expanded to `/name` before it reaches
the agent) fits a command you invoke by name, that reads no other files:
`wrap-up`, `status`, `second-opinion`. A **skill** fits text the model must route to on its
own — `description` sits in the prompt, the body loads on demand — or text that
cites reference files: `archify`'s manuals, `codebase-design`'s two companions.
Pinned skills stay in upstream's shape; we do not rewrite them to fit our layout.

## Adding a third-party skill

```fish
skills-add vercel-labs/agent-skills -s web-design-guidelines
skills-add mattpocock/skills -s tdd
skills-add -R tdd          # remove: uninstall, drop the pin, drop the Claude link
```

It installs with `npx skills add … -g -a pi --copy`, appends the pin, restows so
the list reaches `~/.agents/.skill-pins.txt`, and links the skill into
`~/.claude/skills`. Commit the pin line. Adding the same name again replaces its
pin, which is how you move a source or add a `@ref`.

`-a pi` matters: pi reads the shared directory itself, so without it the CLI also
copies the skill into `~/.claude/skills` as an independent duplicate, and Claude
then reads a copy that no link management knows about.

## Restoring or repairing a host

```fish
skills-sync
```

Replays every pin, restows, and rebuilds the Claude links. Manual only — bootstrap
must work offline, so nothing in it installs skills.

## Updating

Re-run `skills-add <source> -s <name>` for the skill you want to move. Do not
trust `npx skills update -g`: it has reported "up to date" while the same skills
sat at two different commits in the host lockfile.

A pin of `owner/repo` follows the default branch, so two hosts can hold different
content from one pin. Add `@ref` (`owner/repo@v1.2.3`) when that matters; the
commit the CLI resolved is recorded only in the host-local
`~/.agents/.skill-lock.json`.

Size decides nothing: a 23M skill with a node binary (`archify`) and an 8K
markdown one are both pins, because neither is our code.

## Why Claude Code needs its own link

Claude Code reads `~/.claude/skills`, not `~/.agents/skills`; its docs list only
the `.claude` paths, and the `skills` CLI bridges the gap by linking. Pi and PiG
scan `~/.agents/skills` directly and need nothing. So `__skills_link_claude`
creates one relative link per shared skill (`../../.agents/skills/<name>`),
skipping `paseo*` because the app keeps real directories there.

Codex would need the same fan-out from `~/.codex/skills`, per-skill rather than a
directory link, because it ships its own `.system` skills there. Nothing here does
that yet — this host does not run Codex.

## Not the same as this repo's project skills

`dotfiles/.agents/skills/` holds skills for working *in this repository*. They
load in this workspace only and never reach `$HOME`. User-scope skills live in
`~/.agents/skills`. Same directory name, different root, different lifecycle.

No skill lives there today: `typst` was the one, and it is third-party
(`lucifer1004/claude-skill-typst`), so it became a pin and now loads in every
workspace. Keeping a copy here meant curating upstream's 40 files by hand — the
fork the pin list exists to avoid.

## Troubleshooting

- **`check.sh` names a skill dir with no owner.** It is a copy nothing updates:
  `skills-add` it to record the source, or remove it.
- **A skill appears twice with different content.** Pi and PiG keep the first valid
  definition and warn. Compare `npx skills list -g` against a stale directory.
- **Claude Code cannot see a skill.** `fish -c __skills_link_claude` rebuilds every
  link; `check.sh` reports the gap as well.
