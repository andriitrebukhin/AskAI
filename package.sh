#!/bin/zsh
# Builds the two release downloads into dist/:
#   AskAI-<version>.zip                  the addon (an AskAI folder for Interface/AddOns)
#   AskAI-Companion-macOS-<version>.zip  the menu-bar app
# The version comes from "## Version:" in AskAI.toc.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(sed -n 's/^## Version: *//p' AskAI.toc | tr -d '\r')
DIST="$PWD/dist"
rm -rf "$DIST"
mkdir -p "$DIST/stage/AskAI"

# Addon: only what the game needs.
cp AskAI.toc *.lua icon.tga README.md "$DIST/stage/AskAI/"
[[ -f LICENSE ]] && cp LICENSE "$DIST/stage/AskAI/"
ditto -c -k --norsrc --noextattr --keepParent "$DIST/stage/AskAI" "$DIST/AskAI-$VERSION.zip"

# Companion: a separate build, so the app you run yourself is left alone.
companion/macos/build.sh "$DIST/stage/Ask AI.app" universal
ditto -c -k --norsrc --noextattr --keepParent "$DIST/stage/Ask AI.app" "$DIST/AskAI-Companion-macOS-$VERSION.zip"

rm -rf "$DIST/stage"
echo
ls -lh "$DIST"
