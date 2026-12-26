#!/bin/sh
# Blood has no include_bytes yet, so the page is baked into page.blood as a raw string, fonts and player included.
# Also writes the design tokens, shared parts and the sentence player into ../site, so the app and the site can't drift apart.
set -eu
cd "$(dirname "$0")/.."
cat web/app.html web/decks.js | grep -q '"####' && { echo 'the page contains "####' >&2; exit 1; }
b64() { base64 < "$1" | tr -d '\n'; }
logo() { tr -d '\n' < ../site/assets/wordmark.svg | sed -E 's/<svg /<svg aria-hidden="true" /; s/fill="#2d5038"/fill="var(--green)"/g; s/fill="#1e261f"/fill="currentColor"/g; s/ +/ /g'; }
fill() {
    INTER="$(b64 ../site/assets/InterVariable.woff2)" SERIF="$(b64 ../site/assets/InstrumentSerif-Regular.woff2)" ITALIC="$(b64 ../site/assets/InstrumentSerif-Italic.woff2)" \
    DECKS="$(cat web/decks.js)" TOKENS="$(cat web/tokens.css)" PARTS="$(cat web/parts.css)" APP="$(cat web/app.css)" LOGO="$(logo)" \
        perl -pe 's/\@\@(INTER|SERIF|ITALIC|DECKS|TOKENS|PARTS|APP|LOGO)\@\@/$ENV{$1}/g' "$1"
}
{
    printf 'namespace ytmd\n\n// Generated from web/ by tools/embed.sh. Edit the files there instead.\npub const PAGE: str = r####"'
    fill web/app.html
    printf '"####\n'
} > page.blood
fill web/say.js > ../site/say.js
cp web/say.css ../site/say.css
# The website's stylesheet carries the same tokens and parts between its markers.
TOKENS="$(cat web/tokens.css web/parts.css)" perl -0pi -e 's{(/\* tokens: [^\n]*\n).*?(/\* tokens end \*/)}{$1$ENV{TOKENS}\n$2}s' ../site/style.css
