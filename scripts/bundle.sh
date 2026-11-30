#!/bin/zsh
# Builds a release binary and wraps it in build/MidiSynth.app (ad-hoc signed).
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MidiSynth"
APP=build/MidiSynth.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MidiSynth"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null

echo "Built $APP ($(du -sh "$APP" | cut -f1))"
echo "Run:     open $APP"
echo "Install: cp -R $APP /Applications/"
