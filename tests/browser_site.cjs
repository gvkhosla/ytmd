// Optional browser checks using existing tools; never installs dependencies.
// Serve site/ first:  python3 -m http.server 8000 --directory site
// Then:               YTMD_PLAYWRIGHT_MODULE=/path/to/playwright-core node tests/browser_site.cjs http://127.0.0.1:8000/
const assert = require('node:assert/strict');
const { mkdirSync, readFileSync } = require('node:fs');
const { resolve } = require('node:path');
const { chromium } = require(process.env.YTMD_PLAYWRIGHT_MODULE || 'playwright-core');
const root = resolve(__dirname, '..');
const base = process.argv[2] || 'http://127.0.0.1:8000/';
const videos = JSON.parse(readFileSync(root + '/examples/library.json', 'utf8')).videos;
mkdirSync(root + '/.impeccable/review', { recursive: true });

function contrast(a, b) {
  const luminance = hex => {
    const rgb = hex.slice(1).match(/../g).map(v => parseInt(v, 16) / 255).map(v => v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4);
    return rgb[0] * .2126 + rgb[1] * .7152 + rgb[2] * .0722;
  };
  const x = luminance(a), y = luminance(b);
  return (Math.max(x, y) + .05) / (Math.min(x, y) + .05);
}
async function checkContrast(page) {
  const colors = await page.evaluate(() => {
    const css = getComputedStyle(document.documentElement);
    return Object.fromEntries(['paper', 'card', 'ink', 'muted', 'faint', 'green', 'green-hover', 'on-green', 'tint', 'watch', 'skim', 'skip']
      .map(k => [k, css.getPropertyValue('--' + k).trim()]));
  });
  const pairs = [['ink', 'paper'], ['muted', 'paper'], ['faint', 'paper'], ['faint', 'card'], ['green', 'paper'], ['green', 'card'],
    ['green', 'tint'], ['ink', 'tint'], ['on-green', 'green'], ['on-green', 'green-hover'], ['watch', 'card'], ['skim', 'card'], ['skip', 'card']];
  for (const [fg, bg] of pairs) assert.ok(contrast(colors[fg], colors[bg]) >= 4.5, `${fg}/${bg} contrast below AA: ${contrast(colors[fg], colors[bg]).toFixed(2)}`);
}
async function noOverflow(page) {
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth > innerWidth), false, 'horizontal overflow');
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.YTMD_CHROMIUM || undefined, headless: true });
  try {
    for (const [name, width, height] of [['desktop', 1440, 1000], ['tablet', 820, 1100], ['mobile', 390, 844], ['small-mobile', 320, 740]]) {
      for (const scheme of ['light', 'dark']) {
        const context = await browser.newContext({ viewport: { width, height }, colorScheme: scheme, permissions: ['clipboard-read', 'clipboard-write'] });
        const page = await context.newPage(); const errors = [], external = [];
        page.on('pageerror', e => errors.push(e.message));
        page.on('request', r => { if (new URL(r.url()).origin !== new URL(base).origin) external.push(r.url()); });
        await page.goto(base, { waitUntil: 'networkidle' });
        await page.evaluate(() => document.fonts.ready);
        assert.equal(await page.locator('html').getAttribute('data-theme'), scheme);
        await checkContrast(page);
        await noOverflow(page);
        assert.equal(await page.locator('.card').count(), videos.length);
        const shot = page.locator(scheme === 'dark' ? '.shot-dark' : '.shot-light');
        assert.equal(await shot.isVisible(), true, 'app screenshot matches the theme');
        for (const img of await page.locator('img:visible').all()) {
          await img.scrollIntoViewIfNeeded();
          await img.evaluate(el => el.decode());
          if (await img.isVisible()) assert.ok(await img.evaluate(el => el.naturalWidth > 0), await img.getAttribute('src'));
        }
        if (name === 'desktop' || name === 'mobile') await page.screenshot({ path: `${root}/.impeccable/review/${name}-${scheme}.png`, fullPage: true });
        if (scheme === 'light' && name === 'desktop') {
          await page.locator('[data-copy]').click();
          assert.match(await page.evaluate(() => navigator.clipboard.readText()), /^Install ytmd using/);
          await page.locator('.filters a[href="#company"]').click();
          assert.equal(await page.locator('.filters a[href="#company"]').getAttribute('aria-current'), 'true');
          await page.locator('#theme-toggle').click();
          assert.equal(await page.locator('html').getAttribute('data-theme'), 'dark');
          await page.reload({ waitUntil: 'networkidle' });
          assert.equal(await page.locator('html').getAttribute('data-theme'), 'dark', 'explicit choice persists');
        }
        // Every card opens its one-pager.
        await page.goto(base, { waitUntil: 'networkidle' });
        await page.locator('.card').first().click();
        await page.waitForURL(/\/v\/[^/]+\/$/);
        assert.equal(await page.locator('h1').count(), 1);
        await noOverflow(page);
        assert.deepEqual(errors, []); assert.deepEqual(external, []);
        console.log(`${name} ${scheme}: contrast, layout, ${videos.length} cards, screenshot, images, local-only requests passed`);
        await context.close();
      }
    }
    // Every one-pager renders without overflow at phone width.
    const phone = await browser.newContext({ viewport: { width: 360, height: 780 }, colorScheme: 'light' });
    const p = await phone.newPage();
    for (const video of videos) {
      await p.goto(`${base}v/${video.id}/`, { waitUntil: 'domcontentloaded' });
      await noOverflow(p);
      assert.ok(await p.locator('.moments li').count() >= 8, video.id);
      assert.equal(await p.locator('.use li').count(), 3);
    }
    console.log(`One-pagers: ${videos.length} pages render at 360px with moments and steps`);
    if (process.env.YTMD_SCREENSHOT_BRIEF) await p.screenshot({ path: `${root}/.impeccable/review/brief-mobile.png`, fullPage: true });
    await phone.close();
    // Without JavaScript nothing is hidden behind a script.
    const nojs = await browser.newContext({ viewport: { width: 390, height: 844 }, javaScriptEnabled: false });
    const plain = await nojs.newPage(); await plain.goto(base, { waitUntil: 'networkidle' });
    assert.equal(await plain.locator('button:visible').count(), 0, 'no inert buttons without JS');
    assert.equal(await plain.locator('#agent-prompt').isVisible(), true);
    assert.equal(await plain.locator('.card').count(), videos.length);
    console.log('No JavaScript: prompt and every brief readable, no inert controls');
    await nojs.close();
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
