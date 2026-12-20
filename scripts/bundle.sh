#!/bin/bash
# Builds release binary and wraps it into build/MacDataStudio.app, signed with "MacDataStudio Dev"
# (scripts/make-signing-cert.sh) if present, else ad-hoc (Keychain then asks again after every rebuild).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=build/MacDataStudio.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MacDataStudio" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
ID=-
security find-certificate -c "MacDataStudio Dev" >/dev/null 2>&1 && ID="MacDataStudio Dev"
codesign --force -s "$ID" "$APP"
