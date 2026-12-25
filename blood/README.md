# ytmd 1.0, in Blood

One program: a Mac window around a page, a small local server behind it, and the same engine as commands.

```sh
blood pkg fetch                 # the http and bsqlite packages, once
tools/embed.sh                  # bake web/ into page.blood, and write the site's share page
blood test
blood build -o ytmd-app
./ytmd-app                      # the window; `./ytmd-app serve` for a browser instead
./ytmd-app find "bitter lesson"
tools/bundle.sh                 # dist/ytmd beta.app and its zip
```

It needs [Blood](https://blood-lang.org) 0.0.23 and Clang 16+. Only the Mac app is built and tested; `serve` should run on Linux, but nobody has tried it.

| File | What it does |
|---|---|
| `library.blood`, `store.blood` | read captions out of `ytmd.db`, keeping a time for every word |
| `search.blood`, `say.blood`, `echo.blood` | find phrases, build sentences, compare passages |
| `brief.blood` | the brief prompt, and checking a reply against the captions |
| `link.blood`, `save.blood`, `follow.blood`, `jobs.blood` | what was pasted, saving it, channels, work in the background |
| `server.blood` | the local API; answers localhost only, and changes need a header other sites can't send |
| `window.blood`, `main.blood` | the AppKit window, sent messages straight from Blood, and the commands |
| `web/` | the page, and the clip player it shares with the website |

## Worth knowing

- **Your library is only read by Blood.** Its SQLite is as young as the language, so every change goes through the system's `sqlite3` in one transaction.
- **Window and server are two processes.** A Blood runtime trap ends the process it happens in. If that's the server, the window starts another on the same port.
- **Jobs are separate processes too**, one small file each in `~/ytmd/app/jobs`. Closing the window doesn't stop a save.
- **Cuts take about a tenth of a second** because four YouTube players take turns: one is heard while the others wait, parked on their first word (`web/decks.js`).
- **YouTube's player won't play past the start of a video in automated Chrome**, so test playing in a real browser or a `WKWebView`.
