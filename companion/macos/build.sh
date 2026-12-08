#!/bin/zsh
# Builds "Ask AI.app". Needs the Xcode command line tools (swiftc).
#   ./build.sh                  -> ../Ask AI.app, for this Mac only
#   ./build.sh <path> universal -> app at <path> for both Apple silicon and Intel
set -euo pipefail
cd "$(dirname "$0")"

APP="${1:-../Ask AI.app}"
MODE="${2:-native}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate with: swift make_icon.swift

BIN="$APP/Contents/MacOS/AskAI"
if [[ "$MODE" == "universal" ]]; then
    swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 -o "$BIN.arm64" main.swift
    swiftc -O -swift-version 5 -target x86_64-apple-macosx13.0 -o "$BIN.x86_64" main.swift
    lipo -create -output "$BIN" "$BIN.arm64" "$BIN.x86_64"
    rm "$BIN.arm64" "$BIN.x86_64"
else
    swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -o "$BIN" main.swift
fi

# Ad-hoc signature: macOS ties the Accessibility permission to this exact build,
# so the permission has to be granted again after every rebuild.
codesign --force --sign - "$APP"
echo "Built $APP"
