#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="屏幕绘制"
EXECUTABLE="RedFrame"
APP_BUNDLE="$ROOT/dist/$APP_NAME.app"

mkdir -p "$ROOT/dist"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

swiftc "$ROOT/Sources/main.swift" -o "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE"
cp "$ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ROOT/Resources/BravuraText.otf" "$APP_BUNDLE/Contents/Resources/BravuraText.otf"

codesign --force --sign - "$APP_BUNDLE"

echo "Built: $APP_BUNDLE"
