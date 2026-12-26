"use strict"
/* Plays clips of YouTube videos back to back. Four players: one is heard while the others load the next clips, muted,
   and wait parked on their first word, so a cut takes about a tenth of a second.
   A clip is { id, ... }; `ui` says which clips there are and hears what happens:
   clips(), at(), span(clip) -> [from, to] in ms, show(index), sing(ms), state(playing), trouble(text). */
class Decks {
  constructor(screen, ui) {
    this.ui = ui
    this.decks = [0, 1, 2, 3].map(i => {
      const box = document.createElement("div"), slot = document.createElement("div")
      box.className = "deck"; box.append(slot); screen.prepend(box)
      return { i, box, slot, player: null, clip: null, video: null, start: 0, primed: false, waking: false, loud: false }
    })
    this.front = 0
    this.wanted = false // whether someone wants sound right now
    this.blocked = new Set()
    this.ready = null
    this.watching = 0
  }
  load() {
    return this.ready ||= new Promise((ok, no) => {
      window.onYouTubeIframeAPIReady = ok
      const s = document.createElement("script")
      s.src = "https://www.youtube.com/iframe_api"
      s.onerror = () => { this.ready = null; no(new Error("YouTube didn't load. Check your connection, then press play again.")) }
      document.head.append(s)
    }).then(() => Promise.all(this.decks.map(d => new Promise(ok => {
      d.player = new YT.Player(d.slot, {
        width: "100%", height: "100%",
        playerVars: { playsinline: 1, controls: 0, disablekb: 1, rel: 0, iv_load_policy: 3, origin: location.origin },
        events: { onReady: ok, onStateChange: e => this.changed(d, e.data), onError: () => this.broke(d) },
      })
    }))))
  }
  get deck() { return this.decks[this.front] }
  now() { return (this.deck.player?.getCurrentTime?.() ?? 0) * 1000 }
  /* The next clip that can play in a direction, or -1. */
  follow(from, dir) {
    const clips = this.ui.clips()
    for (let i = from + dir; i >= 0 && i < clips.length; i += dir) if (!clips[i].missing && !this.blocked.has(clips[i].id)) return i
    return -1
  }
  cue(d, clip, loud) {
    const a = this.ui.span(clip)[0] / 1000
    Object.assign(d, { clip, start: a, primed: false, waking: false, loud })
    loud ? d.player.unMute() : d.player.mute()
    if (d.video === clip.id) { d.player.seekTo(a, true); d.player.playVideo() }
    else { d.video = clip.id; d.player.loadVideoById({ videoId: clip.id, startSeconds: a }) }
  }
  changed(d, state) {
    if (state === 1 && !d.loud && !d.primed && d.clip) {
      d.primed = true
      d.player.pauseVideo()
      if (d.player.getCurrentTime() - d.start > .25) d.player.seekTo(d.start, true)
      this.prime()
    }
    if (d.i !== this.front || !d.loud) return
    if (state === 0) return this.finished()
    if (state === 1) this.want(true)
    if (state === 2) this.want(false)
  }
  broke(d) {
    const clip = d.clip
    if (!clip) return
    this.blocked.add(clip.id)
    d.video = d.clip = null
    if (d.i !== this.front || !d.loud) return this.prime()
    this.ui.trouble("That video can't be played outside YouTube. Skipping it.")
    clip.free ? this.stop() : this.step(1)
  }
  want(yes) { if (this.wanted !== yes) { this.wanted = yes; this.ui.state(yes) } }
  /* Loads the first clips once someone settles, so pressing play is instant. */
  warm() { clearTimeout(this.warming); this.warming = setTimeout(() => this.load().then(() => this.prime(), () => {}), 900) }
  /* Keeps the coming clips loading, one at a time so they don't compete with the one playing. */
  prime() {
    const clips = this.ui.clips(), at = this.ui.at()
    if (!this.decks[0].player?.loadVideoById || at < 0 || this.deck.clip?.free) return
    const coming = []
    if (!this.wanted && clips[at] && !clips[at].missing && !this.blocked.has(clips[at].id)) coming.push(clips[at])
    if (this.ui.span(clips[at])[1] !== Infinity) for (let n = this.follow(at, 1); n >= 0 && coming.length < 3; n = this.follow(n, 1)) coming.push(clips[n])
    const busy = d => (d.i === this.front && d.loud) || coming.includes(d.clip)
    for (const clip of coming) {
      const d = this.decks.find(d => d.clip === clip)
      if (d && !d.primed && !d.loud) return
      if (d) continue
      const spare = this.decks.find(d => !busy(d) && d.video === clip.id) ?? this.decks.find(d => !busy(d))
      if (spare) this.cue(spare, clip, false)
      return
    }
  }
  async play(clip) {
    this.want(true)
    this.asked = clip
    try { await this.load() } catch (e) { this.want(false); return this.ui.trouble(e.message) }
    if (!this.wanted || this.asked !== clip) return
    const old = this.deck
    const d = this.decks.find(d => d.clip === clip && !d.loud) ?? (old.video === clip.id ? old : this.decks.find(d => d !== old && !d.primed) ?? this.decks.find(d => d !== old))
    if (old !== d) { Object.assign(old, { loud: false, primed: false, clip: null }); old.player.pauseVideo() }
    this.front = d.i
    if (d.clip === clip && !d.loud) { d.loud = true; d.primed = d.waking = false; d.player.unMute(); d.player.playVideo() }
    else this.cue(d, clip, true)
    this.decks.forEach(x => x.box.classList.toggle("on", x === d))
    this.watch()
    if (!clip.free) setTimeout(() => this.prime(), 120)
  }
  watch() { clearInterval(this.watching); this.watching = setInterval(() => this.look(), 30) }
  look() {
    const d = this.deck
    if (!d.clip || !d.loud || d.player.getPlayerState() !== 1) return
    const t = this.now(), [a, b] = this.ui.span(d.clip)
    if (t < a - 4000 || (b !== Infinity && t > b + 8000)) return // still seeking
    this.ui.sing(t)
    if (t >= b) return this.finished()
    // A parked player takes about 180 ms to wake, so the next one starts a beat early, still muted.
    if (b - t < 160) {
      const clip = this.ui.clips()[this.follow(this.ui.at(), 1)], n = clip && this.decks.find(x => !x.loud && x.primed && x.clip === clip)
      if (n && !n.waking) { n.waking = true; n.player.playVideo() }
    }
  }
  finished() {
    if (this.deck.clip?.free) return this.stop()
    const n = this.follow(this.ui.at(), 1)
    n >= 0 ? this.go(n) : this.stop(true)
  }
  go(n) { this.ui.show(n); this.play(this.ui.clips()[n]) }
  step(dir) {
    const n = this.follow(this.ui.at(), dir)
    if (n < 0) return this.stop()
    this.wanted ? this.go(n) : this.ui.show(n)
  }
  stop(over = false) {
    this.asked = null
    clearInterval(this.watching)
    const d = this.deck
    if (d.loud) { d.loud = false; d.primed = !over; if (over) d.clip = null; d.player?.pauseVideo?.() }
    this.decks.forEach(x => { if (x.waking) { x.waking = false; x.player.pauseVideo(); x.player.seekTo(x.start, true) } })
    this.over = over
    this.want(false)
  }
  toggle() {
    if (this.wanted) return this.stop()
    const d = this.deck, clips = this.ui.clips(), at = this.ui.at(), clip = clips[at]
    if (d.clip && (d.clip.free || (d.clip === clip && this.now() < this.ui.span(clip)[1] - 50))) {
      this.want(true)
      if (!d.clip.free) this.ui.show(at)
      d.loud = true; d.primed = false
      d.player.unMute(); d.player.playVideo()
      this.watch()
    } else if (this.over) { this.over = false; const n = this.follow(-1, 1); if (n >= 0) this.go(n) }
    else if (clip) this.go(at)
  }
  /* The clips' spans changed: whatever is parked is parked in the wrong place. */
  respan() { this.decks.forEach(d => { if (!d.loud) d.clip = null }) }
}
const PLAY = '<svg viewBox="0 0 16 18" width="14" height="16" aria-hidden="true"><path d="M1 0l15 9-15 9z" fill="currentColor"/></svg>'
const PAUSE = '<svg viewBox="0 0 16 18" width="14" height="16" aria-hidden="true"><path d="M1 0h5v18H1zM10 0h5v18h-5z" fill="currentColor"/></svg>'
/* A sentence made of clips, as a link: id.start.length.words, times in base 36, joined by "~". Words nobody said have no id. */
const packClips = (clips, span) => clips.map(c => {
  const text = encodeURIComponent(c.text).replace(/[~.]/g, x => "%" + x.charCodeAt(0).toString(16).toUpperCase())
  if (c.missing) return `...${text}`
  const [a, b] = span(c)
  return `${c.id}.${Math.round(a).toString(36)}.${Math.round(b - a).toString(36)}.${text}`
}).join("~")
const unpackClips = hash => hash.slice(0, 40000).split("~").slice(0, 60).map(part => {
  const [id, a, n, ...rest] = part.split(".")
  let text = ""
  try { text = decodeURIComponent(rest.join(".")).slice(0, 600) } catch { return null }
  if (!text) return null
  if (!id) return { missing: true, text }
  const from = parseInt(a, 36), long = parseInt(n, 36)
  return /^[\w-]{11}$/.test(id) && from >= 0 && long > 0 && long < 60000 ? { id, from, to: from + long, text } : null
}).filter(Boolean)
/* The little player on the landing page and on shared links. Clips come from the page (data-clips) or the link's hash. */
document.querySelectorAll(".sayit").forEach(root => {
  const el = (tag, props = {}, ...kids) => { const n = Object.assign(document.createElement(tag), props); n.append(...kids); return n }
  let clips = [], at = -1
  const span = c => [c.from, c.to]
  const note = el("div", { className: "note" }), status = el("p", { className: "say-status", role: "status" })
  const button = el("button", { className: "start-play", type: "button" })
  const screen = el("div", { className: "screen" }, button)
  root.append(screen, el("div", {}, note, status))
  const decks = new Decks(screen, {
    clips: () => clips, at: () => at, span, sing() {},
    show(i) { at = i; note.querySelectorAll(".live").forEach(n => n.classList.remove("live")); note.children[i]?.classList.add("live") },
    state(on) { label(on) },
    trouble(text) { status.textContent = text },
  })
  const label = on => { button.innerHTML = on ? `<span class="vh">Pause</span>` : `<span class="button">${PLAY}${decks.over ? "Again" : "Play"}</span>` }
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
