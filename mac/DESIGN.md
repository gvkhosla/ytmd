# ytmd for Mac — design

**North star: a quiet daily digest for the videos you learn from.** Open the app, see in thirty seconds which new talks are worth your time and why, and get to the useful minute without leaving it. The app reads like a well-set newsletter, not like YouTube.

## Principles

1. **Words before pictures.** The verdict and gist are the content. Thumbnails are small, muted reference marks, never the hero.
2. **One accent, used for one meaning.** Green means *time in the video* (timestamps, the playhead, "start here") and *verified*. Nothing else is green. Verdicts use text weight, not colour.
3. **Everything in Inter.** One family, one scale, tabular numbers for times. No serif, no monospace in the UI. (Monospace only in Details for IDs and paths.)
4. **No chrome that doesn't earn its place.** No cards with borders around every item, no shadows on content, no badges or pills unless they carry state. Hairlines separate; whitespace groups.
5. **Fast.** Nothing blocks on the network or an agent. Lists are lazy. Every action responds on press. Briefs and feeds load in the background and fill in.
6. **Keyboard-first.** ↑/↓ or j/k move through lists, Return opens, Space plays/pauses, ⌘F search, ⌘1/⌘2 Inbox/Library, ⌘[ back, ⌘R refresh, ⌘S save, ⇧⌘B brief, ⌥⌘B write brief, ⌘L ask about the video.
7. **Honest.** Say what the brief is (the agent's reading of the captions), what was checked (quotes), and what failed, in plain words.

## Type scale (Inter, via `Font.inter(size, weight)` in `Fonts.swift`)

| Token | Size / weight | Use |
| --- | --- | --- |
| `display` | 28 / semibold, tracking −0.4 | Page title (Inbox, Library, channel) |
| `title` | 22 / semibold, tracking −0.2 | Video title on the video page |
| `lede` | 17 / regular, line spacing 6 | Brief summary |
| `headline` | 15 / semibold | Gist in rows, moment titles |
| `body` | 14 / regular, line spacing 4 | Moment detail, transcript text |
| `callout` | 13 / regular | Secondary lines, metadata |
| `caption` | 11.5 / medium | Section labels (uppercase, tracking 0.6), counts |
| `time` | 12.5 / medium, `.monospacedDigit()` | Timestamps |

Line length for reading: max 640 pt.

## Colour

System semantic colours only (`.primary`, `.secondary`, `Color(nsColor: .tertiaryLabelColor)`, `.separator`), plus `Theme.green` (adaptive). Background: window background for chrome, `Theme.paper` (very slightly warm) for reading surfaces. Light and dark must both look intentional.

## Verdicts

Shown as a small word in caption weight before the gist, not a coloured pill:
- **Watch** — primary colour, semibold.
- **Skim 16:55** — primary, with the start time in green.
- **Skip** — tertiary colour; the whole row dims to 60%.
- No brief yet — the current step in caption weight, e.g. "Writing brief with ChatGPT… 12s" or "Queued (2 ahead)", or nothing. The sidebar footer has the app's only spinner.

## Layout

- **Window:** `NavigationSplitView`, sidebar 200–300pt (ideal 230): *Inbox*, *Library*, then *Channels* (followed). Sidebar is `.sidebar` list style with the system material. Search in the toolbar.
- **Inbox (the digest):** grouped by day ("Today", "Yesterday", "This week"). Each row: 96×54 rounded thumbnail at 85% opacity (100% on hover) · verdict + gist (2 lines max) · channel · length · "worth 12 min". Rows are 72–84pt tall, separated by hairlines inset to the text. Header line: "3 worth your time this week · 41 min". Hover shows a subtle background; selection uses the accent at low opacity.
- **Library:** the same row component, sorted by date saved, filterable from the toolbar search. No grid.
- **Video page:** two columns at ≥ 1000pt, stacked below. Left (flex, min 520): embedded player (16:9, rounded 10, `WKWebView` with the YouTube embed), then title, channel · length · date, then the brief. Right (300–360pt): **Moments** list (timestamp + title, current one highlighted as the video plays) and below it the transcript that follows the playhead. Clicking a timestamp anywhere seeks the in-app player; ⌥-click opens YouTube in the browser.
- **Empty and error states:** one sentence and one button, centred, no illustration. The one exception is the first-run Inbox (`WelcomeInbox`), which also offers a few suggested channels to follow in one click and a Settings link, because an empty app with nothing to follow teaches nothing.

## Motion

One spring (`Theme.motion`): response 0.3, damping 1. Used for selection, row insert, panel changes. Respect Reduce Motion (no animation). No hover scaling, no bouncing, no shimmer.

## Accessibility

Every icon-only control has a label and help tag. Rows are single accessibility elements with a summary ("Watch. Gist. Channel, 42 minutes."). Contrast ≥ 4.5:1 for text in both appearances. Keyboard focus visible.
