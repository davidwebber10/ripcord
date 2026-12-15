#!/bin/zsh
# Install links only. Leave other tools and existing installations untouched.
set -euo pipefail
cd "${0:A:h:h}"
if [[ "$#" -gt 1 || ( "$#" == 1 && "$1" != --dispatch ) ]]; then
    echo 'Usage: scripts/install.sh [--dispatch]' >&2
    exit 2
fi
link_ripcord_item() {
    local source_path="$1" target_path="$2"
    if [[ -L "$target_path" && "$(readlink "$target_path")" == "$source_path" ]]; then
        return
    fi
    if [[ -e "$target_path" || -L "$target_path" ]]; then
        echo "An existing file is in the way at $target_path. Nothing there was replaced." >&2
        exit 1
    fi
    mkdir -p "${target_path:h}"
    ln -s "$source_path" "$target_path"
    echo "Linked $target_path"
}
if [[ ! -x "$PWD/dist/Ripcord.app/Contents/MacOS/Ripcord" ]]; then
    scripts/build.sh
fi
link_ripcord_item "$PWD/bin/ripcord" "$HOME/.local/bin/ripcord"
link_ripcord_item "$PWD/dist/Ripcord.app" "$HOME/Applications/Ripcord.app"
if [[ "${1:-}" == --dispatch ]]; then
    link_ripcord_item "$PWD/dispatch" "$HOME/.dispatch/skills/ripcord"
fi
echo 'Ready. Run ~/.local/bin/ripcord start'
