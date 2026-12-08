#!/bin/zsh
# Builds "Ask AI.app" next to the companion folder's other files.
# Needs the Xcode command line tools (swiftc).
set -euo pipefail
cd "$(dirname "$0")"

APP="../Ask AI.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate with: swift make_icon.swift
swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 \
    -o "$APP/Contents/MacOS/AskAI" main.swift
# Ad-hoc signature: macOS ties the Accessibility permission to this exact build,
# so the permission has to be granted again after every rebuild.
codesign --force --sign - "$APP"
echo "Built $APP"
