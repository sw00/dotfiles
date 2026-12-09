# skills-add — install a third-party skill, record where it came from, and link it
# to every harness on this host.
#
# The repo tracks the SOURCE, not the content. Copying a skill's files into this
# repo would make a fork of upstream code that nobody updates, so the record is
# one line in base/skills/.agents/.skill-pins.txt; skills-sync replays it and
# check.sh holds the list to account. A skill WRITTEN for this repo is a
# different thing: it belongs in a stow package and is committed.
#
# MANUAL ONLY. Nothing schedules this, and bootstrap never installs skills.
#
# Usage: skills-add <source> -s <name>
#        skills-add -R|--remove <name>
#   skills-add vercel-labs/agent-skills -s web-design-guidelines
#   skills-add mattpocock/skills -s tdd
#   skills-add -R tdd
function skills-add --description 'Install a third-party skill, pin its source, and link it to Claude Code'
    argparse --name=skills-add 'h/help' 's/skill=' 'R/remove' -- $argv
    or begin
        echo 'Usage: skills-add <source> -s <name> | skills-add -R <name>' >&2
        return 2
    end
    if set -q _flag_help
        echo 'Usage: skills-add <source> -s <name> | skills-add -R <name>'
        return 0
    end
    if not command -q npx
        echo 'skills-add: npx not found — the skills CLI needs Node.js 22.20+' >&2
        return 1
    end

    set -l repo "$HOME/dotfiles"
    set -q DOTFILES; and test -n "$DOTFILES"; and set repo "$DOTFILES"
    set -l pins (__skills_pins)
    set -l shared "$HOME/.agents/skills"
    if not test -f $pins
        echo "skills-add: no pin list at $pins (stow base/skills first)" >&2
        return 1
    end

    set -l name
    set -l src
    if set -q _flag_remove
        if test (count $argv) -ne 1
            echo 'Usage: skills-add -R <name>' >&2
            return 2
        end
        set name $argv[1]
    else
        if test (count $argv) -ne 1; or not set -q _flag_skill[1]
            echo 'Usage: skills-add <source> -s <name>' >&2
            return 2
        end
        set src $argv[1]
        set name $_flag_skill
    end

    # A name reaches a file the owner edits by hand and a CLI argument, so it is
    # validated rather than trusted. It is also why the pin filter is an awk field
    # compare and not an ERE: one bad -R would otherwise match every line and take
    # the whole list with it.
    if not string match -qr '^[a-z0-9][a-z0-9-]*$' -- $name
        echo "skills-add: '$name' is not a skill name (lowercase letters, digits, hyphens)" >&2
        return 2
    end

    if set -q _flag_remove
        npx -y skills@latest remove $name -g -y
        or begin
            echo "skills-add: the CLI could not remove $name; the pin line is untouched" >&2
            return 1
        end
        # A leftover pin would be reinstalled by the next skills-sync, which is the
        # silent half-state worth avoiding.
        if not __skills_set_pin $pins $name
            echo "skills-add: could not rewrite $pins — the pin is still there" >&2
            return 1
        end
        # A symlink is ours to remove. A real directory is a copy the CLI made
        # when it was not given `-a pi`; leaving it keeps Claude loading a skill
        # the repo says is gone. The app's own skills are off limits.
        if test -L "$HOME/.claude/skills/$name"
            command rm -f "$HOME/.claude/skills/$name"
        else if test -d "$HOME/.claude/skills/$name"; and not string match -q 'paseo*' -- $name
            command rm -rf "$HOME/.claude/skills/$name"
        end
        if test -d "$shared/$name"
            echo "skills-add: $name is still in $shared (the CLI left it); the pin is gone" >&2
            return 1
        end
        command -q stow; and stow --restow --no-folding -d "$repo/base" -t "$HOME" skills
        echo "skills-add: removed $name, its pin, and its Claude link"
        git -C $repo status --short base/skills
        return 0
    end

    # -a pi: pi reads the shared dir, so the CLI must not also copy the skill into
    # ~/.claude/skills. That fan-out is __skills_link_claude's job, so Claude ends
    # up with a link to the one copy instead of an independent duplicate.
    npx -y skills@latest add $src -s $name -g -a pi --copy -y
    or begin
        echo "skills-add: the installer failed; no pin was recorded" >&2
        return 1
    end
    if not test -d "$shared/$name"
        echo "skills-add: no $shared/$name — check the skill name the source publishes" >&2
        return 1
    end
    if not __skills_set_pin $pins $name $src
        echo "skills-add: $name is installed but $pins could not be rewritten" >&2
        return 1
    end

    if command -q stow
        stow --restow --no-folding -d "$repo/base" -t "$HOME" skills
        or echo 'skills-add: stow failed — ~/.agents/.skill-pins.txt may not be linked' >&2
    end
    __skills_link_claude $name
    or echo "skills-add: $name is installed but not linked into ~/.claude/skills" >&2

    echo "skills-add: installed $name from $src and pinned it"
    git -C $repo status --short base/skills
    echo "  review the pin, then commit: git -C $repo add base/skills && git -C $repo commit"
end
