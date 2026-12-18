// Check: the Lights tab (v0.9). Tab + panel, shows on the on-screen pads, settings saved, frames to the controller
// only when "On the controller" is on (or the startup show plays), pads still play, Perform clears the screen.
// Usage: node tools/lights-ui-test.js <rootUrl e.g. http://127.0.0.1:8991> <outDir>   (serve the APP ROOT, playwright on NODE_PATH;
//        optional PW_CHROME=/path/to/chrome-headless-shell if the playwright build and the installed browser differ)
const { chromium } = require("playwright");
const fs = require("fs");
const [root, out] = process.argv.slice(2);
fs.mkdirSync(out, { recursive: true });
let pass = 0, fail = 0;
const check = (ok, what, extra) => { if (ok) pass++; else fail++; console.log(`${ok ? "PASS" : "FAIL"}  ${what}${ok || extra === undefined ? "" : "  → " + JSON.stringify(extra)}`); };

(async () => {
  const br = await chromium.launch(process.env.PW_CHROME ? { executablePath: process.env.PW_CHROME } : {});   // PW_CHROME = a browser already on disk
  const page = await br.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const errs = []; page.on("pageerror", e => errs.push(e.message));
  const frames = () => page.evaluate(() => window.__devBridge.lightsFrames || 0);
  const lastRgb = () => page.evaluate(() => window.__devBridge.lightsLast);

  // ── 1. startup show: frames go to the controller for ~3 s, then stop (Load tab, controller switch off)
  await page.goto(`${root}/ui/index.html?dev`, { waitUntil: "load" });
  await page.waitForTimeout(1200);
  const f1 = await frames();
  check(f1 > 10, "startup show sends frames to the controller", f1);
  await page.waitForTimeout(3600);
  const r1 = await lastRgb(), f2 = await frames(); await page.waitForTimeout(500);
  check(Array.isArray(r1) && r1.length === 0 && (await frames()) === f2, "startup show ends: empty frame, no more frames", { r1, f2 });

  // ── 2. Lights tab
  await page.click("[data-mode-btn=lights]"); await page.waitForTimeout(600);
  check(await page.evaluate(() => document.body.dataset.mode) === "lights", "Lights tab opens");
  check(await page.isVisible(".lx-panel") && !(await page.isVisible(".panel")) && !(await page.isVisible(".lib")), "Lights panel shows; Load panel + library hidden");
  check(await page.locator(".lx-show").count() === 15, "15 shows in the picker", await page.locator(".lx-show").count());
  const lv = await page.$$eval(".rig .pad", els => els.map(e => e.style.getPropertyValue("--lx")).filter(Boolean).length);
  check(lv === 16, "show drawn on all 16 on-screen pads", lv);
  const fTab = await frames(); await page.waitForTimeout(500);
  check((await frames()) === fTab, "switch off: the tab preview sends nothing to the controller");

  // ── 3. pick a show, settings saved
  await page.click("[data-lxshow=beat]"); await page.waitForTimeout(300);
  check(await page.evaluate(() => window.OpenPadLights.running) === "beat", "picking Beat Pulse runs it");
  check(await page.evaluate(() => (window.__devBridge && document.querySelector(".lx-show.on").dataset.lxshow)) === "beat", "picker marks it");
  await page.click(".lx-seg[data-lx=speed] button[data-v='1.5']"); await page.waitForTimeout(200);
  await page.click(".lx-seg[data-lx=palette] button[data-v=mono]"); await page.waitForTimeout(200);
  check(await page.isVisible(".lx-hue"), "One colour shows the colour slider");
  const saved = await page.evaluate(() => window.OpenPadLights.settings);
  check(saved.show === "beat" && saved.speed === 1.5 && saved.palette === "mono", "settings kept", saved);

  // ── 4. On the controller → frames; off → empty frame
  await page.click("[data-lxsw=on]"); await page.waitForTimeout(700);
  const r2 = await lastRgb();
  check((await frames()) > fTab + 8 && Array.isArray(r2) && r2.length === 48 && r2.every(v => Number.isInteger(v) && v >= 0 && v <= 255), "on: 48 colour values many times a second", r2 && r2.length);
  await page.click("[data-lxsw=on]"); await page.waitForTimeout(300);
  check(JSON.stringify(await lastRgb()) === "[]", "off: empty frame sends the controller back to normal");

  // ── 5. pads still play in Lights, hits reach the show
  await page.click("[data-lxshow=ripple]"); await page.waitForTimeout(200);
  const pad = page.locator(".rig .pad").nth(5);
  await pad.dispatchEvent("pointerdown", { button: 0, pointerId: 1, isPrimary: true });
  await page.waitForTimeout(300);
  const lit = await page.$$eval(".rig .pad", els => +els[5].style.getPropertyValue("--lv"));   // held pad = full ring
  await pad.dispatchEvent("pointerup", { button: 0, pointerId: 1, isPrimary: true });
  check(lit > 0.3, "pad plays in Lights and the hit lights it up (Ripple)", lit);

  // ── 6. tilt pad
  await page.$eval("[data-lxtilt]", el => el.scrollIntoView({ block: "center" }));   // not under the sticky tuning footer
  const tp = await page.locator("[data-lxtilt]").boundingBox();
  await page.mouse.move(tp.x + tp.width / 2, tp.y + tp.height / 2); await page.mouse.down();
  await page.mouse.move(tp.x + tp.width - 4, tp.y + 6, { steps: 4 }); await page.waitForTimeout(100);
  const dot = await page.$eval(".lx-tilt i", e => e.style.left);
  await page.mouse.up();
  check(parseFloat(dot) > 80, "tilt pad moves the dot", dot);

  // ── 7. Perform clears the show from the screen
  await page.click("[data-mode-btn=perform]"); await page.waitForTimeout(300);
  const left = await page.$$eval(".rig .pad", els => els.filter(e => e.style.getPropertyValue("--lx")).length);
  check(left === 0, "Perform: on-screen pads back to normal", left);
  check(errs.length === 0, "no page errors", errs);

  // ── shots (frozen clock)
  for (const [id, t] of [["spiral", 1.1], ["compass", 0], ["beat", 0.05]]) {
    await page.goto(`${root}/ui/index.html?dev&still&mode=lights&lx=${id}&lxt=${t}`, { waitUntil: "load" });
    await page.waitForFunction(() => document.querySelectorAll(".rig .pad")[0]?.style.getPropertyValue("--lx"), null, { timeout: 5000 });
    await page.waitForTimeout(300);
    await page.screenshot({ path: `${out}/lights-${id}.png` });
  }
  check(errs.length === 0, "no page errors in the shots", errs);
  await br.close();
  console.log(`${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
})();
