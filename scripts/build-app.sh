#!/usr/bin/env bash
# Builds a release binary and assembles "$HOME/Applications/Orca Gate.app".
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$HOME/Applications/Orca Gate.app"

cd "$ROOT"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/OrcaGate"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/OrcaGate"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "$APP"
