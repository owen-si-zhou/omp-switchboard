#!/bin/sh
set -e
cd "$(dirname "$0")"
mkdir -p build/OmpSwitchboard.app/Contents/MacOS
clang -fobjc-arc -framework Cocoa -framework Foundation -framework Carbon -framework QuartzCore -framework ApplicationServices app/main.m -o build/OmpSwitchboard.app/Contents/MacOS/OmpSwitchboard
cp app/Info.plist build/OmpSwitchboard.app/Contents/Info.plist
codesign --force --sign - build/OmpSwitchboard.app >/dev/null 2>&1 || true
echo "built: build/OmpSwitchboard.app"
