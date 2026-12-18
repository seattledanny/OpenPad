// README screenshots (docs/screenshots): dev bridge, neutral demo sounds only (&neutral), headless, 1440x900 @2x.
// Usage: python3 -m http.server 8987 (repo root), then: node tools/readme-shots.js http://127.0.0.1:8987/ui docs/screenshots
// Exits 1 on any console error, or if a brand / game / song name shows up on a page.
const { chromium } = require("playwright");
let [base, out] = process.argv.slice(2);
if (!base || !out) { console.error("usage: node tools/readme-shots.js <baseUrl>/ui <outDir>"); process.exit(2); }
const fs = require("fs"), path = require("path"), os = require("os");
base = String(base || "").replace(/\/+$/, "");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "openpad-shots-"));   // shots land in out/ only if every page is clean
const SHOTS = [
  ["perform", "mode=perform&bank=2"],
  ["load", "mode=load&bank=2"],
  ["learn", "mode=load&bank=1&wizard=learn"],
];
const BANNED = /steel fist|shadow klash|combo king|jump hero|tiny planet|crystal quest|turbo fox|maze muncher|hoop slam|star saga|orbit strike|arena rush|pixel works|neon forge|flame wave|come back here|finish them|final blow|crispy|game show losing horn|night drive|morning glow|groove line|nova lane|v0\.6/i;   // the dev bridge's non-neutral demo names
const SHORT = /\bMF3D\b/i;   // visible text only (ids and classes say mf3d)
(async () => {
  const br = await chromium.launch(process.env.PW_CHROMIUM ? { executablePath: process.env.PW_CHROMIUM } : {});   // PW_CHROMIUM = use an already-downloaded browser
  let bad = 0;
  try {
    for (const [name, qs] of SHOTS) {
      const page = await br.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
      const errs = [];
      page.on("console", m => { if (m.type() === "error" && !/favicon/i.test(m.text())) errs.push(m.text()); });
      page.on("pageerror", e => errs.push(String(e)));
      await page.goto(`${base}/index.html?dev&still&neutral&${qs}`, { waitUntil: "load", timeout: 20000 });
      await page.waitForFunction(() => document.querySelectorAll(".lib .row, .lib [data-path], .pad").length > 0 && document.querySelector(".tag.ver")?.textContent.trim(), null, { timeout: 15000 });
      await page.waitForTimeout(800);   // let the still frame settle
      const [text, html] = await page.evaluate(() => [document.body.innerText, document.documentElement.outerHTML]);
      const hits = [...new Set((html.match(new RegExp(BANNED.source, "gi")) || []).map(h => h.toLowerCase()))];
      if (SHORT.test(text)) hits.push("MF3D (visible)");
      if (hits.length) { bad++; console.log(`${name}: banned text on page: ${hits.join(", ")}`); }
      if (errs.length) { bad++; console.log(`${name}: console errors:\n  ` + errs.join("\n  ")); }
      await page.screenshot({ path: `${tmp}/${name}.png` });
      if (!hits.length && !errs.length) console.log(`${name}: ok`);
      await page.close();
    }
  } catch (e) { bad++; console.log("failed: " + e.message); }
  finally { await br.close(); }
  if (bad) { console.log(`not copied; check shots in ${tmp}`); process.exit(1); }
  fs.mkdirSync(out, { recursive: true });
  for (const [name] of SHOTS) fs.copyFileSync(`${tmp}/${name}.png`, `${out}/${name}.png`);
  console.log(`saved to ${out}`);
})();
