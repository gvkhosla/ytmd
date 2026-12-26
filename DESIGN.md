---
name: ytmd
description: Skip to the good part. Checked briefs, editorial calm.
colors:
  paper: "#f7f5f0"
  card: "#fffdf9"
  ink: "#1c1b19"
  muted: "#57534e"
  faint: "#6b645e"
  green: "#2d5038"
  green-hover: "#213c2a"
  tint: "#e6ede7"
  line: "rgb(28 27 25 / 10%)"
  skim: "#8a5a12"
  stage: "#0d0c0b"
  dark-paper: "#141312"
  dark-card: "#1c1b19"
  dark-ink: "#f2efe9"
  dark-muted: "#b5afa6"
  dark-green: "#8fc29e"
  dark-on-green: "#0f2116"
  dark-skim: "#e0b26a"
typography:
  display: { fontFamily: "'Instrument Serif', serif", fontSize: "clamp(3rem, 7.4vw, 5.75rem)", fontWeight: 400, lineHeight: 1 }
  section: { fontFamily: "'Instrument Serif', serif", fontSize: "clamp(2.25rem, 4.4vw, 3rem)", fontWeight: 400 }
  speech: { fontFamily: "'Instrument Serif', serif", fontSize: "1.75rem", fontWeight: 400 }
  body: { fontFamily: "InterVariable, system-ui, sans-serif", fontSize: "1rem", lineHeight: 1.65 }
  control: { fontFamily: "InterVariable, system-ui, sans-serif", fontSize: ".9375rem", fontWeight: 600 }
  label: { fontFamily: "ui-monospace, SFMono-Regular, monospace", fontSize: ".75rem", letterSpacing: ".06em", textTransform: uppercase }
rounded:
  word: "4px"
  card: "12px"
  pill: "999px"
---

# Design System: ytmd

## North star: "A well-edited reading list"

The site should feel like a good newsletter, not a launch page. It opens with one promise,
one download button and the real app. After that comes a library of briefs you can read on
their own, each showing exactly what the app produces.

## Colors

Warm paper, ink, and the logo's forest green as the only accent, used for the primary
action, timestamps, focus rings and Watch verdicts. Skim uses a muted amber and Skip a warm
gray; verdicts are the only other colour on the page. Dark mode is a warm near-black with a
light green accent. Shadows appear only on the light-mode screenshot. Every text/background
pair meets 4.5:1, and the browser suite enforces it.

## Typography

Instrument Serif for display, section heads, gists and quotes (italic). Inter for everything
else. Mono, set small, uppercase and tracked, for timestamps, verdicts and labels. Body text
is 16px or larger on phones.

## Layout

The page is 1120px wide with 24px gutters (20px on phones). One-pagers are 720px. The library
grid has three columns, two on tablet and one on phone, with a 20px gap; the featured
episode spans the full row. Groups are anchored sections with a pill filter that works
without JavaScript.

## Components

- **Primary button:** a solid green pill. One per page: Download for Mac.
- **Card:** a clickable thumbnail plus text, with an inset hairline and a stronger hairline
  on hover. The whole card is the link.
- **Verdict:** mono, uppercase, coloured by verdict.
- **Moment:** a timestamp in a left column, then the title, the detail, and the quote as a
  serif-italic blockquote with a hairline rule.
- **Put it to work:** a card with the task and three numbered steps, labelled as our adaptation.

## Do and don't

- **Do** show the real app before explaining it.
- **Do** keep quotes exact, and label what is the model's reading or ours.
- **Don't** add a second solid button, marketing panels, or colour beyond the verdicts.
- **Don't** filter or invert screenshots for dark mode. Use the dark capture.

## One source

The values live in `blood/web/tokens.css` and the shared parts in `blood/web/parts.css`. `blood/tools/embed.sh` writes both
into the app and into `site/style.css`; change them there, never in a copy. Sizes, weights (400 to read, 500 to press, 600 to
name) and corners (4px for words, 12px for panels, pills for controls) come from tokens only.
