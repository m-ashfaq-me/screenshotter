// Renders pages/*.html with Chromium and writes each as a fixture into
// rendered/: a PNG and a JSON manifest in the format of
// Tests/ScreenshotterCoreTests/Fixtures.
//
//     node render_pages.js
//
// In a page, `data-case="name"` marks an element that should be selectable.
// Its expected box is what is visible of it: its text, and every part of it
// that paints a background, a border or a picture. Padding and line spacing
// that paint nothing are left out, because nobody can see them.
//
// The pointer goes to the middle of the element marked `data-cursor="name"`,
// or to `data-cursor-at="fx,fy"` (fractions of the expected box), or to the
// middle of the expected box.
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');

const pagesDir = path.join(__dirname, 'pages');
const outDir = path.join(__dirname, 'rendered');
const SCALE = 2;
// Pages that are also rendered with pages/dark.css applied.
const DARK = ['article', 'cards', 'chat', 'settings'];

function collect() {
  const paints = (el) => {
    const s = getComputedStyle(el);
    return s.backgroundImage !== 'none'
      || !/rgba\(0, 0, 0, 0\)|transparent/.test(s.backgroundColor)
      || ['Top', 'Right', 'Bottom', 'Left'].some((side) => parseFloat(s[`border${side}Width`]) > 0)
      || el.tagName === 'IMG';
  };
  const visibleBox = (root) => {
    const rects = [];
    const visit = (el) => {
      if (paints(el)) rects.push(el.getBoundingClientRect());
      for (const node of el.childNodes) {
        if (node.nodeType === Node.ELEMENT_NODE) visit(node);
        else if (node.nodeType === Node.TEXT_NODE && node.textContent.trim()) {
          const range = document.createRange();
          range.selectNodeContents(node);
          rects.push(...range.getClientRects());
        }
      }
    };
    visit(root);
    const left = Math.min(...rects.map((r) => r.left)), top = Math.min(...rects.map((r) => r.top));
    const right = Math.max(...rects.map((r) => r.right)), bottom = Math.max(...rects.map((r) => r.bottom));
    return { left, top, right, bottom };
  };
  return [...document.querySelectorAll('[data-case]')].map((el) => {
    const name = el.dataset.case;
    const box = visibleBox(el);
    let cx = (box.left + box.right) / 2, cy = (box.top + box.bottom) / 2;
    const marker = [...document.querySelectorAll('[data-cursor]')].find((m) => m.dataset.cursor === name);
    if (marker) {
      const m = visibleBox(marker);
      cx = (m.left + m.right) / 2; cy = (m.top + m.bottom) / 2;
    } else if (el.dataset.cursorAt) {
      const [fx, fy] = el.dataset.cursorAt.split(',').map(Number);
      cx = box.left + fx * (box.right - box.left); cy = box.top + fy * (box.bottom - box.top);
    }
    // `data-solid`: nothing inside the element should be selectable (a
    // photograph). `data-also="name@fx,fy|..."`: more pointer positions for
    // the same expected box.
    const solid = 'solid' in el.dataset;
    const also = (el.dataset.also || '').split('|').filter(Boolean).map((entry) => {
      const [alias, at] = entry.split('@');
      const [fx, fy] = at.split(',').map(Number);
      return { name: alias, box, solid, cursor: [box.left + fx * (box.right - box.left), box.top + fy * (box.bottom - box.top)] };
    });
    return [{ name, box, solid, cursor: [cx, cy] }, ...also];
  }).flat();
}

(async () => {
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch();
  const context = await browser.newContext({ viewport: { width: 800, height: 500 }, deviceScaleFactor: SCALE });
  const jobs = [];
  for (const file of fs.readdirSync(pagesDir).filter((f) => f.endsWith('.html')).sort()) {
    const base = path.basename(file, '.html');
    jobs.push({ file, base, name: base, dark: false });
    if (DARK.includes(base)) jobs.push({ file, base, name: `${base}-dark`, dark: true });
  }
  for (const { file, base, name, dark } of jobs) {
    const page = await context.newPage();
    await page.goto('file://' + path.join(pagesDir, file));
    await page.evaluate(([pageName, isDark]) => {
      document.documentElement.classList.add(pageName);
      if (isDark) document.documentElement.classList.add('dark');
      return Promise.all([document.fonts.ready, ...[...document.images].map((i) => i.decode().catch(() => {}))]);
    }, [base, dark]);
    const found = await page.evaluate(collect);
    // A second pointer position named in the page but with no case of its own
    // tests the same expected box from another spot.
    const extra = await page.evaluate(() => [...document.querySelectorAll('[data-cursor]')]
      .filter((m) => !document.querySelector(`[data-case="${CSS.escape(m.dataset.cursor)}"]`))
      .map((m) => {
        const r = m.getBoundingClientRect();
        return { name: m.dataset.cursor, cursor: [(r.left + r.right) / 2, (r.top + r.bottom) / 2], inside: m.closest('[data-case]').dataset.case };
      }));
    const cases = found.map((c) => ({
      name: c.name,
      cursor: c.cursor.map((v) => Math.round(v * SCALE)),
      expect: [c.box.left, c.box.top, c.box.right - c.box.left, c.box.bottom - c.box.top].map((v) => Math.round(v * SCALE)),
      ...(c.solid ? { solid: true } : {}),
    }));
    for (const e of extra) {
      const owner = cases.find((c) => c.name === e.inside);
      cases.push({ name: e.name, cursor: e.cursor.map((v) => Math.round(v * SCALE)), expect: owner.expect });
    }
    await page.screenshot({ path: path.join(outDir, `${name}.png`) });
    fs.writeFileSync(path.join(outDir, `${name}.json`), JSON.stringify({
      image: `${name}.png`,
      scale: SCALE,
      match: 'iou',
      note: `Rendered by Chromium from prototype/pages/${file}${dark ? ' with dark.css' : ''}. Not a screenshot of a real app.`,
      cases,
    }, null, 2) + '\n');
    console.log(`${name}: ${cases.length} cases`);
    await page.close();
  }
  await browser.close();
})();
