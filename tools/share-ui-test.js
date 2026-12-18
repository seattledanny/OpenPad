// Check (piece E, share.js): Import result, Browse community, device confirm, auto-load ask, Untested chip,
// Add-controller badges (wizards.js 5b). Headless. Serves the repo root itself.
// Usage: NODE_PATH=<dir with playwright> node tools/share-ui-test.js [outDir] [port]
const { chromium } = require("playwright");
const { spawn } = require("child_process");
const fs = require("fs"), path = require("path");
const ROOT = path.resolve(__dirname, "..");
const out = process.argv[2] || path.join(ROOT, ".share-shots");
let port = +(process.argv[3] || 0);   // 0 = pick a free one
fs.mkdirSync(out, { recursive: true });
let pass = 0, fail = 0;
const check = (ok, what, extra) => { if (ok) pass++; else fail++; console.log(`${ok ? "PASS" : "FAIL"}  ${what}${ok || extra === undefined ? "" : "  → " + JSON.stringify(extra)}`); };
const EVIL = '<img src=x onerror="window.__xss=1">';

(async () => {
  if (!port) port = await new Promise(r => { const t = require("net").createServer(); t.listen(0, "127.0.0.1", () => { const p = t.address().port; t.close(() => r(p)); }); });
  const srv = spawn("python3", ["-m", "http.server", String(port), "--bind", "127.0.0.1"], { cwd: ROOT, stdio: "ignore" });
  await new Promise(r => setTimeout(r, 700));
  const base = `http://127.0.0.1:${port}`;
  const br = await chromium.launch();
  let page, errs = [];
  const open = async (extra = "", vp = { width: 1440, height: 900 }) => {
    if (page) await page.close();
    page = await br.newPage({ viewport: vp, deviceScaleFactor: 2 });
    page.on("pageerror", e => errs.push(e.message));
    await page.goto(`${base}/ui/index.html?dev&still${extra}`, { waitUntil: "load" });
    await page.waitForTimeout(1000);
    // index.html carries piece E now; an older index.html without it gets the files injected (css, dev fakes, then share.js)
    if (!(await page.evaluate(() => !!window.OpenPadShare))) {
      await page.addStyleTag({ url: `${base}/ui/share.css` });
      await page.addScriptTag({ url: `${base}/ui/dev-share.js` });
      await page.addScriptTag({ url: `${base}/ui/share.js` });
    }
    await page.waitForTimeout(400);
  };
  const sent = cmd => page.evaluate(c => window.__devShare.sent.filter(m => m.cmd === c), cmd);
  const shot = name => page.screenshot({ path: `${out}/${name}.png` });
  const counts = () => page.$$eval(".sh-imp .sumchip b", b => b.map(x => +x.textContent));
  const inDlg = sel => page.evaluate(s => { const r = document.querySelector(s); return !!r && r.contains(document.activeElement); }, sel);
  const trapOK = async (sel, n = 40) => { for (let i = 0; i < n; i++) { await page.keyboard.press(i % 7 === 6 ? "Shift+Tab" : "Tab"); if (!(await inDlg(sel))) return false; } return true; };

  try {
    // ════ 3 · Import result ════
    await open("&mode=load");
    check(await page.evaluate(() => !!window.OpenPadShare && typeof window.OpenPadShare.onEvent === "function"), "OpenPadShare loaded");
    await page.evaluate(() => window.__devShare.importLayout()); await page.waitForTimeout(200);
    check(await page.isVisible(".sh-dlg .sh-imp"), "imported layout → import result dialog");
    check(JSON.stringify(await counts()) === "[13,0,3]", "counters 13 matched / 0 fixed / 3 missing", await counts());
    check(await page.$$eval(".sh-imp tbody tr", r => r.length) === 16, "16 rows");
    check((await page.textContent(".sh-imp .wz-eyebrow")).toLowerCase().includes("raffle-night.openpad · no sounds inside"), "header: file + no sounds inside");
    check(await inDlg(".sh-dlg"), "focus moves into the dialog");
    check(await page.$$eval(".sh-imp .wz-plate.mini .wz-mini", m => m.length === 16 && m.filter(x => x.classList.contains("miss")).length === 3), "mini grid: 16 pads, 3 dashed red");
    // Find… on Winner Sting → fixed by you
    await page.click('.sh-imp tr:has-text("Winner Sting") [data-act=find]'); await page.waitForTimeout(250);
    check((await sent("layoutFindSound")).some(m => m.id === "raffle-night" && m.sound === "winner-sting"), "Find… sends layoutFindSound {id, sound}");
    check(JSON.stringify(await counts()) === "[13,1,2]", "after Find: 13 / 1 / 2 (the mockup)", await counts());
    check(await page.$eval('.sh-imp tr:has-text("Winner Sting")', r => r.classList.contains("fix") && /winner-fanfare\.wav/.test(r.textContent) && /fixed · you picked this/.test(r.textContent) && !!r.querySelector("[data-act=undo]")), "row shows the picked file, 'fixed · you picked this', Undo");
    check(await page.$$eval(".sh-imp .wz-mini.fix", m => m.length === 1), "mini grid: one lime ring");
    await page.evaluate(() => document.activeElement && document.activeElement.blur());
    await shot("3-import-result");
    // filters
    await page.click(".sh-imp [data-act=filter][data-f=miss]"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-imp tbody tr", r => r.length === 2 && r.every(x => x.classList.contains("miss"))), "Missing tab → 2 red rows");
    await page.click(".sh-imp [data-act=filter][data-f=ok]"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-imp tbody tr", r => r.length) === 13, "Matched tab → 13 rows");
    await page.click(".sh-imp [data-act=filter][data-f=all]"); await page.waitForTimeout(100);
    // Leave empty + Undo
    await page.click('.sh-imp tr:has-text("Drum Roll Long") [data-act=empty]'); await page.waitForTimeout(250);
    check((await sent("layoutSetSound")).some(m => m.sound === "drum-roll-long" && m.path === null), "Leave empty → layoutSetSound path null");
    check(JSON.stringify(await counts()) === "[13,2,1]", "left empty counts as fixed by you", await counts());
    await page.click('.sh-imp tr:has-text("Drum Roll Long") [data-act=undo]'); await page.waitForTimeout(250);
    check(JSON.stringify(await counts()) === "[13,1,2]", "Undo puts it back to missing", await counts());
    await page.click('.sh-imp tr:has-text("Winner Sting") [data-act=undo]'); await page.waitForTimeout(250);
    check(JSON.stringify(await counts()) === "[13,0,3]" && (await sent("layoutSetSound")).some(m => m.sound === "winner-sting" && m.path === null), "Undo a fix → layoutSetSound back to the old path (null)", await counts());
    await page.click('.sh-imp tr:has-text("Air Horn 2") [data-act=find]'); await page.waitForTimeout(250);
    await page.click('.sh-imp tr:has-text("Air Horn 2") [data-act=undo]'); await page.waitForTimeout(250);
    check((await sent("layoutSetSound")).some(m => m.sound === "air-horn-2" && m.path === "/Sounds/Drops/air-horn-2.wav"), "Undo a Change… → old path sent");
    // a cancelled Find… (engine sends no path) keeps the row as it was
    await page.evaluate(() => { const s = window.__devBridge.handlers.layoutFindSound; window.__devBridge.handlers.layoutFindSound = m => window.openpad.event({ kind: "layoutSound", id: m.id, sound: m.sound, path: null }); window.__restoreFind = () => { window.__devBridge.handlers.layoutFindSound = s; }; });
    await page.click('.sh-imp tr:has-text("Rimshot") [data-act=find]'); await page.waitForTimeout(200);
    check(await page.$eval('.sh-imp tr:has-text("Rimshot")', r => r.classList.contains("ok")), "a cancelled Find… keeps the matched file");
    await page.evaluate(() => window.__restoreFind());
    // bank chips
    await page.click(".sh-imp [data-act=bank][data-bk='2']"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-imp .wz-mini", m => m.filter(x => !x.classList.contains("none")).length === 4), "bank 2 chip → its 4 pads");
    check(await page.evaluate(() => window.OpenPadApp.bank) === 1, "bank chip in the dialog doesn't switch the app's bank");
    check(await trapOK(".sh-dlg"), "Tab / Shift+Tab stay inside the dialog");
    await page.keyboard.press("Escape"); await page.waitForTimeout(150);
    check(!(await page.$(".sh-dlg")), "Esc closes (= Fix later)");
    await page.evaluate(() => window.__devShare.importLayout()); await page.waitForTimeout(150);
    await page.click(".sh-imp [data-act=load]"); await page.waitForTimeout(150);
    check((await sent("storeLoad")).some(m => m.what === "layout" && m.id === "raffle-night") && !(await page.$(".sh-dlg")), "Load Raffle Night → storeLoad + closes");
    await page.evaluate(() => window.__devShare.importLayout()); await page.waitForTimeout(150);
    await page.click(".sh-imp [data-act=cancelImport]"); await page.waitForTimeout(150);
    check((await sent("storeDelete")).some(m => m.what === "layout" && m.id === "raffle-night"), "Cancel import → storeDelete");
    await page.evaluate(() => window.__devShare.importLayout()); await page.waitForTimeout(150);
    await page.click(".sh-imp [data-act=close][data-fk=later]"); await page.waitForTimeout(150);
    check(!(await page.$(".sh-dlg")), "Fix later closes");
    // mapping / device imports = toast only
    await page.evaluate(() => window.openpad.event({ kind: "imported", ok: true, what: "mapping", id: "m1", name: "Side buttons", sounds: [] })); await page.waitForTimeout(100);
    check(!(await page.$(".sh-dlg")) && /Side buttons/.test(await page.textContent(".toast")), "imported mapping → toast");
    await page.evaluate(() => window.openpad.event({ kind: "imported", ok: true, what: "device", id: "d1", name: "Shared Pad", sounds: [] })); await page.waitForTimeout(100);
    check(/Added Shared Pad as untested/.test(await page.textContent(".toast")), "imported device → 'Added as untested'");

    // ════ 4 · Browse community ════
    await page.evaluate(() => window.OpenPadShare.open("browse")); await page.waitForTimeout(350);
    check((await sent("communityIndex")).length >= 1, "open browse → communityIndex");
    check(await page.$$eval(".sh-br .ccard", c => c.length) === 6, "6 cards");
    check(await page.$eval('.sh-br .ccard:has-text("Raffle Night")', c => /Added/.test(c.textContent) && !c.querySelector("[data-act=add]")), "items in 'added' show ✓ Added");
    check(await page.$$eval(".sh-br .ccard .bdg.untested", b => b.length) === 3 && await page.$$eval(".sh-br .ccard .bdg.verified", b => b.length) === 3, "3 VERIFIED, 3 UNTESTED");
    check(/6 items · list updated today/.test(await page.textContent(".sh-br .wz-count")), "count + updated line");
    check(await inDlg(".sh-dlg") && await page.evaluate(() => document.activeElement.matches("[data-in=q]")), "focus in the search box");
    await page.evaluate(() => document.activeElement.blur());
    await page.hover('.sh-br .ccard:has-text("Party Starter")');
    await shot("4-browse-community");
    await page.fill("[data-in=q]", "nano"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-br .ccard h4", h => h.map(x => x.textContent).sort().join("|")) === "Crowd Cheer Pack|Korg nanoPAD2", "search 'nano' → 2 cards");
    check(await page.evaluate(() => document.activeElement.matches("[data-in=q]")), "search box keeps focus while typing");
    await page.fill("[data-in=q]", "pad-crew"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-br .ccard", c => c.length) === 1, "search by author");
    await page.fill("[data-in=q]", "hype"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-br .ccard", c => c.length) === 1, "search by tag");
    await page.fill("[data-in=q]", ""); await page.waitForTimeout(100);
    await page.click(".sh-br [data-act=kind][data-kd=device]"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-br .ccard", c => c.length) === 2, "Devices filter → 2");
    await page.click(".sh-br [data-act=kind][data-kd=all]");
    await page.click('.sh-br [data-act=dev][data-dv="Midi Fighter 3D"]'); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-br .ccard", c => c.length) === 3, "device chip Midi Fighter 3D → 3");
    await page.click('.sh-br [data-act=dev][data-dv="all"]');
    await page.click(".sh-br [data-act=verified]"); await page.waitForTimeout(100);
    check(await page.$$eval(".sh-br .ccard", c => c.length) === 3 && await page.$eval(".sh-br .tgl", t => t.getAttribute("aria-checked") === "true"), "Verified only → 3");
    await page.click(".sh-br [data-act=verified]"); await page.waitForTimeout(100);
    // add a layout → its import result on top, closing it goes back to the list
    await page.click('.sh-br .ccard:has-text("Party Starter") [data-act=add]'); await page.waitForTimeout(300);
    check((await sent("communityAdd")).some(m => m.id === "layouts/party-starter"), "+ Add → communityAdd {id}");
    check(await page.isVisible(".sh-dlg .sh-imp"), "added layout → import result");
    await page.click(".sh-imp [data-act=close][data-fk=later]"); await page.waitForTimeout(150);
    check(await page.isVisible(".sh-dlg .sh-br") && await page.$eval('.sh-br .ccard:has-text("Party Starter")', c => /Added/.test(c.textContent)), "back to the list, Party Starter ✓ Added");
    // add a device → confirm first
    await page.click('.sh-br .ccard:has-text("Akai MPD218") [data-act=add]'); await page.waitForTimeout(250);
    check(await page.isVisible(".sh-cf .sh-cf-card") && /This device file is from someone else and untested\. Add it\?/.test(await page.textContent(".sh-cf")), "device → 'This device file is from someone else and untested. Add it?'");
    check(await inDlg(".sh-cf") && await trapOK(".sh-cf", 8), "confirm traps focus");
    await shot("device-confirm");
    await page.click(".sh-cf [data-act=cfAdd]"); await page.waitForTimeout(250);
    check((await sent("communityAdd")).some(m => m.id === "devices/akai-mpd218" && m.confirmed === true), "Add it → communityAdd {id, confirmed:true}");
    check(/Added Akai MPD218 as untested/.test(await page.textContent(".toast")) && await page.$eval('.sh-br .ccard:has-text("Akai MPD218")', c => /Added/.test(c.textContent)), "device added as untested, card ✓ Added");
    // offline
    await page.evaluate(() => window.__devShare.community({ offline: true })); await page.waitForTimeout(100);
    check(/Couldn't reach GitHub · showing the list that came with OpenPad/.test(await page.textContent(".sh-br .wz-head")), "offline line");
    // Share yours → Save/Load export
    await page.evaluate(() => { window.OpenPadSaveLoad = { open: w => { window.__slOpen = w; } }; });
    await page.click(".sh-br [data-act=shareYours]"); await page.waitForTimeout(100);
    check(await page.evaluate(() => window.__slOpen) === "export" && !(await page.$(".sh-dlg")), "Share to community… → OpenPadSaveLoad.open('export')");
    await page.evaluate(() => window.OpenPadShare.open("browse")); await page.waitForTimeout(300);
    await page.keyboard.press("Escape"); await page.waitForTimeout(100);
    check(!(await page.$(".sh-dlg")), "Esc closes browse");
    await page.evaluate(() => window.OpenPadShare.open("browse")); await page.waitForTimeout(300);
    await page.click(".sh-br .wz-foot [data-act=close]"); await page.waitForTimeout(100);
    check(!(await page.$(".sh-dlg")), "Done closes browse");

    // ════ device file confirm (from a file) ════
    await page.evaluate(() => window.__devShare.importConfirm("Shared Pad", "file")); await page.waitForTimeout(150);
    await page.click(".sh-cf [data-act=cfCancel]"); await page.waitForTimeout(150);
    check(!(await page.$(".sh-cf")) && (await sent("importFile")).length === 0, "Cancel → nothing sent");
    await page.evaluate(() => window.__devShare.importConfirm("Shared Pad", "file")); await page.waitForTimeout(150);
    await page.keyboard.press("Escape"); await page.waitForTimeout(100);
    check(!(await page.$(".sh-cf")) && (await sent("importFile")).length === 0, "Esc cancels the confirm");
    await page.evaluate(() => window.__devShare.importConfirm("Shared Pad", "file")); await page.waitForTimeout(150);
    await page.click(".sh-cf [data-act=cfAdd]"); await page.waitForTimeout(200);
    check((await sent("importFile")).some(m => m.path === "/tmp/akai-mpd218.openpad" && m.confirmed === true), "Add it → importFile {path, confirmed:true}");

    // ════ auto-load ask ════
    await page.evaluate(() => window.__devShare.askMapping()); await page.waitForTimeout(150);
    const askT = await page.textContent(".sh-ask");
    check(/Load MF3D party sides\?/.test(askT) && /You have unsaved changes\./.test(askT), "askMapping → 'Load <name>? You have unsaved changes.'");
    check(await page.$eval(".sh-ask", a => a.getAttribute("aria-modal") !== "true") && !(await page.$(".sh-ask ~ .wz, .wz.sh-dlg")), "ask card is not a blocking modal");
    await shot("ask-mapping");
    await page.click(".sh-ask [data-act=askLoad]"); await page.waitForTimeout(150);
    check((await sent("storeLoad")).some(m => m.what === "mapping" && m.id === "my-mf3d-party" && m.device === "mf3d") && !(await page.$(".sh-ask")), "Load → storeLoad {what:mapping, id, device}");
    const nLoad = (await sent("storeLoad")).length;
    await page.evaluate(() => window.__devShare.askMapping()); await page.waitForTimeout(150);
    await page.click(".sh-ask [data-act=askKeep]"); await page.waitForTimeout(150);
    check((await sent("storeLoad")).length === nLoad && !(await page.$(".sh-ask")), "Keep mine → nothing sent");

    // ════ escaping: names from strangers render as text ════
    await page.evaluate(E => {
      const ev = window.openpad.event;
      ev({ kind: "imported", ok: true, what: "layout", id: "evil", name: E, file: E, hasSounds: false, banks: [{ name: E, color: E }], warnings: [E],
        sounds: [{ sound: E, name: E, info: { type: E, tags: [E], dur: 1 }, pads: [[1, 0]], bankColor: E, path: "/x/" + E, how: E }] });
    }, EVIL); await page.waitForTimeout(200);
    check(await page.$$eval(".sh-dlg img", i => i.length) === 0 && (await page.textContent(".sh-imp h2")) === EVIL, "import: evil name shows as text");
    await page.keyboard.press("Escape");
    await page.evaluate(E => window.__devShare.community({ items: [{ kind: "layout", id: E, name: E, author: E, deviceName: E, note: E, colors: [E], verified: false }], added: [] }), EVIL);
    await page.evaluate(() => window.OpenPadShare.open("browse")); await page.waitForTimeout(300);
    await page.evaluate(E => window.__devShare.community({ items: [{ kind: "layout", id: E, name: E, author: E, deviceName: E, note: E, colors: [E], verified: false }], added: [] }), EVIL); await page.waitForTimeout(150);
    check(await page.$$eval(".sh-dlg img", i => i.length) === 0 && (await page.textContent(".sh-br .ccard h4")) === EVIL, "browse: evil card shows as text");
    await page.keyboard.press("Escape");
    await page.evaluate(E => { window.__devShare.importConfirm(E, "file"); window.__devShare.askMapping(E); }, EVIL); await page.waitForTimeout(150);
    check(await page.$$eval(".sh-cf img, .sh-ask img", i => i.length) === 0 && (await page.textContent(".sh-cf h2")) === EVIL, "confirm + ask: evil names as text");
    await page.keyboard.press("Escape"); await page.click(".sh-ask [data-act=askKeep]");
    check(await page.evaluate(() => window.__xss) === undefined, "no injected script ran");

    // ════ 5a · Untested chip ════
    check(!(await page.$(".sh-ut")), "verified device → no chip");
    await page.click("[data-mode-btn=perform]"); await page.waitForTimeout(200);
    await page.evaluate(() => window.__devBridge.handlers.device({ device: "tempopad" })); await page.waitForTimeout(300);
    check(await page.isVisible("header.top .sh-ut .sh-utchip") && /UNTESTED/i.test(await page.textContent(".sh-ut")), "untested device → chip with UNTESTED");
    check(await page.evaluate(() => { const u = document.querySelector(".sh-ut"); return u.parentElement.classList.contains("devpick") && u.previousElementSibling.matches("[data-devs]") && getComputedStyle(document.querySelector(".devs .dev.on.ut") || document.body).display !== "inline-flex"; }), "chip sits in the device picker after the device buttons, replacing the viewed device's plain button");
    await page.click(".sh-utchip"); await page.waitForTimeout(150);
    check(await page.isVisible(".sh-ut .ut-pop") && await page.$$eval(".ut-pop .ut-src", s => s.length) === 2 && await page.isVisible(".ut-pop [data-act=utCheck]") && !(await page.$(".ut-pop [data-act=utVerify]")), "popover: sources, Check it now, no Works button yet");
    await page.evaluate(() => document.activeElement.blur());
    await shot("5a-untested-chip");
    await page.click(".ut-pop .ut-src >> nth=0"); await page.waitForTimeout(100);
    check((await sent("openUrl")).some(m => m.url === "https://example.com/charts/tempopad-midi-chart.pdf"), "Source → openUrl (https)");
    await page.keyboard.press("Escape"); await page.waitForTimeout(100);
    check(!(await page.$(".ut-pop")), "Esc closes the popover");
    await page.click(".sh-utchip"); await page.waitForTimeout(100);
    await page.click(".ut-pop [data-act=utCheck]"); await page.waitForTimeout(150);
    check((await sent("deviceCheck")).some(m => m.device === "tempopad"), "Check it now → deviceCheck {device}");
    await page.click(".sh-utchip"); await page.waitForTimeout(100);
    check(await page.isVisible(".ut-pop [data-act=utVerify]"), "after the check: Works on my device");
    await shot("5a-untested-chip-checked");
    await page.mouse.click(1200, 700); await page.waitForTimeout(100);
    check(!(await page.$(".ut-pop")), "click outside closes the popover");
    await page.click(".sh-utchip"); await page.click(".ut-pop [data-act=utVerify]"); await page.waitForTimeout(300);
    check((await sent("deviceVerify")).some(m => m.device === "tempopad") && !(await page.$(".sh-ut")), "Works on my device → deviceVerify, chip goes away");

    // ════ 5b · Add-controller badges (wizards.js) ════
    await page.click("[data-mode-btn=load]"); await page.waitForTimeout(150);
    await page.evaluate(() => window.OpenPadWizards.openAdd()); await page.waitForTimeout(900);
    const secs = await page.$$eval(".wz-add .pick-sec", s => s.map(x => x.textContent.replace(/\s+/g, " ")));
    check(/Plugged in now/.test(secs[0] || "") && /Akai MPD218/.test(secs[0]) && /Midi Fighter 3D/.test(secs[0]), "Plugged in now: Akai MPD218 + Midi Fighter 3D", secs);
    check(/Korg nanoPAD2/.test(secs[1] || "") && /Something else/.test(secs[1]), "Built in · not plugged in: Korg + Something else", secs);
    check(await page.$eval('.wz-add .wz-src:has-text("Akai MPD218")', b => !!b.querySelector(".bdg.untested")) && await page.$eval('.wz-add .wz-src:has-text("Midi Fighter 3D")', b => !!b.querySelector(".bdg.verified")), "VERIFIED / UNTESTED badges per profile");
    check(/What the badges mean/.test(await page.textContent(".wz-add .badge-key")), "'What the badges mean' card");
    check(await page.isVisible(".wz-add .wz-msg.bad"), "2 controllers already: says remove one first");
    await page.click('.wz-add .wz-src:has-text("Akai MPD218")'); await page.waitForTimeout(100);
    check(/Next ▸ Check it/.test(await page.textContent(".wz-add .wz-foot")), "untested pick → 'Next ▸ Check it'");
    await page.click('.wz-add .wz-src:has-text("Midi Fighter 3D")'); await page.waitForTimeout(100);
    check(/Add controller/.test(await page.textContent(".wz-add .wz-foot .primary")), "verified pick → 'Add controller'");
    await page.click(".wz-add [data-act=learnNew]"); await page.waitForTimeout(300);
    check(await page.isVisible(".wz.wz-learn") && /Which controller\?/.test(await page.textContent(".wz-learn h2")), "Something else → the Learn wizard (unchanged)");
    await page.keyboard.press("Escape"); await page.waitForTimeout(150);
    check(!(await page.$("#wizard")), "Esc closes the wizard");

    // add flow with one controller: untested → addDevice then deviceCheck
    await open("&mode=load&onedev");
    await page.evaluate(() => window.OpenPadWizards.openAdd()); await page.waitForTimeout(900);
    await page.click('.wz-add .wz-src:has-text("Akai MPD218")'); await page.waitForTimeout(100);
    await shot("5b-untested-picker");
    await page.click('.wz-add .wz-src:has-text("Synido TempoPAD")'); await page.waitForTimeout(100);
    await page.click(".wz-add [data-act=addGo]"); await page.waitForTimeout(900);
    check((await sent("addDevice")).some(m => m.profile === "synido-tempopad") && (await sent("deviceCheck")).some(m => m.device === "tempopad") && !(await page.$("#wizard")), "Next ▸ Check it → addDevice, then deviceCheck on the new device");
    check(await page.isVisible(".sh-ut .sh-utchip"), "the new untested controller shows its chip");

    // ════ layout at 1440x900 and 1280x800 ════
    for (const vp of [{ width: 1440, height: 900 }, { width: 1280, height: 800 }]) {
      await open("&mode=load", vp);
      const fits = async sel => page.$eval(sel, (c, v) => { const r = c.getBoundingClientRect(); const f = c.querySelector(".wz-foot").getBoundingClientRect();
        return r.left >= 0 && r.right <= v.width && f.bottom <= v.height && c.scrollWidth <= c.clientWidth + 1; }, vp);
      await page.evaluate(() => window.__devShare.importLayout()); await page.waitForTimeout(250);
      await page.click('.sh-imp tr:has-text("Winner Sting") [data-act=find]'); await page.waitForTimeout(250);
      await page.evaluate(() => document.activeElement.blur());
      check(await fits(".sh-dlg .wz-card"), `import fits ${vp.width}x${vp.height}`);
      check(await page.$eval(".sh-imp .sh-tblw", t => t.scrollWidth <= t.clientWidth + 1), `import table: no sideways scroll at ${vp.width}`);
      await shot(`import-${vp.width}x${vp.height}`);
      await page.keyboard.press("Escape");
      await page.evaluate(() => window.OpenPadShare.open("browse")); await page.waitForTimeout(350);
      await page.evaluate(() => document.activeElement.blur());
      check(await fits(".sh-dlg .wz-card"), `browse fits ${vp.width}x${vp.height}`);
      check(await page.$eval(".sh-br .br-filters", f => { const k = [...f.children].map(c => Math.round(c.getBoundingClientRect().top)); return Math.max(...k) - Math.min(...k) < 10; }), `browse filters on one line at ${vp.width}`);
      await shot(`browse-${vp.width}x${vp.height}`);
      await page.keyboard.press("Escape");
      await page.evaluate(() => window.__devBridge.handlers.device({ device: "tempopad" })); await page.waitForTimeout(300);
      await page.click(".sh-utchip"); await page.waitForTimeout(100);
      check(await page.$eval(".ut-pop", (p, v) => { const r = p.getBoundingClientRect(); return r.left >= 0 && r.right <= v.width && r.bottom <= v.height; }, vp), `popover fits ${vp.width}`);
      const hdr = await page.$eval("header.top", h => ({ over: h.scrollWidth - h.clientWidth, compact: document.querySelector(".sh-ut").classList.contains("compact") }));
      check(hdr.over <= 1 || hdr.compact, `chip goes compact when the top bar is full (${vp.width})`, hdr);
      console.log(`INFO  top bar at ${vp.width}: ${hdr.over > 1 ? hdr.over + " px too wide (it was already too wide before piece E at 1280)" : "fits"}${hdr.compact ? " · chip compact" : ""}`);
      await shot(`chip-${vp.width}x${vp.height}`);
      await page.keyboard.press("Escape");
      await page.evaluate(() => window.OpenPadWizards.openAdd()); await page.waitForTimeout(800);
      check(await fits(".wz-add .wz-card"), `add controller fits ${vp.width}x${vp.height}`);
      await shot(`add-${vp.width}x${vp.height}`);
    }
  } catch (e) { check(false, "test crashed: " + (e && e.message)); }

  check(errs.length === 0, "no page errors", errs);
  await br.close(); srv.kill();
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
})();
