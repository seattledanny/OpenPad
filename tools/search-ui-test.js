// Check: Library search, chips, saved searches, To bank + Undo, tag editor, auto-tag line.
// Usage: node tools/search-ui-test.js <rootUrl e.g. http://127.0.0.1:8991> <outDir>   (serve the APP ROOT, playwright on NODE_PATH)
const { chromium } = require("playwright");
const fs = require("fs");
const [root, out] = process.argv.slice(2);
fs.mkdirSync(out, { recursive: true });
let pass = 0, fail = 0;
const check = (ok, what, extra) => { if (ok) pass++; else fail++; console.log(`${ok ? "PASS" : "FAIL"}  ${what}${ok || extra === undefined ? "" : "  → " + JSON.stringify(extra)}`); };
const SK = ["Come Back Here 1", "Come Back Here 2", "Finish Them", "Final Blow", "Crispy"];

(async () => {
  const br = await chromium.launch();
  const page = await br.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const errs = []; page.on("pageerror", e => errs.push(e.message));
  const open = async (extra = "") => { await page.goto(`${root}/ui/index.html?dev&still${extra}`, { waitUntil: "load" }); await page.waitForTimeout(900);
    await page.click("[data-mode-btn=load]"); await page.waitForTimeout(300); };
  const rows = () => page.$$eval(".lib .lib-list .li .meta b", els => els.map(e => e.textContent));
  const shot = async (name, panel) => {
    await page.screenshot({ path: `${out}/${name}.png` });
    if (panel) { const b = await page.locator(".lib").boundingBox(); await page.screenshot({ path: `${out}/${name}-panel.png`, clip: b }); }
  };
  const q = page.locator("[data-libq]");

  await open();
  // ── 1. search "sk"
  await q.fill("sk"); await page.waitForTimeout(150);
  let r = await rows();
  check(r.length === 5 && SK.every(n => r.includes(n)), '"sk" → exactly the 5 Shadow Klash sounds', r);
  check((await page.textContent(".sr-bar .sr-n")).trim() === "5 sounds", 'bar says "5 sounds"');
  check((await page.textContent(".sr-bar .sr-alias")).includes("sk = shadow klash"), "bar shows the alias sk = shadow klash");
  check(await page.$$eval(".lib .li .li-sub mark", m => m.length >= 5 && m.every(x => /shadow klash/i.test(x.textContent))), "source marked in lime on every row");
  check(await page.$$eval(".lib .li .li-said", s => s.length === 5), "said line under each SK row");
  check(await page.$eval("[data-srx]", b => !b.hidden) && await page.$eval(".field.search", f => f.classList.contains("has")), "✕ shows and ⌘F hides while there is text");
  await shot("01-search-sk", true);
  // Esc clears the text, then the chip
  await page.click("[data-chip='Video Games']"); await page.waitForTimeout(100);
  await q.focus(); await page.keyboard.press("Escape"); await page.waitForTimeout(100);
  check(await q.inputValue() === "" && await page.$eval("[data-chip='Video Games']", b => b.classList.contains("on")), "Esc #1 clears the text, chip stays");
  await page.keyboard.press("Escape"); await page.waitForTimeout(100);
  check(await page.$$eval(".sr-chip.on", b => b.length) === 0 && !(await page.$(".sr-bar")), "Esc #2 turns the chip off");

  // ── 2. chip Raffle
  await page.click("[data-chip='Raffle']"); await page.waitForTimeout(150);
  r = await rows();
  check(r.length >= 12 && r.includes("Drumroll"), `chip Raffle → ${r.length} sounds`, r);
  check(await page.$$eval(".lib .li .why", w => w.length > 0 && w.every(x => x.textContent === "use raffle")), 'rows say "use raffle"');
  check((await page.textContent(".sr-bar .sr-alias")).trim() === "use · raffle", "bar shows the chip rule");
  check(await page.$eval("[data-saved='0']", b => b.classList.contains("on")) && await page.$eval("[data-srstar]", b => b.classList.contains("on")), "saved Raffle + ★ marked on (q+chip match)");
  check(await page.$eval(".sr-chips", c => c.getBoundingClientRect().height > 40 && c.getBoundingClientRect().height < 70), "chips wrap to 2 lines at 312 px");
  await page.click("[data-chip='Raffle']"); await page.waitForTimeout(100);
  check(await page.$$eval(".sr-chip.on", b => b.length) === 0, "clicking the on chip turns it off");
  await page.click("[data-chip='Raffle']"); await page.waitForTimeout(150);
  await shot("02-chip-raffle", true);

  // ── 3. saved searches: save one, run one, remove one
  await page.click("[data-chip='Raffle']"); await q.fill("steel fist"); await page.waitForTimeout(100);
  check(await page.$eval("[data-srstar]", b => !b.hidden && !b.classList.contains("on")), "★ shows (not saved yet)");
  await page.click("[data-srstar]"); await page.waitForTimeout(100);
  check(await page.$eval("[data-svname]", i => i.value) === "Steel fist", "name box opens with the query, capitalized");
  await page.fill("[data-svname]", "SF"); await page.keyboard.press("Enter"); await page.waitForTimeout(200);
  let sv = await page.$$eval(".sv", b => b.map(x => x.textContent.trim()));
  check(sv.some(t => t === "SF7"), "saved pill SF shows its live count 7", sv);
  check(await page.$eval("[data-srstar]", b => b.classList.contains("on")), "★ is on for a saved query");
  await page.click(".sv:has-text('SF')", { button: "right" }); await page.waitForTimeout(100);
  check(!!(await page.$(".sv.rm")), "right-click a pill → Remove");
  await page.click(".sv.rm"); await page.waitForTimeout(200);
  sv = await page.$$eval(".sv", b => b.map(x => x.textContent.trim()));
  check(!sv.some(t => t.startsWith("SF")), "Remove drops the saved search", sv);
  await page.click("[data-saved='1']"); await page.waitForTimeout(150);   // SK
  check(await q.inputValue() === "sk" && (await rows()).length === 5, "click saved SK → runs it");

  // ── 4. To bank → confirm → toast Undo
  await page.click("[data-saved='0']"); await page.waitForTimeout(150);   // Raffle
  const before = await page.evaluate(() => window.__devBridge.DEVS.mf3d.banks[0].pads.map(p => p.name));
  await page.click("[data-srload]"); await page.waitForTimeout(150);
  check(!!(await page.$(".sr-pop")) && await page.$eval(".sr-banks button.on", b => b.textContent.startsWith("1")), "To bank card opens, current bank picked");
  check(await page.$$eval(".sr-pads i", i => i.length) === 16, "16 mini pads");
  const nRep = await page.$$eval(".sr-pads i.rep", i => i.length);
  check(nRep > 0 && (await page.textContent(".sr-warn")).includes("replaced"), `warns about ${nRep} replaced pads`);
  check((await page.textContent("[data-srgo]")).startsWith(`Replace ${nRep}`), "button says Replace N · load M");
  await shot("03-saved-to-bank-confirm", true);
  await page.click("[data-srgo]"); await page.waitForTimeout(300);
  const lb = await page.evaluate(() => (window.__devBridge.sent || []).filter(m => m.cmd === "loadBank").pop());
  const top = await rows();
  check(lb && lb.bank === 1 && lb.paths.length === Math.min(16, top.length), "loadBank posted with the top results", lb && lb.paths.length);
  const after = await page.evaluate(() => window.__devBridge.DEVS.mf3d.banks[0].pads.map(p => p.name));
  check(after[0] === top[0] && after[0] !== before[0], "pad 1 now has result #1", [after[0], top[0]]);
  check(await page.$eval(".toast", t => t.classList.contains("show") && t.classList.contains("act") && /Loaded \d+ on bank 1/.test(t.textContent) && !!t.querySelector(".undo")), "toast: Loaded N on bank 1 · Undo");
  await shot("03b-toast-undo");
  await page.click(".toast .undo"); await page.waitForTimeout(300);
  const undone = await page.evaluate(() => window.__devBridge.DEVS.mf3d.banks[0].pads.map(p => p.name));
  check(JSON.stringify(undone) === JSON.stringify(before), "Undo puts the bank back");
  check(await page.$eval(".toast", t => t.classList.contains("show") && t.textContent === "Bank 1 put back"), 'Undo → native toast "Bank 1 put back" (no page "Undone")');

  // ── 5. tag editor
  await page.click("[data-chip='Raffle']"); await q.fill("sk"); await page.waitForTimeout(150);
  await page.locator(".lib .li", { hasText: "Come Back Here 1" }).locator(".meta").click(); await page.waitForTimeout(200);
  check(await page.$eval(".lib", l => l.classList.contains("te-open")) && await page.$eval(".te", t => !t.hidden), "click a row → editor opens");
  check(await page.$eval(".lib .li.sel .meta b", b => b.textContent) === "Come Back Here 1", "row is selected");
  const autoRows = await page.$$eval(".te-row.auto", r => r.map(x => x.dataset.row));
  check(JSON.stringify(autoRows) === JSON.stringify(["source", "publisher", "type", "said", "tags"]), "auto rows = source, company, type, said, tags", autoRows);
  check(await page.$$eval(".te-row:not(.auto)", r => r.map(x => x.dataset.row).join()) === "name,use", "user's rows (solid) = name, use");
  check(await page.$eval("[data-te-save]", b => b.disabled) && (await page.textContent(".te-st")).trim() === "Saved", "Save disabled while clean");
  const visRows = await page.$$eval(".lib .lib-list .li", (els) => { const L = document.querySelector(".lib .lib-list").getBoundingClientRect(); return els.filter(e => { const r = e.getBoundingClientRect(); return r.bottom > L.top + 30 && r.top < L.bottom; }).length; });
  check(visRows >= 2, `editor leaves ${visRows} list rows in view at 900 px`);
  // edit tags: remove "catchphrase", add "arcade"
  await page.click(".te-row[data-row=tags] .tc:has-text('catchphrase') .x"); await page.waitForTimeout(100);
  check(!(await page.$eval(".te-row[data-row=tags]", r => r.classList.contains("auto"))), "editing a field makes it yours at once (no dashes)");
  await page.click("[data-te-add=tags]"); await page.keyboard.type("Arcade"); await page.keyboard.press("Enter"); await page.waitForTimeout(100);
  check((await page.$$eval(".te-row[data-row=tags] .tc", c => c.map(x => x.textContent.trim()))).includes("arcade"), "tag added, lowercase");
  check((await page.textContent(".te-st")).trim() === "Not saved" && !(await page.$eval("[data-te-save]", b => b.disabled)), "status Not saved, Save on");
  await shot("04-tag-editor", true);
  await page.click("[data-te-save]"); await page.waitForTimeout(500);
  const ts = await page.evaluate(() => (window.__devBridge.sent || []).filter(m => m.cmd === "tagSet").pop());
  check(ts && JSON.stringify(Object.keys(ts.patch)) === '["tags"]', "tagSet posted with only the changed key (tags)", ts && ts.patch);
  check(ts && JSON.stringify(ts.patch.tags) === JSON.stringify(["video game", "shadow klash", "ninja", "arcade"]), "patch.tags right", ts && ts.patch.tags);
  check((await page.textContent(".te-st")).trim() === "Saved", 'after "tagged" ok → Saved');
  // type chip → list → pick
  await page.click("[data-te-type]"); await page.waitForTimeout(100);
  check(await page.$$eval(".te-types .dm-item", i => i.length) === 11, "type list = 10 types + Other…");
  await page.click(".te-types [data-te-pick='hook']"); await page.waitForTimeout(100);
  check((await page.textContent("[data-te-type]")).trim() === "hook", "picked type shows on the chip");
  // dirty + another row → ask
  await page.locator(".lib .li", { hasText: "Finish Them" }).locator(".meta").click(); await page.waitForTimeout(150);
  check((await page.textContent(".te-foot")).includes("Save changes?"), "unsaved + other row → asks Save changes?");
  await page.click("[data-te-discard]"); await page.waitForTimeout(150);
  check((await page.textContent(".te-head h3")).trim() === "Finish Them", "Discard → the other sound opens");
  const n0 = await page.evaluate(() => (window.__devBridge.sent || []).filter(m => m.cmd === "tagSet").length);
  check(n0 === 1, "Discard sent nothing");
  await page.click("[data-te-retag]"); await page.waitForTimeout(100);
  check((await page.textContent(".te-st")).trim() === "Tagging…", "Re-tag → Tagging…");
  await page.waitForTimeout(1800);
  check((await page.textContent(".te-st")).trim() === "Saved", "Tagging… ends when the item's tags change");
  await page.locator(".lib .li.sel .meta").click(); await page.waitForTimeout(150);
  check(!(await page.$eval(".lib", l => l.classList.contains("te-open"))), "click the selected row again → closes");
  await page.locator(".lib .li", { hasText: "Crispy" }).locator(".meta").click(); await page.waitForTimeout(100);
  await page.locator(".rig .pad").first().click(); await page.waitForTimeout(50);   // focus off the fields
  await page.keyboard.press("Escape"); await page.waitForTimeout(100);
  check(!(await page.$eval(".lib", l => l.classList.contains("te-open"))), "Esc closes the editor");

  // ── 6. drag a search result onto a pad (click without move = editor, drag = load)
  await q.fill("crispy"); await page.waitForTimeout(150);
  const li = page.locator(".lib .li").first(), pad = page.locator(".rig .pad").nth(15);
  const a = await li.boundingBox(), b = await pad.boundingBox();
  await page.mouse.move(a.x + 120, a.y + 15); await page.mouse.down(); await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps: 20 }); await page.mouse.up(); await page.waitForTimeout(300);
  const p15 = await page.evaluate(() => window.__devBridge.DEVS.mf3d.banks[0].pads[15].name);
  check(p15 === "Crispy", "drag a result onto pad 16 loads it", p15);
  check(!(await page.$eval(".lib", l => l.classList.contains("te-open"))), "a drag does not open the editor");

  // ── 7. empty result + Inbox hides chips
  await q.fill("zzqq"); await page.waitForTimeout(100);
  check((await page.textContent(".lib-empty")).includes("Nothing matches “zzqq”") && !(await page.$(".sr-bar")), "zero hits: no bar, Nothing matches “…”");
  await q.fill(""); await page.click("[data-libtab=Inbox]"); await page.waitForTimeout(150);
  check(await page.$eval(".sr-chips", c => getComputedStyle(c).display === "none") && await page.$eval(".sr-saved", c => getComputedStyle(c).display === "none"), "Inbox tab hides chips + saved");
  await page.click("[data-libtab=All]"); await page.waitForTimeout(100);

  // ── 7b. review fixes: sound gone, read-only files, save timeout
  await q.fill("sk"); await page.waitForTimeout(100);
  await page.locator(".lib .li", { hasText: "Crispy" }).locator(".meta").click(); await page.waitForTimeout(150);
  await page.fill("[data-te=source]", "Shadow Klash II"); await page.waitForTimeout(50);
  await page.evaluate(() => { const b = window.__devBridge; const L = JSON.parse(JSON.stringify(b.lastLib)); L.items = L.items.filter(x => x.name !== "Crispy"); window.openpad.library(L); });
  await page.waitForTimeout(150);
  check(await page.$eval(".te", t => t.hidden) && !(await page.$eval(".lib", l => l.classList.contains("te-open"))), "sound gone from the library → sheet closes");
  check((await page.textContent(".toast")).includes("That sound is gone · edits not saved"), "…and says the edits were not saved");
  await page.evaluate(() => { const b = window.__devBridge; const L = JSON.parse(JSON.stringify(b.lastLib)); L.items.unshift({ path: "/elsewhere/Outside Thing.m4a", name: "Outside Thing", file: "Outside Thing.m4a", folder: "", kind: "sound", dur: 1,
    t: { name: "Outside Thing", source: "x", type: "sfx", said: "", tags: ["a"], use: [], auto: [], user: [], status: {}, v: 2 } }); window.openpad.library(L); });
  await q.fill("outside"); await page.waitForTimeout(150);
  await page.locator(".lib .li").first().locator(".meta").click(); await page.waitForTimeout(150);
  check(await page.$eval(".te-ro", e => e.textContent.includes("Only files in the sounds folder")) && await page.$$eval(".te-in", i => i.every(x => x.readOnly)) && !(await page.$(".te .tc-add")) && await page.$eval("[data-te-retag]", b => b.disabled),
    "file the app can't write: read-only fields + why");
  await page.click(".te-x"); await page.waitForTimeout(100);
  await open("&tagslow");
  await page.evaluate(() => { window.OpenPadTagEdit.saveMs = 400; });
  await q.fill("sk"); await page.waitForTimeout(100);
  await page.locator(".lib .li", { hasText: "Final Blow" }).locator(".meta").click(); await page.waitForTimeout(150);
  await page.fill("[data-te=publisher]", "Neon Forge Games"); await page.click("[data-te-save]"); await page.waitForTimeout(100);
  check((await page.textContent(".te-st")).trim() === "Saving…", "Save → Saving…");
  await page.waitForTimeout(600);
  check((await page.textContent(".te-st")).trim() === "Not saved" && (await page.textContent(".toast")).includes("Couldn't save the tags"), "no answer → back to Not saved + toast");
  await page.fill("[data-te=name]", ""); await page.click("[data-te-save]"); await page.waitForTimeout(100);
  check((await page.textContent(".toast")).includes("name can't be empty") && (await page.textContent(".te-st")).trim() === "Not saved", "empty name is not sent");
  await open();

  // ── 8. XSS: tag text from a file never becomes markup
  await page.evaluate(() => { window.__xss = 0; window.openpad.library({ folder: "/x", items: [{ path: "/x/a.wav", name: "<img src=x onerror=window.__xss++>", file: "a.wav", folder: "", kind: "sound", dur: 1,
    t: { name: "a", source: "<b>bold</b>", type: "sfx", said: "<img src=y onerror=window.__xss++>", tags: ["<i>t</i>", "zz\"x"], use: [], auto: [], user: [], status: {}, v: 2 } }], inbox: [], saved: [{ name: "<img src=z onerror=window.__xss++>", q: "zz", chip: null }] }); });
  await q.fill("zz"); await page.waitForTimeout(150);
  await page.locator(".lib .li").first().locator(".meta").click(); await page.waitForTimeout(200);
  check(await page.evaluate(() => window.__xss === 0 && !document.querySelector(".lib img") && !document.querySelector(".lib .li-sub b")), "tag text is escaped everywhere (rows, why, saved, editor)");

  // ── 9. auto-tag status line: offline / working / error
  await open("&autotag=offline");
  check((await page.textContent(".at-line")).includes("Tagger offline · 5 waiting") && !!(await page.$(".at-line [data-atretry]")), "offline line + Retry");
  check(await page.$eval(".lib .li", l => l.textContent.includes("waiting for the tagger")), 'new file says "waiting for the tagger"');
  await shot("05-autotag-offline", true);
  await page.click("[data-atretry]"); await page.waitForTimeout(150);
  check(await page.$eval(".at-line", l => l.classList.contains("working") && /Tagging 5…/.test(l.textContent)), "Retry → Tagging N…");
  await shot("05b-autotag-working", true);
  await page.waitForTimeout(1700);
  check(await page.$eval(".at-line", l => l.hidden), "idle → line hidden");
  await open("&autotag=error");
  check((await page.textContent(".at-line")).includes("Tagger refused the app (token)"), "error line shows lastError");
  await shot("05c-autotag-error", true);
  await open("&fallback");
  const fb = page.locator(".lib .li").first();
  if (await fb.count()) { await fb.locator(".meta").click(); await page.waitForTimeout(100); }
  check(!(await page.$eval(".lib", l => l.classList.contains("te-open"))), "built-in fallback library: no editor");
  // idle board shot
  await open("&nosaved");
  check((await page.textContent(".sr-saved")).includes("none yet"), "no saved searches → none yet · ★ saves this search");
  await shot("00-idle", true);

  check(errs.length === 0, "no page errors", errs);
  console.log(`\n${pass} passed, ${fail} failed`);
  await br.close();
  process.exit(fail ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
