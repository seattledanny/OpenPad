// b9 check: Library Rescan button + ⌘R. Usage: node tools/rescan-test.js <baseUrl> <outDir>
const { chromium } = require("playwright");
const [base, out] = process.argv.slice(2);
(async () => {
  const br = await chromium.launch(); const page = await br.newPage({ viewport: { width: 1440, height: 900 } });
  const errs = []; page.on("pageerror", e => errs.push(e.message));
  await page.goto(base + "/index.html?dev&still", { waitUntil: "load" }); await page.waitForTimeout(800);
  await page.click("[data-mode-btn=load]"); await page.waitForTimeout(400);
  await page.locator(".rig .pad").nth(2).click(); await page.waitForTimeout(200);
  const box = page.locator(".lib .lib-list");
  await box.evaluate(b => b.scrollTop = 120); await page.waitForTimeout(100);
  const before = await page.evaluate(() => ({ sel: document.querySelector(".rig .pad.sel")?.dataset.i, top: document.querySelector(".lib .lib-list").scrollTop }));
  await page.screenshot({ path: out + "/b9-1-idle.png" });
  await page.click("[data-librescan]"); await page.waitForTimeout(150);
  const busy = await page.evaluate(() => { const b = document.querySelector("[data-librescan]"); return { dis: b.disabled, txt: b.textContent.trim(), busy: b.classList.contains("busy") }; });
  await page.screenshot({ path: out + "/b9-2-scanning.png", clip: { x: 0, y: 600, width: 520, height: 300 } });
  await page.waitForTimeout(800);
  const after = await page.evaluate(() => ({ sel: document.querySelector(".rig .pad.sel")?.dataset.i, top: document.querySelector(".lib .lib-list").scrollTop,
    toast: document.querySelector(".toast").textContent, show: document.querySelector(".toast").classList.contains("show"), dis: document.querySelector("[data-librescan]").disabled, txt: document.querySelector("[data-librescan]").textContent.trim(), n: document.querySelectorAll(".lib .li").length }));
  await page.screenshot({ path: out + "/b9-3-toast.png" });
  await page.click("[data-mode-btn=perform]"); await page.waitForTimeout(300);   // Perform, then ⌘R
  await page.keyboard.press("Meta+r"); await page.waitForTimeout(150);
  const key = await page.evaluate(() => ({ load: !!document.querySelector(".lib") && getComputedStyle(document.querySelector(".lib")).display !== "none", txt: document.querySelector("[data-librescan]").textContent.trim() }));
  await page.waitForTimeout(800);
  const key2 = await page.evaluate(() => document.querySelector(".toast").textContent);
  console.log(JSON.stringify({ before, busy, after, key, key2, errs }, null, 1));
  await br.close();
})();
