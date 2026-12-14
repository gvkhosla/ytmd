#!/bin/sh
# Build ytmd-app for the iOS simulator and wrap it in an .app bundle.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
IPHONEOS_DEPLOYMENT_TARGET=15.0 cargo build --target aarch64-apple-ios-sim "$@"
app="$here/target/ios-sim/ytmd.app"
mkdir -p "$app"
cp "$here/target/aarch64-apple-ios-sim/debug/ytmd-app" "$app/ytmd-app"
cp "$here/ios/Info.plist" "$app/Info.plist"
codesign --force --sign - "$app" >/dev/null
echo "$app"
