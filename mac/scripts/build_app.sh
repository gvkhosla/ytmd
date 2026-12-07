#!/bin/sh
# Builds the Rust engine, the Swift app, and a signed .app bundle.
#
#   sh scripts/build_app.sh [--debug]
#
# Produces dist/ytmd.app. No Xcode project or external assets.
# Cargo downloads dependencies on the first build.

set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="release"
if [ "${1:-}" = "--debug" ]; then
  configuration="debug"
fi

# Package.swift always links the release Rust library, even for Swift debugging.
echo "==> Rust engine (release)"
cargo build --manifest-path "$root/core/Cargo.toml" --release

echo "==> Swift app (${configuration})"
swift build --package-path "$root/app" -c "$configuration"

binary="$(swift build --package-path "$root/app" -c "$configuration" --show-bin-path)/ytmd"
if [ ! -x "$binary" ]; then
  echo "build failed: $binary missing" >&2
  exit 1
fi

echo "==> Icon"
if [ ! -f "$root/app/Resources/AppIcon.icns" ]; then
  mkdir -p "$root/app/Resources"
  work="$(mktemp -d)"
  swift "$root/scripts/make_icon.swift" "$work" >/dev/null
  iconutil -c icns "$work/AppIcon.iconset" -o "$root/app/Resources/AppIcon.icns"
  rm -rf "$work"
fi

echo "==> Bundle"
app="$root/dist/ytmd.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/ytmd"
cp "$root/app/Info.plist" "$app/Contents/Info.plist"
cp "$root/app/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
# Inter (SIL OFL 1.1) is registered at launch from the bundle; see Fonts.swift.
cp -R "$root/app/Resources/Fonts" "$app/Contents/Resources/Fonts"
# The ytmd CLI and its agent skill ship inside the app; see BundledCLI.swift.
mkdir -p "$app/Contents/Resources/cli"
for file in ytmd SKILL.md LICENSE; do
  cp "$root/../$file" "$app/Contents/Resources/cli/$file"
done
chmod 755 "$app/Contents/Resources/cli/ytmd"
printf 'APPL????' > "$app/Contents/PkgInfo"

codesign --force --sign - --timestamp=none "$app" >/dev/null 2>&1 || \
  echo "warning: ad-hoc signing failed; the app still runs locally" >&2

echo "==> Done"
du -sh "$app" | awk '{print "   bundle: " $1}'
ls -l "$app/Contents/MacOS/ytmd" | awk '{print "   binary: " int($5/1048576) " MB"}'
echo "   open $app"
