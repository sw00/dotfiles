# __skills_link_claude — give Claude Code the shared user skills.
#
# Claude Code reads ~/.claude/skills, NOT ~/.agents/skills: its docs list only the
# .claude paths, and the `skills` CLI bridges the gap by creating links rather
# than by teaching Claude the shared directory. Pi, PiG and any universal agent
# read ~/.agents/skills directly, so this fan-out exists for Claude alone.
#
# Per-skill links, not a directory link: the Paseo app keeps real directories for
# its own skills in the same place and rewrites them on update.
#
# Usage: __skills_link_claude [names...]   (no names = every shared skill)
function __skills_link_claude --description 'Link the shared user skills into ~/.claude/skills'
    # Not --argument-names: that binds ONE argument, so a caller passing two
    # names would silently link the first and return success.
    set -l names $argv
    set -l agents "$HOME/.agents/skills"
    set -l claude "$HOME/.claude/skills"
    # A host without Claude Code has nothing to link into.
    test -d $claude; or return 0
    test -d $agents; or return 0

    if not set -q names[1]
        set names
        for d in $agents/*/
            set -a names (basename $d)
        end
    end

    set -l rc 0
    for name in $names
        string match -q 'paseo*' -- $name; and continue
        test -d "$agents/$name"; or continue
        set -l link "$claude/$name"
        if test -L $link
            # A link to nothing means the skill was removed outside skills-add:
            # drop it and relink, or Claude keeps advertising a skill with no
            # SKILL.md and check.sh cannot see it (it only looks for a name).
            if test -e $link
                continue
            end
            command rm -f $link
        else if test -e $link
            echo "__skills_link_claude: $link exists and is not a symlink — left alone" >&2
            set rc 1
            continue
        end
        ln -s "../../.agents/skills/$name" $link
        or begin
            echo "__skills_link_claude: could not link $link" >&2
            set rc 1
        end
    end
    return $rc
end
