# __skills_set_pin — rewrite the skill pin list: drop the line for one skill and,
# when a source is given, append it again.
#
# The pin list is a file the owner edits by hand, so the rewrite goes through a
# temp file and replaces the real one only on success. The first cut of this
# piped a filter straight over the file and truncated the whole list when the
# filter failed, with no error; check.sh holds that.
#
# Its own file rather than a helper inside skills-add: fish autoloads by file
# name, so a nested definition cannot be tested without running the command.
#
# Usage: __skills_set_pin <pins-file> <name> [source]   (no source = drop only)
function __skills_set_pin --description 'Drop one skill from the pin list, then append it if a source is given'
    set -l pins $argv[1]
    set -l name $argv[2]
    set -l source $argv[3]
    set -l tmp (mktemp)
    awk -v n=$name '$1 != n' $pins > $tmp
    or begin
        command rm -f $tmp
        return 1
    end
    if set -q source[1]
        printf '%s\t%s\n' $name $source >> $tmp
    end
    mv $tmp $pins
end
