// v0.6 check: the phrase design states 01-07, headless, 1440x900 @2x.
// Usage: node tools/phrase-shots.js <baseUrl e.g. http://127.0.0.1:8987/ui> <outDir>   (playwright on NODE_PATH)
// Prints console errors per shot; exits 1 if any.
const { chromium } = require("playwright");
const [base, out] = process.argv.slice(2);
if (!base || !out) { console.error("usage: node tools/phrase-shots.js <baseUrl>/ui <outDir>"); process.exit(2); }
require("fs").mkdirSync(out, { recursive: true });
const SHOTS = [
  ["01-djay-bar12", "mode=perform&bank=2&djay&phrasebar=12.2&djfrac=.4", ".bottom"],
  ["02-chorus16-bar60", "mode=perform&bank=2&djay&phrasebar=60.3&djfrac=.2", ".bottom"],
  ["03-lastbar", "mode=perform&bank=2&djay&phrasebar=64.2&djfrac=.1", ".bottom"],
  ["03b-phrase-downbeat", "mode=perform&bank=2&djay&phrasebar=65.1&djfrac=.05&phpeak", ".bottom"],
  ["04-link-only", "mode=perform&bank=2&phrasebar=3.4&djfrac=.5", ".bottom"],
  ["05-pads", "mode=perform&bank=2&djay&phrasebar=12.2&djfrac=.4", ".floor"],
  ["06-panel-rows", "mode=load&bank=2&pad=2", ".panel"],
  ["07-sync-popover", "mode=perform&bank=2&djay&phrasebar=12.2&syncmenu", ".syncmenu"],
  ["08-full-djay", "mode=perform&bank=2&djay&phrasebar=60.3&djfrac=.2", null],
  ["09-full-1240", "mode=perform&bank=2&djay&phrasebar=60.3&djfrac=.2", null, 1240],
  ["10-rings-on", "mode=perform&bank=1&phrasebar=5.3&phrings", ".floor"],
];
(async () => {
  const br = await chromium.launch();
  let bad = 0;
  for (const [name, qs, sel, w] of SHOTS) {
    const page = await br.newPage({ viewport: { width: w || 1440, height: 900 }, deviceScaleFactor: 2 });
    const errs = [];
    page.on("console", m => { if (m.type() === "error") errs.push(m.text()); });
    page.on("pageerror", e => errs.push(String(e)));
    try {
      await page.goto(`${base}/index.html?dev&still&${qs}`, { waitUntil: "load" });
      await page.waitForTimeout(900);
      if (sel) await page.locator(sel).first().screenshot({ path: `${out}/${name}.png`, timeout: 5000 });
      else await page.screenshot({ path: `${out}/${name}.png` });
      const info = await page.evaluate(() => { const p = document.querySelector("[data-ph]"); return { phbar: p && !p.hidden, wrap: p ? p.scrollWidth > p.clientWidth : null, hasPh: document.body.classList.contains("has-ph") }; });
      console.log(name, JSON.stringify(info), errs.length ? "ERRORS: " + errs.join(" | ") : "ok");
    } catch (e) { errs.push(String(e)); console.log(name, "FAILED", String(e).split("\n")[0]); }
    finally { bad += errs.length; await page.close(); }
  }
  await br.close();
  process.exit(bad ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
