#!/bin/bash
# Puts patchscribe-validate and patchscribe-screenshots in tools/, from this repository's release
# tools-<TOOLS_VERSION> (scripts/tools.env). PATCHSCRIBE_TOOLS=<folder> uses tools already there
# instead (a PatchScribe build's, say). Prints the folder.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${PATCHSCRIBE_TOOLS:-}" ]]; then
    echo "$PATCHSCRIBE_TOOLS"
    exit 0
fi

# shellcheck source=tools.env
source "$root/scripts/tools.env"
repo="${GITHUB_REPOSITORY:-jboone100/patchscribe-devices}"
name="patchscribe-tools-${TOOLS_VERSION}-macos"
dest="$root/tools"
if [[ ! -x "$dest/$name/patchscribe-validate" ]]; then
    mkdir -p "$dest"
    curl -fsSL -o "$dest/$name.zip" "https://github.com/$repo/releases/download/tools-${TOOLS_VERSION}/$name.zip"
    ditto -x -k "$dest/$name.zip" "$dest"
    rm "$dest/$name.zip"
fi
echo "$dest/$name"
