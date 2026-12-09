# __skills_pins — the one place that knows where the pin list lives.
#
# It is written in the repo (so a diff reviews it) and stowed into ~/.agents (so
# the host can read it). skills-add and skills-sync both ask here rather than
# repeating the path: if they drifted apart, one would write pins the other never
# reads, and nothing would say so.
#
# Usage: set -l pins (__skills_pins)
function __skills_pins --description 'Print the path of the skill pin list'
    set -l repo "$HOME/dotfiles"
    set -q DOTFILES; and test -n "$DOTFILES"; and set repo "$DOTFILES"
    echo "$repo/base/skills/.agents/.skill-pins.txt"
end
