#!/bin/sh
# Builds dist/ytmd beta.app and dist/ytmd-mac-arm64.zip. Needs Blood 0.0.23.
# yt-dlp is the same pinned, checksummed build ytmd for Mac ships; mac/scripts/build_app.sh has the pin.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$here/.." && pwd)"
cd "$here"
version="$(sed -n 's/^ *version: "\(.*\)"/\1/p' package.blood)"
tools/embed.sh
blood="${BLOOD:-$HOME/.blood/toolchains/v0.0.23/blood}"
"$blood" pkg fetch
"$blood" build -o ytmd-app

app="dist/ytmd beta.app"
rm -rf dist && mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp ytmd-app "$app/Contents/MacOS/ytmd-app"
icons="$(mktemp -d)"
swift "$repo/mac/scripts/make_icon.swift" "$icons" >/dev/null
iconutil -c icns "$icons/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$icons"
cp "$repo/LICENSE" "$app/Contents/Resources/"
sed "s/@VERSION@/$version/g" tools/Info.plist > "$app/Contents/Info.plist"
printf 'APPL????' > "$app/Contents/PkgInfo"

tag="$(sed -n 's/^ytdlp_tag="\(.*\)"/\1/p' "$repo/mac/scripts/build_app.sh")"
sum="$(sed -n 's/^ytdlp_sha256="\(.*\)"/\1/p' "$repo/mac/scripts/build_app.sh")"
cache="$HOME/Library/Caches/ytmd-build/$tag"
if [ ! -f "$cache/yt-dlp_macos.zip" ]; then
    mkdir -p "$cache"
    curl -fsSL --max-time 600 -o "$cache/part" "https://github.com/yt-dlp/yt-dlp/releases/download/$tag/yt-dlp_macos.zip"
    mv "$cache/part" "$cache/yt-dlp_macos.zip"
fi
echo "$sum  $cache/yt-dlp_macos.zip" | shasum -a 256 -c - >/dev/null || { echo "yt-dlp doesn't match its pinned checksum" >&2; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
ditto -x -k "$cache/yt-dlp_macos.zip" "$work"
dest="$app/Contents/Resources/yt-dlp"
mkdir -p "$dest"
ditto "$work/_internal" "$dest/_internal"
cp "$work/yt-dlp_macos" "$dest/yt-dlp"; chmod 755 "$dest/yt-dlp"
cp "$repo/mac/scripts/yt-dlp-LICENSE" "$dest/LICENSE"
# Each binary is signed as a copy outside the tree: codesign finds PyInstaller's Python.framework ambiguous in place.
find "$dest" -type f -exec file --no-pad {} + | awk -F': ' '$2 ~ /^Mach-O/ && $1 !~ /\(for architecture/ && !seen[$1]++ {print $1}' |
while IFS= read -r binary; do
    cp "$binary" "$work/one"
    codesign --force --sign - --timestamp=none "$work/one" 2>/dev/null
    cat "$work/one" > "$binary"
done
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --keepParent "$app" dist/ytmd-mac-arm64.zip
(cd dist && shasum -a 256 ytmd-mac-arm64.zip > SHA256SUMS)
echo "built $app $version"; ls -la dist/ytmd-mac-arm64.zip
