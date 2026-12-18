// Check: piece E · Save / Load popover (layouts + mappings) and the Export dialog, against the dev fakes (ui/dev-saveload.js).
// Usage: node tools/saveload-ui-test.js <rootUrl e.g. http://127.0.0.1:8993> <outDir>   (serve the APP ROOT, playwright on NODE_PATH)
// If ui/index.html doesn't load saveload.css / dev-saveload.js / saveload.js yet, the test injects them after load.
const { chromium } = require("playwright");
const fs = require("fs");
const [root, out] = process.argv.slice(2);
if (!root || !out) { console.error("usage: node tools/saveload-ui-test.js <rootUrl> <outDir>"); process.exit(2); }
fs.mkdirSync(out, { recursive: true });
let pass = 0, fail = 0;
const check = (ok, what, extra) => { if (ok) pass++; else fail++; console.log(`${ok ? "PASS" : "FAIL"}  ${what}${ok || extra === undefined ? "" : "  → " + JSON.stringify(extra)}`); };

(async () => {
  const br = await chromium.launch();
  const page = await br.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 });
  const errs = []; page.on("pageerror", e => errs.push(e.message));
  page.on("console", m => { if (m.type() === "error") errs.push("console: " + m.text()); });
  const wait = ms => page.waitForTimeout(ms);
  const open = async () => {
    await page.goto(`${root}/ui/index.html?dev&still`, { waitUntil: "load" }); await wait(900);
    await page.click("[data-mode-btn=load]"); await wait(200);
    if (!(await page.evaluate(() => !!window.OpenPadSaveLoad))) {
      await page.addStyleTag({ url: `${root}/ui/saveload.css` });
      if (!(await page.evaluate(() => !!window.__devSL))) await page.addScriptTag({ url: `${root}/ui/dev-saveload.js` });
      await page.addScriptTag({ url: `${root}/ui/saveload.js` });
      await page.evaluate(() => window.__devBridge.send()); await wait(200);
    }
  };
  const sent = cmd => page.evaluate(c => window.__devSL.sent.filter(m => m.cmd === c), cmd);
  const lastSent = async cmd => (await sent(cmd)).pop();
  const shot = name => page.screenshot({ path: `${out}/${name}.png` });
  const overflow = () => page.evaluate(() => {   // text cut off without an ellipsis, or a box poking out of the popover / dialog
    const bad = [];
    const roots = [...document.querySelectorAll(".sl-pop:not([hidden]), .sl-x .wz-card, .sl-wrap .sv-btn")];
    for (const r of roots) {
      const rb = r.getBoundingClientRect();
      if (rb.right > innerWidth + 1 || rb.bottom > innerHeight + 1 || rb.left < -1) bad.push("root off screen: " + r.className);
      for (const el of r.querySelectorAll("*")) {
        const cs = getComputedStyle(el); if (cs.display === "none" || cs.visibility === "hidden" || !el.offsetParent && cs.position !== "fixed") continue;
        if (el.tagName === "SELECT" || el.tagName === "svg" || el.closest("svg")) continue;
        const b = el.getBoundingClientRect(); if (!b.width) continue;
        if (b.right > rb.right + 1 || b.left < rb.left - 1) bad.push(`out: ${el.tagName}.${el.className} "${(el.textContent || "").slice(0, 30)}"`);
        const hasText = [...el.childNodes].some(n => n.nodeType === 3 && n.textContent.trim());
        if (hasText && el.scrollWidth > el.clientWidth + 1 && cs.textOverflow !== "ellipsis" && cs.overflow !== "visible" && !["INPUT", "TEXTAREA"].includes(el.tagName))
          bad.push(`clipped: ${el.tagName}.${el.className} "${el.textContent.slice(0, 30)}"`);
      }
    }
    return bad;
  });

  await open();
  // ── 1. header button
  const btn = page.locator("[data-saveload-btn]");
  check(await btn.count() === 1, "header button mounted");
  check(await page.evaluate(() => { const w = document.querySelector(".sl-wrap"), p = w && w.previousElementSibling; return !!(p && p.classList.contains("sep") && p.previousElementSibling.classList.contains("devpick")); }), "button sits after the Controller picker + its divider");
  check((await btn.textContent()).replace(/\s+/g, " ").trim() === "Save / LoadParty Starter", "label: Save / Load + loaded name", await btn.textContent());
  check(await page.locator("[data-saveload-btn] .dirty").count() === 1, "dirty dot shows (unsaved changes)");
  const H0 = await page.evaluate(() => { const t = document.querySelector("header.top"); return { tight: document.querySelector(".sl-wrap").classList.contains("tight"), over: t.scrollWidth - t.clientWidth }; });
  console.log("      header at 1440 (2 controllers):", JSON.stringify(H0));
  await shot("00-header");

  // ── 2. layouts tab
  await btn.click(); await wait(250);
  check(await page.evaluate(() => window.OpenPadSaveLoad.isOpen()) && await page.locator(".sl-pop:not([hidden])").count() === 1, "click opens the popover");
  check((await sent("storeList")).map(m => m.what).sort().join() === "layout,mapping", "asks for both lists on open");
  check((await page.textContent(".sl-tab.on")).includes("Layouts") && (await page.textContent(".sl-tab.on .n")).trim() === "5", "Layouts tab on, count 5");
  check((await page.textContent(".sl-tab:not(.on) .n")).trim() === "4", "Mappings count 4");
  check((await page.textContent(".sl-now strong")) === "Party Starter" && (await page.textContent(".sl-now em")).includes("changed since last save (2 pads)"), "loaded card: name + changed (2 pads)");
  check(!(await page.isDisabled(".sl-now [data-sl=save]")) && (await page.textContent(".sl-now [data-sl=save] kbd")) === "⌘S", "Save enabled when dirty, ⌘S hint");
  let names = await page.$$eval(".sl-list .sl-row .nm", e => e.map(x => x.textContent));
  check(names.join("|") === "Party Starter|Raffle Night|Warm-up Hour|Crowd Cheer Set|Sound Board Basics", "rows newest first", names);
  check(await page.$$eval(".sl-row.cur", r => r.length === 1 && r[0].querySelector(".nm").textContent === "Party Starter" && !!r[0].querySelector(".chk")), "✓ on the loaded one");
  check(await page.$$eval(".sl-row .sw i", i => i.length) === 20, "4 colour dots per layout row");
  const meta0 = await page.locator(".sl-list .sl-row").nth(0).locator(".t > span").textContent();
  check(meta0.replace(/\s+/g, " ") === "Midi Fighter 3D·4 banks·52 pads", "meta: device · banks · pads", meta0);
  check(/^today \d/.test(await page.locator(".sl-list .sl-row").nth(0).locator(".when").textContent()), "date: today + time");
  const metaK = await page.locator(".sl-list .sl-row").nth(3).locator(".t > span").textContent();
  check(metaK.includes("Korg nanoPAD2") && metaK.includes("fits: 16 pads"), "other-controller layout says fits: N pads", metaK);
  // hover shows actions
  await page.locator(".sl-list .sl-row").nth(1).hover(); await wait(80);
  check(await page.locator(".sl-list .sl-row").nth(1).locator(".acts").isVisible() && !(await page.locator(".sl-list .sl-row").nth(1).locator(".when").isVisible()), "hover row: Load · Rename · Export · Delete replace the date");
  check((await page.locator(".sl-list .sl-row").nth(1).locator(".acts button").allTextContents()).join("|") === "Load|Rename|Export|Delete", "action buttons in order");

  // ── 3. rename
  await page.locator(".sl-list .sl-row").nth(2).hover();
  await page.locator(".sl-list .sl-row").nth(2).locator("[data-sl=rename]").click(); await wait(100);
  check(await page.evaluate(() => document.activeElement && document.activeElement.matches("[data-sl-ren]")) && await page.inputValue("[data-sl-ren]") === "Warm-up Hour", "Rename → inline field, focused, filled");
  check((await page.$$eval(".sl-row.editing .kb", k => k.map(x => x.textContent))).join("|") === "↵ save|esc", "↵ save / esc hints");
  // mockup shot: rename open + Raffle hovered with Delete armed
  await page.locator(".sl-list .sl-row").nth(1).hover();
  await page.locator(".sl-list .sl-row").nth(1).locator("[data-sl=delete]").click(); await wait(100);
  check((await page.locator(".sl-list .sl-row").nth(1).locator("[data-sl=delete]").textContent()) === "Delete? click again", "Delete first click arms: Delete? click again");
  check(await page.$$eval("[data-sl-ren]", i => i.length) === 1, "rename field survives a click elsewhere in the list");
  await page.locator(".sl-list .sl-row").nth(1).hover(); await wait(60);
  await shot("01-layouts");
  check((await overflow()).length === 0, "no overflow · layouts 1440", await overflow());
  // esc cancels rename (and leaves popover open)
  await page.focus("[data-sl-ren]"); await page.keyboard.press("Escape"); await wait(100);
  check(await page.$$eval("[data-sl-ren]", i => i.length) === 0 && await page.evaluate(() => window.OpenPadSaveLoad.isOpen()), "Esc in rename cancels it, popover stays");
  check((await sent("storeRename")).length === 0, "cancel sends nothing");
  // rename for real
  await page.locator(".sl-list .sl-row").nth(2).hover();
  await page.locator(".sl-list .sl-row").nth(2).locator("[data-sl=rename]").click(); await wait(80);
  await page.fill("[data-sl-ren]", "Warm-up <b>Hour</b> 2"); await page.keyboard.press("Enter"); await wait(250);
  let m = await lastSent("storeRename");
  check(m && m.what === "layout" && m.id === "warm-up-hour" && m.name === "Warm-up <b>Hour</b> 2", "↵ sends storeRename", m);
  names = await page.$$eval(".sl-list .sl-row .nm", e => e.map(x => x.textContent));
  check(names.includes("Warm-up <b>Hour</b> 2") && await page.$$eval(".sl-list b b", b => b.length) === 0, "new name shows, HTML escaped", names);

  // ── 4. delete two-click + reset after 3 s
  const delBtn = () => page.locator(".sl-list .sl-row").nth(4).locator("[data-sl=delete]");
  await page.locator(".sl-list .sl-row").nth(4).hover(); await delBtn().click(); await wait(100);
  check((await delBtn().textContent()) === "Delete? click again" && (await sent("storeDelete")).length === 0, "first click only arms");
  await wait(3200); await page.locator(".sl-list .sl-row").nth(4).hover();
  check((await delBtn().textContent()) === "Delete", "armed Delete resets after 3 s");
  await delBtn().click(); await wait(80); await delBtn().click(); await wait(250);
  m = await lastSent("storeDelete");
  check(m && m.id === "sound-board-basics", "second click sends storeDelete", m);
  check(!(await page.$$eval(".sl-list .sl-row .nm", e => e.map(x => x.textContent))).includes("Sound Board Basics") && (await page.textContent(".sl-tab.on .n")).trim() === "4", "row gone, count 4");

  // ── 5. Save as… + Save
  await page.click(".sl-now [data-sl=saveas]"); await wait(100);
  check(await page.evaluate(() => document.activeElement && document.activeElement.matches("[data-sl-saveas]")), "Save as… → name field focused");
  await page.fill("[data-sl-saveas]", "Late Night"); await page.keyboard.press("Enter"); await wait(300);
  m = await lastSent("storeSave");
  check(m && m.what === "layout" && !m.id && m.name === "Late Night", "Save as sends storeSave without id", m);
  check((await page.textContent(".sl-now strong")) === "Late Night" && (await page.textContent(".sl-now em")).startsWith("saved") && await page.isDisabled(".sl-now [data-sl=save]"), "now Late Night, saved, Save greyed (clean)");
  check((await page.$$eval(".sl-list .sl-row .nm", e => e.map(x => x.textContent)))[0] === "Late Night" && (await btn.textContent()).includes("Late Night") && await page.locator("[data-saveload-btn] .dirty").count() === 0, "new row on top, header follows, no dot", [await page.$$eval(".sl-list .sl-row .nm", e => e.map(x => x.textContent)), await btn.textContent(), await page.locator("[data-saveload-btn] .dirty").count()]);
  await page.evaluate(() => window.__devSL.dirty(true)); await wait(200);
  check(!(await page.isDisabled(".sl-now [data-sl=save]")), "dirty again → Save enabled");
  await page.click(".sl-now [data-sl=save]"); await wait(250);
  m = await lastSent("storeSave");
  check(m && m.id === "late-night" && m.name === "Late Night", "Save sends storeSave with id", m);
  // save() API (⌘S)
  await page.evaluate(() => window.__devSL.dirty(true)); await wait(150);
  const nSave = (await sent("storeSave")).length;
  await page.evaluate(() => window.OpenPadSaveLoad.save()); await wait(250);
  check((await sent("storeSave")).length === nSave + 1 && (await lastSent("storeSave")).id === "late-night", "save() saves the loaded layout");

  // ── 6. Load (dirty → two-click)
  await page.evaluate(() => window.__devSL.dirty(true)); await wait(150);
  const rr = () => page.locator(".sl-list .sl-row", { hasText: "Raffle Night" });
  await rr().hover(); await rr().locator("[data-sl=load]").click(); await wait(100);
  check((await sent("storeLoad")).length === 0 && (await rr().locator("[data-sl=load]").textContent()).includes("Lose changes"), "with unsaved changes, Load asks first");
  await rr().locator("[data-sl=load]").click(); await wait(300);
  m = await lastSent("storeLoad");
  check(m && m.what === "layout" && m.id === "raffle-night", "second click sends storeLoad", m);
  check(!(await page.evaluate(() => window.OpenPadSaveLoad.isOpen())) && (await btn.textContent()).includes("Raffle Night"), "popover closes, header shows Raffle Night");

  // ── 7. mappings tab
  await btn.click(); await wait(200);
  await page.click("[data-sl-tab=mapping]"); await wait(150);
  check((await page.textContent(".sl-now .eyebrow")).includes("Loaded mapping · Midi Fighter 3D") && (await page.textContent(".sl-now strong")) === "My MF3D — party", "loaded mapping card");
  check(await page.isDisabled(".sl-now [data-sl=save]"), "Save greyed when the mapping is clean");
  check((await btn.textContent()).includes("My MF3D — party"), "header shows the mapping name on this tab");
  const eb = await page.$$eval(".sl-list .eyebrow", e => e.map(x => x.textContent));
  check(eb[0] === "For Midi Fighter 3D" && eb[1] === "Other controllers", "groups: For <device> / Other controllers", eb);
  check(await page.locator(".sl-row.cur .bdg.auto").count() === 1 && (await page.textContent(".sl-row.cur .bdg.auto")).toLowerCase() === "loads on plug-in", "LOADS ON PLUG-IN chip on the auto one");
  const defRow = page.locator(".sl-list .sl-row", { hasText: "Default" });
  check((await defRow.locator(".t > span").textContent()) === "as the device file ships" && (await defRow.locator(".when").textContent()) === "built in", "Default row: as the device file ships · built in");
  check(await page.locator(".sl-row", { hasText: "MPD218" }).locator(".bdg.untested").count() === 1 && await page.locator(".sl-row", { hasText: "TempoPAD" }).locator(".bdg.untested").count() === 0, "UNTESTED chip only when verified === false");
  check((await page.textContent(".sl-tip")).includes("Plug in a controller and its last mapping loads by itself."), "plug-in tip");
  check(await page.locator(".sl-row .sw.dev svg").count() === 5, "sliders icon on mapping rows");
  await page.locator(".sl-list .sl-row", { hasText: "karaoke" }).hover(); await wait(60);
  await shot("02-mappings");
  check((await overflow()).length === 0, "no overflow · mappings 1440", await overflow());
  await defRow.hover();
  check((await defRow.locator(".acts button").allTextContents()).join("|") === "Load", "Default row: Load only");
  await defRow.locator("[data-sl=load]").click(); await wait(250);
  m = await lastSent("storeLoad");
  check(m && m.what === "mapping" && m.id === "__default", 'Default loads with id "__default"', m);
  await btn.click(); await wait(150);
  check((await page.textContent(".sl-now strong")) === "Default" && (await page.textContent(".sl-now em")).includes("as the device file ships"), "Default loaded card");
  await page.locator(".sl-list .sl-row", { hasText: "MPD218" }).hover();
  await page.locator(".sl-list .sl-row", { hasText: "MPD218" }).locator("[data-sl=load]").click(); await wait(200);
  m = await lastSent("storeLoad");
  check(m && m.id === "mpd218-knobs" && m.device === "akai-mpd218", "other-controller mapping loads with its device", m);

  // ── 8. Esc + click outside
  await btn.click(); await wait(150);
  await page.keyboard.press("Escape"); await wait(100);
  check(!(await page.evaluate(() => window.OpenPadSaveLoad.isOpen())), "Esc closes the popover");
  check(await page.evaluate(() => document.body.dataset.mode) === "load", "Esc/Tab did not flip the app mode");
  await btn.click(); await wait(150);
  await page.mouse.click(1300, 700); await wait(100);
  check(!(await page.evaluate(() => window.OpenPadSaveLoad.isOpen())), "click outside closes");
  await btn.click(); await wait(150);
  await page.keyboard.press("Tab"); await wait(50);
  check(await page.evaluate(() => document.body.dataset.mode) === "load", "Tab inside the popover moves focus, no mode flip", await page.evaluate(() => [document.body.dataset.mode, document.activeElement.outerHTML.slice(0, 80)]));
  await page.keyboard.press("Escape");

  // ── 9. footer: Import / Browse
  await btn.click(); await wait(150);
  check((await page.textContent(".sl-foot .where")) === "drop a .openpad file anywhere", "drop hint");
  await page.click(".sl-foot [data-sl=import]"); await wait(150);
  check((await sent("importPick")).length === 1 && !(await page.evaluate(() => window.OpenPadSaveLoad.isOpen())), "Import… posts importPick");
  await page.evaluate(() => { window.__shareOpened = null; window.OpenPadShare = window.OpenPadShare || { open: k => { window.__shareOpened = k; } }; });
  await btn.click(); await wait(150);
  await page.click(".sl-foot [data-sl=browse]"); await wait(100);
  check(await page.evaluate(() => window.__shareOpened) === "browse" || await page.evaluate(() => !!(window.OpenPadShare && window.OpenPadShare.isOpen && window.OpenPadShare.isOpen())), "Browse community → OpenPadShare.open(\"browse\")");
  await page.keyboard.press("Escape");

  // ── 10. export dialog
  await btn.click(); await wait(150);
  await page.click("[data-sl-tab=layout]"); await wait(100);
  await page.click(".sl-foot [data-sl=exportdlg]"); await wait(300);
  check(await page.locator(".sl-x .wz-card").count() === 1 && !(await page.evaluate(() => window.OpenPadSaveLoad.isOpen())), "Export… opens the dialog (popover closes)");
  check((await page.textContent(".sl-x h2")) === "Export a layout" && (await page.textContent(".sl-x .seg button.on")) === "Layout", "title + Layout picked");
  check((await page.textContent(".sl-x .fx .hint")).startsWith("Layout = sounds on pads"), "one-line explainer");
  check((await page.textContent(".sl-x .in.sel .v")) === "Raffle Night" && (await page.textContent(".sl-x .in.sel em")) === "loaded", "Which one: the loaded one, marked loaded");
  check(await page.inputValue("[data-x=name]") === "Raffle Night" && await page.evaluate(() => document.activeElement.dataset.x === "name"), "Name in the file = item name, focused");
  check((await page.textContent(".sl-x .cbx .t b")) === "Include sounds" && (await page.textContent(".sl-x .rights")).includes("Only include sounds you made or have the rights to share.") && (await page.textContent(".sl-x .rights")).includes("Turning this on puts the audio files inside the .openpad file."), "Include sounds + rights warning");
  m = await lastSent("exportInfo");
  check(m && m.what === "layout" && m.id === "raffle-night", "asks exportInfo for it", m);
  await wait(150);
  check((await page.textContent(".sl-x .fcard .hd b")) === "raffle-night.openpad" && (await page.textContent(".sl-x .fcard .hd .t span")).includes("no audio"), "file card: name + no audio", await page.textContent(".sl-x .fcard"));
  let lis = await page.$$eval(".sl-x .fcard li", l => l.map(x => x.textContent));
  check(lis[0].startsWith("Layout: 3 banks, 38 pads") && lis[2].includes("30 sounds") && lis[3].includes("off · would add about 96 MB"), "checks list from exportInfo", lis);
  check((await page.textContent(".sl-x .fcard .ft")).includes("Made on Midi Fighter 3D. Opens on any controller with 16 pads per bank."), "Made on X footer");
  await page.fill("[data-x=author]", "dj test"); await page.fill("[data-x=note]", "Horns and cheers on bank 1, loops on bank 2.");
  // pick another one from Which one
  await page.selectOption("[data-x=which]", { label: "Party Starter" }); await wait(200);
  check(await page.inputValue("[data-x=name]") === "Party Starter" && (await lastSent("exportInfo")).id === "party-starter", "Which one change → name + exportInfo follow");
  check((await page.textContent(".sl-x .fcard .hd b")) === "party-starter.openpad", "side column follows");
  check(await page.inputValue("[data-x=author]") === "dj test" && await page.inputValue("[data-x=note]") === "Horns and cheers on bank 1, loops on bank 2.", "typed fields survive a redraw");
  await page.focus("[data-x=name]");
  await shot("03-export");
  check((await overflow()).length === 0, "no overflow · export 1440", await overflow());
  // include sounds
  await page.click(".sl-x .cbx"); await wait(120);
  check(await page.isChecked("[data-x=sounds]") && (await page.$$eval(".sl-x .fcard li", l => l[3].textContent)).includes("on · adds about 212 MB") && (await page.textContent(".sl-x .fcard .hd .t span")).includes("with audio"), "Include sounds on → audio row on", [await page.isChecked("[data-x=sounds]"), await page.textContent(".sl-x .fcard")]);
  check(await page.isDisabled("[data-x=share]") && (await page.textContent(".sl-x .sl-x-why")).includes("never go to the community"), "Share to community off with sounds");
  await shot("04-export-sounds");
  // save: cancelled = silent, failed = toast, ok = toast + close
  await page.evaluate(() => { window.__devSL.next = "cancel"; });
  await page.click("[data-x=save]"); await wait(250);
  m = await lastSent("exportItem");
  check(m && m.what === "layout" && m.id === "party-starter" && m.includeSounds === true && m.author === "dj test" && m.note.startsWith("Horns") && m.name === "Party Starter", "exportItem payload", m);
  check(await page.locator(".sl-x").count() === 1 && !(await page.evaluate(() => document.querySelector(".toast").classList.contains("show"))), "cancelled: silent, dialog stays");
  await page.evaluate(() => { window.__devSL.next = "fail"; });
  await page.click("[data-x=save]"); await wait(250);
  check((await page.textContent(".toast")).startsWith("Couldn't save the file") && await page.locator(".sl-x").count() === 1, "failed: toast, dialog stays");
  await page.click(".sl-x .cbx"); await wait(80);
  await page.click("[data-x=save]"); await wait(250);
  check((await page.textContent(".toast")) === "Saved party-starter.openpad" && await page.locator(".sl-x").count() === 0, "ok: toast + dialog closes");
  check((await lastSent("exportItem")).includeSounds === false, "sounds off → includeSounds false");

  // mapping / device kinds + community share
  await page.evaluate(() => window.OpenPadSaveLoad.openExport("mapping", null)); await wait(250);
  check((await page.textContent(".sl-x h2")) === "Export a mapping" && await page.locator(".sl-x .cbx").count() === 0, "mapping: no Include sounds");
  check((await page.textContent(".sl-x .fx .hint")).startsWith("Mapping = "), "mapping explainer");
  await page.click("[data-x-what=device]"); await wait(250);
  check((await page.textContent(".sl-x h2")) === "Export a device" && (await page.textContent(".sl-x .in.sel .v")) === "Midi Fighter 3D" && (await lastSent("exportInfo")).what === "device", "device kind");
  await page.click("[data-x-what=layout]"); await wait(250);
  await page.click("[data-x=share]"); await wait(200);
  m = await lastSent("communityShare");
  check(m && m.what === "layout" && m.includeSounds === undefined && await page.locator(".sl-x").count() === 0, "Share to community… posts communityShare and closes", m);
  // a file the engine can't find
  await page.evaluate(() => window.OpenPadSaveLoad.openExport("layout", "gone-one")); await wait(250);
  check((await page.textContent(".sl-x .fcard .hd b")) === "Can't find this one" && await page.isDisabled("[data-x=save]") && await page.isDisabled("[data-x=share]"), "missing: says so, Save + Share off");
  await page.keyboard.press("Escape"); await wait(80);
  // Save is one click per Save panel
  await page.evaluate(() => window.OpenPadSaveLoad.openExport("layout", "party-starter")); await wait(200);
  const nEx = (await sent("exportItem")).length;
  await page.evaluate(() => { const b = document.querySelector("[data-x=save]"); b.click(); b.click(); }); await wait(250);
  check((await sent("exportItem")).length === nEx + 1, "double click on Save sends one exportItem");
  // Esc closes the dialog; Tab is trapped
  await page.evaluate(() => window.OpenPadSaveLoad.openExport("layout", "party-starter")); await wait(200);
  for (let i = 0; i < 25; i++) await page.keyboard.press("Tab");
  check(await page.evaluate(() => !!document.activeElement.closest(".sl-x")) && await page.evaluate(() => document.body.dataset.mode) === "load", "Tab stays inside the dialog", await page.evaluate(() => [document.body.dataset.mode, document.activeElement.outerHTML.slice(0, 80)]));
  await page.keyboard.press("Escape"); await wait(100);
  check(await page.locator(".sl-x").count() === 0, "Esc closes the dialog");
  // row Export → dialog for that one
  await btn.click(); await wait(150);
  const cr = page.locator(".sl-list .sl-row", { hasText: "Crowd Cheer Set" });
  await cr.hover(); await cr.locator("[data-sl=export]").click(); await wait(250);
  check((await page.textContent(".sl-x .in.sel .v")) === "Crowd Cheer Set" && (await lastSent("exportInfo")).id === "crowd-cheer-set", "row Export opens the dialog on that one");
  await page.keyboard.press("Escape");

  // ── 11. save() with nothing loaded → Save as… opens
  await btn.click(); await wait(100);
  const rf = page.locator(".sl-list .sl-row", { hasText: "Raffle Night" });
  await rf.hover(); await rf.locator("[data-sl=delete]").click(); await rf.locator("[data-sl=delete]").click(); await wait(250);
  await page.keyboard.press("Escape");
  await page.evaluate(() => window.OpenPadSaveLoad.save()); await wait(200);
  check(await page.evaluate(() => window.OpenPadSaveLoad.isOpen() && document.activeElement.matches("[data-sl-saveas]")), "save() with no saved layout opens Save as…");
  await page.keyboard.press("Escape"); await page.keyboard.press("Escape");

  // ── 12. 1280 x 800
  await page.setViewportSize({ width: 1280, height: 800 }); await wait(200);
  await btn.click(); await wait(150);
  await shot("05-layouts-1280");
  check((await overflow()).length === 0, "no overflow · layouts 1280", await overflow());
  const hdr = () => page.evaluate(() => { const t = document.querySelector("header.top"), w = document.querySelector(".sl-wrap"), b = w.getBoundingClientRect(), d = t.querySelector(".djapp").getBoundingClientRect(), p = t.querySelector(".devpick").getBoundingClientRect();
    return { tight: w.classList.contains("tight"), clear: b.left >= p.right && b.right <= d.left, over: Math.round(t.scrollWidth - t.clientWidth) }; });
  let H = await hdr();
  check(H.clear && H.over === 0, "1280: button fits (compact only if the bar is still too full) and never overlaps its neighbours", H);
  console.log("      header overflow at 1280 (2 controllers):", H.over, "px");
  await page.click("[data-sl-tab=mapping]"); await wait(100);
  check((await overflow()).length === 0, "no overflow · mappings 1280", await overflow());
  await page.click(".sl-foot [data-sl=exportdlg]"); await wait(250);
  await page.click("[data-x-what=layout]"); await wait(200);
  await shot("06-export-1280");
  check((await overflow()).length === 0, "no overflow · export 1280", await overflow());
  await page.keyboard.press("Escape");

  check(errs.length === 0, "no page errors", errs);
  await br.close();
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
