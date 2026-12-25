@@DECKS@@
/* The little player on the landing page and on shared links. Clips come from the page (data-clips) or the link's hash. */
document.querySelectorAll(".sayit").forEach(root => {
  const el = (tag, props = {}, ...kids) => { const n = Object.assign(document.createElement(tag), props); n.append(...kids); return n }
  let clips = [], at = -1
  const span = c => [c.from, c.to]
  const note = el("div", { className: "note" }), status = el("p", { className: "say-status", role: "status" })
  const button = el("button", { className: "say-play", type: "button" })
  const screen = el("div", { className: "screen" }, button)
  root.append(screen, el("div", {}, note, status))
  const decks = new Decks(screen, {
    clips: () => clips, at: () => at, span, sing() {},
    show(i) { at = i; note.querySelectorAll(".live").forEach(n => n.classList.remove("live")); note.children[i]?.classList.add("live") },
    state(on) { button.classList.toggle("on", on); label(on) },
    trouble(text) { status.textContent = text },
  })
  const label = on => { button.innerHTML = on ? `<span class="vh">Pause</span>` : `<span>${PLAY}${decks.over ? "Again" : "Play"}</span>` }
  button.onclick = () => { status.textContent = ""; decks.toggle() }
  const read = () => {
    decks.stop(); decks.over = false
    clips = unpackClips((root.dataset.clips ?? location.hash.slice(1)))
    at = decks.follow(-1, 1)
    note.replaceChildren(...clips.map((c, i) => c.missing
      ? el("span", { className: "bit gone", textContent: c.text })
      : el("a", { className: `bit${i === at ? " live" : ""}`, textContent: c.text, href: `https://youtu.be/${c.id}?t=${c.from / 1000 | 0}`, target: "_blank", rel: "noopener", title: "See where this was said" })))
    if (at < 0) { screen.hidden = true; status.textContent = "This link doesn't have a sentence in it."; return }
    screen.style.backgroundImage = `url(${root.dataset.poster ?? `https://i.ytimg.com/vi/${clips[at].id}/hqdefault.jpg`})`
    status.textContent = "Cut from real talks. They never said it like this."
    label(false)
  }
  read()
  if (!root.dataset.clips) addEventListener("hashchange", read)
  // Nothing loads from YouTube until someone is about to press play.
  button.addEventListener("pointerenter", () => decks.load().then(() => decks.prime(), () => {}), { once: true })
})
