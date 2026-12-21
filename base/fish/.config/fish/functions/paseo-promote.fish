# paseo-promote — fold a Paseo desktop-settings UI edit back into the repo, restore
# the stow link, and print the paseo commit worklist.
#
# Two paseo files are tracked:
#   hosts/mbpm3/paseo/.paseo/config.json   the daemon config (agent profiles,
#                                          providers, cors, relay, and the
#                                          plugins/pluginRegistries/pluginsEnabled
#                                          keys a UI plugin install writes). Its
#                                          writers realpath before rename, so an
#                                          app edit lands in the tracked file
#                                          directly and needs no repair (GOTCHAS).
#   desktop-settings.json                  the desktop app's settings. Its writer
#                                          renames with NO realpath, so an in-app
#                                          toggle replaces the stow link with a
#                                          plain file and the repo copy goes stale
#                                          (GOTCHAS). This command repairs that,
#                                          for either tracked platform path:
#                                          macOS ~/Library/Application Support/Paseo
#                                          -> os/macos/paseo, Linux
#                                          ~/.config/Paseo -> os/linux/paseo-desktop.
#
# Manual only: never called from bootstrap.
function paseo-promote --description 'Copy a UI-written Paseo desktop-settings.json into the repo and restore the stow link'
    set -l repo "$HOME/dotfiles"
    set -q DOTFILES; and test -n "$DOTFILES"; and set repo "$DOTFILES"

    set -l mac_live "$HOME/Library/Application Support/Paseo/desktop-settings.json"
    set -l linux_live "$HOME/.config/Paseo/desktop-settings.json"
    set -l tracked
    set -l live
    set -l stow_parent
    set -l stow_pkg
    set -l worklist

    # The live path picks the platform: the tests run one fixture per OS on
    # whichever host CI is, and a real host only has its own app path.
    if test -L "$mac_live"; or test -e "$mac_live"
        set live "$mac_live"
        set tracked "$repo/os/macos/paseo/Library/Application Support/Paseo/desktop-settings.json"
        set stow_parent "$repo/os/macos"
        set stow_pkg paseo
        set worklist hosts/mbpm3/paseo os/macos/paseo
    else if test -L "$linux_live"; or test -e "$linux_live"
        set live "$linux_live"
        set tracked "$repo/os/linux/paseo-desktop/.config/Paseo/desktop-settings.json"
        set stow_parent "$repo/os/linux"
        set stow_pkg paseo-desktop
        set worklist os/linux/paseo-desktop os/wsl/windows/paseo os/wsl/paseo hosts/x13yg2/paseo
    else
        echo "paseo-promote: no live desktop-settings.json at $mac_live or $linux_live — stow not applied?" >&2
        return 1
    end

    if not test -f "$tracked"
        echo "paseo-promote: no tracked file at $tracked" >&2
        return 1
    end

    if test -L "$live"
        echo 'paseo-promote: desktop-settings.json is still the stow link — nothing to repair'
    else if test -f "$live"
        if not command -q stow
            echo 'paseo-promote: stow not found — copy the file into the repo and restow by hand' >&2
            return 1
        end
        if cmp -s "$live" "$tracked"
            echo 'paseo-promote: live file is byte-identical to the tracked copy — restoring the link'
        else
            cp "$live" "$tracked"; or return 1
            echo 'paseo-promote: copied the UI-written desktop-settings.json into the repo'
        end
        rm -f "$live"
        if not stow --restow --no-folding -d "$stow_parent" -t "$HOME" $stow_pkg
            echo "paseo-promote: stow failed — re-run: stow --restow --no-folding -d $stow_parent -t $HOME $stow_pkg" >&2
            return 1
        end
    else
        echo "paseo-promote: no live desktop-settings.json at $live — stow not applied?" >&2
        return 1
    end

    # shortcut: bytes bootstrap parked under .pre-dotfiles-* are printed, never
    # auto-merged — folding them would rewrite the repo without a review. Upgrade
    # if a parked file ever needs a three-way merge.
    for f in (find (dirname "$live") -maxdepth 1 -name 'desktop-settings.json.pre-dotfiles-*' 2>/dev/null)
        echo "paseo-promote: earlier bytes parked at $f — diff against the repo copy before deleting them"
    end

    echo 'paseo-promote: review and commit:'
    if git -C "$repo" rev-parse --git-dir >/dev/null 2>&1
        git -C "$repo" status --short $worklist
    else
        echo "paseo-promote: $repo is not a git repository"
    end
end
