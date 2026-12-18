// b5 check: real mouse drags in the dev UI must not leave a text selection (blue highlight).
// Usage: node tools/select-drag-test.js <baseUrl> <outDir> [label]   (needs a playwright install on NODE_PATH)
const { chromium } = require("playwright");
const [base, out, label = "b5"] = process.argv.slice(2);
const fs = require("fs"); fs.mkdirSync(out, { recursive: true });

(async () => {
  const br = await chromium.launch();
  const page = await br.newPage({ viewport: { width: 1440, height: 900 } });
  await page.goto(base + "/index.html?dev&still", { waitUntil: "load" });
  await page.waitForTimeout(800);
  const sel = () => page.evaluate(() => (window.getSelection() + "").trim());
  const mid = async loc => { const b = await loc.boundingBox(); return [b.x + b.width / 2, b.y + b.height / 2]; };
  const drag = async (from, to, { shift = false, shot } = {}) => {
    await page.evaluate(() => window.getSelection().removeAllRanges());
    await page.mouse.move(...from); await page.mouse.down();
    if (shift) await page.keyboard.down("Shift");
    await page.mouse.move(to[0], to[1], { steps: 25 });
    await page.waitForTimeout(150);
    const during = await sel();
    if (shot) await page.screenshot({ path: `${out}/${label}-${shot}-mid-drag.png` });
    await page.mouse.up(); if (shift) await page.keyboard.up("Shift");
    await page.waitForTimeout(200);
    const after = await sel();
    if (shot) await page.screenshot({ path: `${out}/${label}-${shot}-after.png` });
    return { during: during.length, after: after.length, sample: (during || after).slice(0, 60) };
  };
  const R = {};
  // Perform view: sweep across the rig + Now strip (any stray press-drag).
  const pads = page.locator(".rig .pad");
  R.performSweep = await drag(await mid(pads.nth(0)), await mid(pads.nth(15)), { shot: "0-perform-sweep" });
  await page.locator('[data-mode-btn="load"]').first().click(); await page.waitForTimeout(500);   // → Load
  // Library row → pad
  const li = page.locator(".li:visible").first();
  R.libToPad = await drag(await mid(li), await mid(pads.nth(10)), { shot: "1-library-to-pad" });
  // Pad → pad (move) and Shift copy
  R.padToPad = await drag(await mid(pads.nth(0)), await mid(pads.nth(5)), { shot: "2-pad-to-pad" });
  R.shiftCopy = await drag(await mid(pads.nth(1)), await mid(pads.nth(6)), { shift: true, shot: "3-shift-copy" });
  // Inbox row (grab by its grey middle, not the name field) → pad
  await page.locator('[data-libtab="Inbox"]').click(); await page.waitForTimeout(300);
  const ib = page.locator(".ib:visible .ib-mid").first();
  if (await ib.count()) R.inboxToPad = await drag(await mid(ib), await mid(pads.nth(12)), { shot: "4-inbox-to-pad" });
  // A plain drag across the panel text (labels, headings) — nothing should select.
  const panel = page.locator(".panel:visible").first();
  if (await panel.count()) { const b = await panel.boundingBox(); R.panelSweep = await drag([b.x + 20, b.y + 20], [b.x + b.width - 20, b.y + b.height / 2], { shot: "5-panel-sweep" }); }
  // Fields still select: type in the library search and select all.
  const q = page.locator("[data-libq]");
  if (await q.count()) { await q.fill("drum loop"); await q.focus(); await page.keyboard.press("Meta+a");
    R.fieldSelect = await page.evaluate(() => { const a = document.activeElement; return a.selectionEnd - a.selectionStart; }); }
  console.log(JSON.stringify(R, null, 1));
  await br.close();
})().catch(e => { console.error(e); process.exit(1); });
