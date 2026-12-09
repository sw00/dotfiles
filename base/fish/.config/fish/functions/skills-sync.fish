# skills-sync — rebuild this host's third-party skills from the repo's pin list.
#
# The repo records sources, not content (base/skills/.agents/.skill-pins.txt), so
# a restore is a replay: install each pin with the skills CLI, then link the
# result into Claude Code, which does not read ~/.agents/skills. Nothing here
# commits a skill's files; see docs/SKILLS.md for why.
#
# MANUAL ONLY, like agents-update: this downloads, so bootstrap must stay offline.
# Run it on a fresh machine, or to repair one whose skills drifted.
#
# Usage: skills-sync
function skills-sync --description 'Install every pinned third-party skill on this host'
    set -l repo "$HOME/dotfiles"
    set -q DOTFILES; and test -n "$DOTFILES"; and set repo "$DOTFILES"
    set -l pins (__skills_pins)
    set -l failed 0

    if not command -q npx
        echo 'skills-sync: npx not found — the skills CLI needs Node.js 22.20+' >&2
        return 1
    end
    if not test -f $pins
        echo "skills-sync: no pin list at $pins (stow base/skills first)" >&2
        return 1
    end

    # Any whitespace separates the pair, matching check.sh's parser: a line it
    # counts as an owner must be a line this command installs.
    for line in (string replace -r '#.*$' '' < $pins)
        set -l trimmed (string trim -- $line)
        # A malformed line is loud: check.sh counts any line with a name as an
        # owner, so skipping it here would leave the check green on a host that
        # never installs the skill.
        if not string match -qr '^\S+\s+\S+' -- $trimmed
            echo "skills-sync: malformed pin line, want name and source: $trimmed" >&2
            set failed 1
            continue
        end
        set -l parts (string match -rg '^(\S+)\s+(\S+)$' -- $trimmed)
        echo "skills-sync: installing $parts[1] from $parts[2]"
        # -a pi for the same reason as in skills-add: pi reads the shared dir, so
        # the CLI must not also copy the skill into ~/.claude/skills and split the
        # single source of truth.
        npx -y skills@latest add $parts[2] -s $parts[1] -g -a pi --copy -y
        or set failed 1
    end

    if command -q stow
        stow --restow --no-folding -d "$repo/base" -t "$HOME" skills
        or set failed 1
    end

    __skills_link_claude
    or set failed 1
    return $failed
end
