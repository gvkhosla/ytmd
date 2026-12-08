#!/bin/sh
# Builds the Rust engine, the Swift app, and a signed .app bundle.
#
#   sh scripts/build_app.sh [--debug]
#
# Produces dist/ytmd.app. No Xcode project or external assets.
# Cargo downloads dependencies on the first build.
#
# YTMD_BUNDLE_YTDLP controls the yt-dlp copy shipped inside the app, so
# people without a terminal never install it themselves:
#   auto      (default for release builds) download the official standalone
#             yt-dlp_macos from the latest yt-dlp release, verify it against
#             SHA2-256SUMS, and bundle it; if offline, reuse a verified cached
#             copy or build without it and say so.
#   required  the same, but fail the build if it can't be bundled.
#   off       (default for --debug) never download; the app finds yt-dlp on
#             PATH or Homebrew instead.

set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="release"
if [ "${1:-}" = "--debug" ]; then
  configuration="debug"
fi
if [ "$configuration" = "release" ]; then
  bundle_ytdlp="${YTMD_BUNDLE_YTDLP:-auto}"
else
  bundle_ytdlp="${YTMD_BUNDLE_YTDLP:-off}"
fi
case "$bundle_ytdlp" in
  auto|required|off) ;;
  *) echo "YTMD_BUNDLE_YTDLP must be auto, required, or off (got: $bundle_ytdlp)" >&2; exit 2 ;;
esac

# True when DIR holds a yt-dlp_macos matching DIR/SHA2-256SUMS.
verify_ytdlp() {
  [ -x "$1/yt-dlp_macos" ] && [ -f "$1/SHA2-256SUMS" ] || return 1
  expected="$(awk '$2 == "yt-dlp_macos" || $2 == "*yt-dlp_macos" {print $1}' "$1/SHA2-256SUMS")"
  actual="$(shasum -a 256 "$1/yt-dlp_macos" | awk '{print $1}')"
  [ -n "$expected" ] && [ "$expected" = "$actual" ]
}

# Prints the path of a verified yt-dlp_macos, downloading it if needed.
# Verified downloads are cached per release in dist/.yt-dlp-cache/TAG with
# their SHA2-256SUMS, and re-checked every time the cache is used.
fetch_ytdlp() {
  cache="$root/dist/.yt-dlp-cache"
  repo="https://github.com/yt-dlp/yt-dlp/releases"
  tag="$(curl -fsSLI --max-time 20 -o /dev/null -w '%{url_effective}' "$repo/latest" 2>/dev/null | sed -n 's#.*/releases/tag/##p')"
  if [ -z "$tag" ]; then
    cached="$(ls -1 "$cache" 2>/dev/null | sort | tail -n 1)"
    if [ -n "$cached" ] && verify_ytdlp "$cache/$cached"; then
      echo "   offline: reusing verified yt-dlp $cached from the cache" >&2
      echo "$cache/$cached/yt-dlp_macos"
      return 0
    fi
    echo "   could not reach GitHub to find the latest yt-dlp release" >&2
    return 1
  fi
  case "$tag" in
    *[!A-Za-z0-9._-]*) echo "   unexpected yt-dlp release tag: $tag" >&2; return 1 ;;
  esac
  target="$cache/$tag"
  if verify_ytdlp "$target"; then
    echo "$target/yt-dlp_macos"
    return 0
  fi
  # Staged inside the cache, so the final rename never crosses disks and an
  # interrupted build never leaves a partial copy under the tag's name.
  mkdir -p "$cache"
  work="$(mktemp -d "$cache/.tmp.XXXXXX")"
  if ! curl -fsSL --max-time 300 -o "$work/SHA2-256SUMS" "$repo/download/$tag/SHA2-256SUMS" ||
     ! curl -fsSL --max-time 600 -o "$work/yt-dlp_macos" "$repo/download/$tag/yt-dlp_macos"; then
    rm -rf "$work"
    echo "   download of yt-dlp $tag failed" >&2
    return 1
  fi
  chmod 755 "$work/yt-dlp_macos"
  if ! verify_ytdlp "$work"; then
    rm -rf "$work"
    echo "   yt-dlp_macos $tag does not match SHA2-256SUMS; not bundling it" >&2
    return 1
  fi
  actual="$(shasum -a 256 "$work/yt-dlp_macos" | awk '{print $1}')"
  rm -rf "$target"
  mv "$work" "$target"
  echo "   verified yt-dlp $tag (sha256 $actual)" >&2
  echo "$target/yt-dlp_macos"
}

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

# yt-dlp (The Unlicense) is found here before PATH; see ytdlp.rs find_binary.
if [ "$bundle_ytdlp" = "off" ]; then
  echo "==> yt-dlp: not bundled (YTMD_BUNDLE_YTDLP=off)"
else
  echo "==> yt-dlp"
  if ytdlp_source="$(fetch_ytdlp)"; then
    mkdir -p "$app/Contents/Resources/bin"
    cp "$ytdlp_source" "$app/Contents/Resources/bin/yt-dlp"
    chmod 755 "$app/Contents/Resources/bin/yt-dlp"
    cp "$root/scripts/yt-dlp-LICENSE" "$app/Contents/Resources/bin/yt-dlp-LICENSE"
  elif [ "$bundle_ytdlp" = "required" ]; then
    echo "build failed: yt-dlp could not be bundled (YTMD_BUNDLE_YTDLP=required)" >&2
    exit 1
  else
    echo "   warning: building without yt-dlp; the app will look for it on PATH or Homebrew" >&2
  fi
fi
printf 'APPL????' > "$app/Contents/PkgInfo"

if ! sign_output="$(codesign --force --sign - --timestamp=none "$app" 2>&1)"; then
  echo "warning: ad-hoc signing failed; the app still runs locally" >&2
  printf '%s\n' "$sign_output" | sed 's/^/   /' >&2
fi

echo "==> Done"
du -sh "$app" | awk '{print "   bundle: " $1}'
ls -l "$app/Contents/MacOS/ytmd" | awk '{print "   binary: " int($5/1048576) " MB"}'
if [ -x "$app/Contents/Resources/bin/yt-dlp" ]; then
  echo "   yt-dlp: bundled"
else
  echo "   yt-dlp: not bundled"
fi
echo "   open $app"
