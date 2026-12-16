#!/bin/zsh
# Builds the two release downloads into dist/:
#   AskAI-<version>.zip                  the addon (an AskAI folder for Interface/AddOns)
#   AskAI-Companion-macOS-<version>.zip  the menu-bar app
# The version comes from "## Version:" in AskAI.toc.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(sed -n 's/^## Version: *//p' AskAI.toc | tr -d '\r')
APP_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' companion/macos/Info.plist)
if [[ "$VERSION" != "$APP_VERSION" ]]; then
    echo "AskAI.toc says $VERSION but Info.plist says $APP_VERSION: make them match." >&2
    exit 1
fi
DIST="$PWD/dist"
rm -rf "$DIST"
mkdir -p "$DIST/stage/AskAI"

# Addon: only what the game needs.
cp AskAI.toc *.lua icon.tga README.md "$DIST/stage/AskAI/"
[[ -f LICENSE ]] && cp LICENSE "$DIST/stage/AskAI/"
ditto -c -k --norsrc --noextattr --keepParent "$DIST/stage/AskAI" "$DIST/AskAI-$VERSION.zip"

# Companion: a separate build, so the app you run yourself is left alone.
companion/macos/build.sh "$DIST/stage/Ask AI.app" universal
# Installed apps only accept updates signed with the same certificate.
if ! codesign -d -r- "$DIST/stage/Ask AI.app" 2>&1 | grep -q 'certificate leaf'; then
    echo "The release app must be signed with the Ask AI certificate (see README, Development)." >&2
    exit 1
fi
ditto -c -k --norsrc --noextattr --keepParent "$DIST/stage/Ask AI.app" "$DIST/AskAI-Companion-macOS-$VERSION.zip"

rm -rf "$DIST/stage"
echo
ls -lh "$DIST"
