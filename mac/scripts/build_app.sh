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
#   auto      (default for release builds) download the official onedir
#             yt-dlp_macos.zip from the pinned yt-dlp release (ytdlp_tag
#             below), verify it against the pinned sha256, and unpack it to
#             Resources/yt-dlp/; if that fails, build without it.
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

# The onedir build (yt-dlp_macos.zip: a launcher plus _internal/) starts in
# about 0.2 s; the onefile yt-dlp_macos unpacks itself on every run (~7 s).
ytdlp_asset="yt-dlp_macos.zip"

# The bundled yt-dlp is pinned: the tag and the sha256 of its yt-dlp_macos.zip
# are part of the repo, so builds are reproducible and a replaced release
# asset is refused. To update, set both from the new release's SHA2-256SUMS
# and rebuild.
ytdlp_tag="2026.12.06"
ytdlp_sha256="c3cbf6c48e3bfcee55a645b4d801b3840641ba49e1223afc2c2db42e7d91f58a"

# True when DIR holds a yt-dlp_macos.zip with the pinned sha256.
verify_ytdlp() {
  [ -f "$1/$ytdlp_asset" ] || return 1
  actual="$(shasum -a 256 "$1/$ytdlp_asset" | awk '{print $1}')"
  [ "$actual" = "$ytdlp_sha256" ]
}

# Prints the path of the verified, pinned yt-dlp_macos.zip, downloading it if
# needed. The download is cached in dist/.yt-dlp-cache/TAG and re-checked
# every time the cache is used, so offline builds work after the first.
fetch_ytdlp() {
  cache="$root/dist/.yt-dlp-cache"
  target="$cache/$ytdlp_tag"
  if verify_ytdlp "$target"; then
    echo "$target/$ytdlp_asset"
    return 0
  fi
  # Staged inside the cache, so the final rename never crosses disks and an
  # interrupted build never leaves a partial copy under the tag's name.
  mkdir -p "$cache"
  work="$(mktemp -d "$cache/.tmp.XXXXXX")"
  url="https://github.com/yt-dlp/yt-dlp/releases/download/$ytdlp_tag/$ytdlp_asset"
  if ! curl -fsSL --max-time 600 -o "$work/$ytdlp_asset" "$url"; then
    rm -rf "$work"
    echo "   download of yt-dlp $ytdlp_tag failed" >&2
    return 1
  fi
  if ! verify_ytdlp "$work"; then
    rm -rf "$work"
    echo "   $ytdlp_asset $ytdlp_tag does not match the pinned sha256; not bundling it" >&2
    return 1
  fi
  rm -rf "$target"
  mv "$work" "$target"
  echo "   verified yt-dlp $ytdlp_tag (sha256 $ytdlp_sha256)" >&2
  echo "$target/$ytdlp_asset"
}

# Unpacks a verified yt-dlp_macos.zip into DIR as DIR/yt-dlp + DIR/_internal
# and ad-hoc signs every Mach-O inside, so the app's deep signature verifies.
install_ytdlp() {
  zip="$1"
  dest="$2"
  staging="$(mktemp -d)"
  ditto -x -k "$zip" "$staging"
  if [ ! -f "$staging/yt-dlp_macos" ] || [ ! -d "$staging/_internal" ]; then
    rm -rf "$staging"
    echo "   $ytdlp_asset has an unexpected layout" >&2
    return 1
  fi
  mkdir -p "$dest"
  ditto "$staging/_internal" "$dest/_internal"
  cp "$staging/yt-dlp_macos" "$dest/yt-dlp"
  chmod 755 "$dest/yt-dlp"
  rm -rf "$staging"
  # PyInstaller's Python.framework is not a real bundle, so codesign calls
  # its binaries "ambiguous" in place. Each Mach-O is signed as a standalone
  # copy outside the tree and moved back, which embeds the signature.
  unsigned="$(find "$dest" -type f -exec file --no-pad {} + | awk -F': ' '$2 ~ /^Mach-O/ && $1 !~ /\(for architecture/ && !seen[$1]++ {print $1}' |
    while IFS= read -r binary; do
      copy="$(mktemp)"
      if cp "$binary" "$copy" && codesign --force --sign - --timestamp=none "$copy" >/dev/null 2>&1; then
        cat "$copy" > "$binary"
      else
        echo "$binary"
      fi
      rm -f "$copy"
    done)"
  if [ -n "$unsigned" ]; then
    echo "   could not sign: $unsigned" >&2
    return 1
  fi
}

# Package.swift always links the release Rust library, even for Swift debugging.
echo "==> Rust engine (release)"
cargo build --manifest-path "$root/../core/Cargo.toml" --release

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

# yt-dlp (The Unlicense) is used when none is on PATH; see ytdlp.rs find_binary.
if [ "$bundle_ytdlp" = "off" ]; then
  echo "==> yt-dlp: not bundled (YTMD_BUNDLE_YTDLP=off)"
else
  echo "==> yt-dlp"
  if ytdlp_source="$(fetch_ytdlp)" && install_ytdlp "$ytdlp_source" "$app/Contents/Resources/yt-dlp"; then
    cp "$root/scripts/yt-dlp-LICENSE" "$app/Contents/Resources/yt-dlp/LICENSE"
  elif [ "$bundle_ytdlp" = "required" ]; then
    echo "build failed: yt-dlp could not be bundled (YTMD_BUNDLE_YTDLP=required)" >&2
    exit 1
  else
    rm -rf "$app/Contents/Resources/yt-dlp"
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
if [ -x "$app/Contents/Resources/yt-dlp/yt-dlp" ]; then
  echo "   yt-dlp: bundled"
else
  echo "   yt-dlp: not bundled"
fi
echo "   open $app"
