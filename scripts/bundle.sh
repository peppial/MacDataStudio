#!/bin/bash
# Builds release binary and wraps it into build/DataStudio.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=build/DataStudio.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/DataStudio" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
codesign --force -s - "$APP"
