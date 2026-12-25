#!/bin/sh
# Blood has no include_bytes yet, so the page is baked into page.blood as a raw string, fonts and player included.
# Also writes the public share page and its player into ../site.
set -eu
cd "$(dirname "$0")/.."
cat web/app.html web/decks.js | grep -q '"####' && { echo 'the page contains "####' >&2; exit 1; }
b64() { base64 < "$1" | tr -d '\n'; }
fill() {
    SERIF="$(b64 web/InstrumentSerif-Regular.woff2)" ITALIC="$(b64 web/InstrumentSerif-Italic.woff2)" DECKS="$(cat web/decks.js)" \
        perl -pe 's/\@\@(SERIF|ITALIC|DECKS)\@\@/$ENV{$1}/g' "$1"
}
{
    printf 'namespace ytmd\n\n// Generated from web/ by tools/embed.sh. Edit the files there instead.\npub const PAGE: str = r####"'
    fill web/app.html
    printf '"####\n'
} > page.blood
fill web/say.js > ../site/say.js
cp web/say.css ../site/say.css
mkdir -p ../site/say
cp web/say.html ../site/say/index.html
