// OpenPad app v0.3 · page side. Swift owns all state; this page only draws and asks.
// Talks to the native side over the openpad bridge: inbox, wizard hooks, main UI, bank order.
// Native → page: mf3d.update(state) (structure), mf3d.live(live) (~15 Hz: rings, badges, clock, meters, playhead only),
//                mf3d.library(lib), mf3d.event(ev), mf3d.padAt(x,y), mf3d.dropTarget(x,y), mf3d.dropHover(x,y,name,count).
// Page → native: webkit.messageHandlers.openpad.postMessage({cmd, ...}).
// The page shows ONE device at a time (state.device); config.banks/sides/controller and live "b-i" keys are that device's.
// URL options (screenshots): ?still &pad=0 &side=left-1 &view=angle &drawer=midi|mixer &drag[=pad] &libtab=inbox &devmenu
//                            (?dev = fake native, dev-bridge.js)
(() => {
"use strict";
const Q = new URLSearchParams(location.search);
const STILL = Q.has("still");
const html = document.documentElement;
if (STILL) html.classList.add("still");
if (!Q.has("dev")) html.classList.add("native");

const LED = ["off","red","orange","amber","gold","lime","green","cyan","blue","purple","pink","white"];
const TYPES = [["sound","Sound"],["dj","DJ app"],["lights","Lights"],["key","Shortcut"]];
const APP_NAME = { serato: "Serato DJ Pro", djay: "djay Pro" };
const DEFAULT_NOTES = [39,38,37,36, 43,42,41,40, 47,46,45,44, 51,50,49,48];
// Shown when native doesn't send state.profiles (older native builds): profiles you can "Add controller" from.
const FALLBACK_PROFILES = [{ id: "mf3d", name: "Midi Fighter 3D" }, { id: "synido-tempopad", name: "Synido TempoPAD" }];
const SRC_WORD = { name: "name", audio: "audio", user: "you" };
const LIVE_S = new Set(["play","loop","queued","stopping","on"]);
const STATE_WORD = { empty: "Empty", loaded: "Loaded", play: "Playing", loop: "Looping", queued: "Queued", stopping: "Stopping", on: "On in app" };
const KIND_WORD = { sound: "our sound", loop: "loop", stem: "stem" };

const ICON = {
  play: '<path d="M6 3l14 9-14 9V3z"/>',
  stopf: '<rect x="6" y="6" width="12" height="12" rx="1.5"/>',
  file: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><path d="M14 2v6h6"/><circle cx="10" cy="16" r="2"/><path d="M12 16v-5l3 1"/>',
  bulb: '<path d="M9 18h6M10 22h4"/><path d="M12 2a7 7 0 0 0-4 12.7V17h8v-2.3A7 7 0 0 0 12 2z"/>',
  key:  '<path d="M18 3a3 3 0 0 0-3 3v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 0 0 0-6z"/>',
  wave: '<path d="M2 12h2M6 8v8M10 4v16M14 7v10M18 10v4M22 12h0"/>',
  dj:   '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="2.5"/><path d="M12 3v3"/>',
  stop: '<rect x="5" y="5" width="14" height="14" rx="2"/>',
  search:'<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
  folder:'<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  split:'<path d="M4 6h16M4 12h16M4 18h16"/>',
  rescan:'<path d="M21 12a9 9 0 1 1-2.64-6.36"/><path d="M21 4v5h-5"/>',
  inbox:'<path d="M22 12h-6l-2 3h-4l-2-3H2"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/>',
  sliders:'<path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"/>',
  more: '<circle cx="5" cy="12" r="1.6"/><circle cx="12" cy="12" r="1.6"/><circle cx="19" cy="12" r="1.6"/>',
  chev: '<path d="m6 9 6 6 6-6"/>',
  warn: '<path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"/><path d="M12 9v4M12 17h.01"/>',
};
const KIND_IC = { sound: "wave", dj: "dj", lights: "bulb", key: "key", stop: "stop" };
const ic = (k, fill) => `<svg viewBox="0 0 24 24" fill="${fill ? "currentColor" : "none"}" stroke="${fill ? "none" : "currentColor"}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${ICON[k]}</svg>`;
const led = c => `var(--led-${LED.includes(c) ? c : "off"})`;
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const $ = s => document.querySelector(s);
const $$ = s => document.querySelectorAll(s);
const clamp01 = v => Math.max(0, Math.min(1, +v || 0));
const fmtDur = s => { if (s == null || !isFinite(s)) return "—"; if (s < 60) return `${(+s).toFixed(1)} s`; const r = Math.round(s); return `${Math.floor(r / 60)}:${String(r % 60).padStart(2, "0")}`; };
const baseName = f => String(f || "").split("/").pop();
const dB = v => { v = +v || 0; if (v >= 100) return "+0.0 dB"; if (v <= 0) return "−∞ dB"; return `${(20 * Math.log10(v / 100)).toFixed(1).replace("-", "−")} dB`; };
function setText(el, v) { if (el && el.textContent !== v) el.textContent = v; }
function setHTML(el, v) { if (el && el._h !== v) { el._h = v; el.innerHTML = v; } }
function setVar(el, k, v) { if (el && el["_" + k] !== v) { el["_" + k] = v; el.style.setProperty(k, v); } }

function post(msg) {
  try { window.webkit.messageHandlers.openpad.postMessage(msg); }
  catch (e) {
    console.error("openpad: could not send", msg && msg.cmd, e);
    if (!post.warned) { post.warned = true; setTimeout(() => toast("Can't reach the app · quit and reopen it", 4000), 0); }
  }
}

// ─── State ───
let S = null;                       // last state from native (update)
let L = null;                       // last live frame (live)
let LIB = null;                     // last library (library)
let rescanning = null;   // timer while a rescan is out
let bank = 1;
let sel = Q.has("side") ? null : +(Q.get("pad") || 0);
let side = Q.get("side");
let mode = "load";                  // "perform" | "load" | "lights" (v0.9)
let drawer = "mixer";               // "midi" | "mixer" (v0.3: Load opens on the Bank mixer)
let panelKey = "";
let T = { bank: 1, sel: 0, side: null };   // the pad/side the panel was drawn for (edits go here)
let bankClick = 0, modeClick = 0, lastUiMode = null;
let busy = 0;                       // >0 while a slider/fader drag runs → structure redraws wait
let libQ = "", libTab = Q.get("libtab") === "inbox" ? "Inbox" : "All", libView = [], preview = null;
let ibSort = { k: "name", dir: 1 }, ibView = [];
let devShown = null, rigKey = "", devMenuOpen = Q.has("devmenu"), rmArm = null, clearArm = false;
let pdrag = null, padDragDone = false;   // pad → pad drag (Load)
const WZ = () => window.OpenPadWizards || null;
const SY = () => window.OpenPadSync || null;   // v0.4 sync.js: clock chip text, Sync popover, Now track block, ring mirror
const PH = () => window.OpenPadPhrase || null;   // v0.6 phrase.js: phrase strip, pad phrase pill, ring mirror
const wzOpen = () => { try { return !!(WZ() && WZ().isOpen()); } catch (_) { return false; } };

const cfg = () => S.config;
const notes = () => (cfg().controller && cfg().controller.notes) || DEFAULT_NOTES;
// ─── Devices (v0.3 §3). Old native without devices[] = one MF3D built from status.controller. ───
function legacyDev() {
  const c = (S && S.status && S.status.controller) || {};
  return { id: "mf3d", name: "Midi Fighter 3D", profile: "mf3d", connected: !!c.connected, port: c.name || "", grid: { rows: 4, cols: 4 },
    view: "mf3d", led: "mf3d", ring: true, banks: (cfg().banks || []).length || 4, bankMode: "noteOffset", sides: [], learned: true,
    barOrder: ((cfg().controller || {}).bankBars || [3, 2, 1, 0]).map(n => +n + 1) };   // v0.2 native: bars read as before
}
const devs = () => (S && Array.isArray(S.devices) && S.devices.length) ? S.devices : [legacyDev()];
const DEV = () => devs().find(d => d.id === S.device) || devs()[0];
const isGrid = () => DEV().view === "grid";
const gridRC = () => { const g = DEV().grid || {}; return { rows: Math.max(1, Math.min(8, +g.rows || 4)), cols: Math.max(1, Math.min(8, +g.cols || 4)) }; };
const NP = () => isGrid() ? gridRC().rows * gridRC().cols : 16;
const COLS = () => isGrid() ? gridRC().cols : 4;
const outBase = () => { const d = DEV(); return typeof d.outBase === "number" && isFinite(d.outBase) ? d.outBase : Math.max(0, devs().indexOf(d)) * 3; };
const ch16 = n => Math.max(1, Math.min(16, n));   // §2: device 0 = 0, next = 3
const isMf3d = () => DEV().view !== "grid" && (DEV().profile || "mf3d") === "mf3d";
const banks = () => cfg().banks || [];
const B = () => banks()[bank - 1] || { name: "", color: "off", pads: [] };
const padOf = (b, i) => ((banks()[b - 1] || {}).pads || [])[i] || { type: "empty", name: "Empty", color: "off", anim: "Solid" };
// "OpenPad Out" note (§2): MF3D = the pad's hw note by APP bank (v0.2 formula); other devices 36 + 16*(bank-1) + slot.
const noteOf = (i, b = bank) => isMf3d() ? (Number(notes()[i]) || 0) + 16 * (b - 1) : 36 + 16 * (b - 1) + i;
const midiOut = () => { const m = cfg().midiOut || {}, o = outBase(); return { portName: m.portName || "OpenPad Out", djChannel: ch16((Number(m.djChannel) || 1) + o), lightsChannel: ch16((Number(m.lightsChannel) || 2) + o), sideChannel: ch16((Number(m.sideChannel) || 3) + o) }; };
const portName = () => (S.status && S.status.midiOut) || midiOut().portName || "OpenPad Out";
const djApp = () => cfg().djApp === "djay" ? "djay" : "serato";
const st = () => S.status || {};
const sideNote = k => { const n = Number(((cfg().controller || {}).sideNotes || {})[k]); return isFinite(n) ? n : null; };
// §7: app bank number on each bar, left → right (from devices[].barOrder). No barOrder = 1, 2, 3, … (no flip).
const barOrder = () => { const o = DEV().barOrder, n = banks().length || 4, all = Array.from({ length: n }, (_, k) => k + 1);
  const v = Array.isArray(o) ? o.map(Number) : [];
  return v.length === n && all.every(b => v.includes(b)) ? v : all; };   // not a full 1..n order = plain 1..n (every bank reachable)
const chokeOf = p => p.choke || (p.type === "lights" ? "Looks" : "None");   // BRIDGE: lights default "Looks"
const KNOWN_TYPES = new Set(["sound","dj","lights","key","stop","empty"]);
const typeOf = p => KNOWN_TYPES.has(p && p.type) ? p.type : "empty";
const typing = () => { const a = document.activeElement; return !!a && a.matches && a.matches("input, select, textarea, [contenteditable]"); };

// Live pad map. Before the first live() frame, fall back to v0.1 status.playing/queued.
function livePads() {
  if (L) return L.pads || {};
  const m = {}, s = S ? st() : {};
  (s.playing || []).forEach(k => { m[k] = { s: "play" }; });
  (s.queued || []).forEach(k => { m[k] = { s: "queued" }; });
  return m;
}
function stateOf(b, i) {
  const p = padOf(b, i);
  if (p.type === "empty") return { s: "empty" };
  const x = livePads()[`${b}-${i}`];
  return x && x.s && x.s !== "empty" ? x : { s: "loaded" };
}
const phQ = () => PH() ? PH().q(L) : 4;
const phBars = () => { const b = +((cfg().phrase || {}).bars); return b === 4 || b === 16 ? b : 8; };   // config.phrase.bars (global N)
const linkNow = () => Object.assign({}, S ? st().link : {}, L && L.link);

// ─── Build the controller (again only when the shown device's look changes) ───
// Every pad: white cap + LED ring (.glow = the ring; caps never light, §6) + progress arc + bar counter (.bc).
const rig = $(".rig");
let PADS = [];
const padHTML = i => `<button class="pad st-loaded" data-i="${i}"><span class="ring"></span><span class="glow"></span><span class="cap"></span>
      <svg class="prog" viewBox="0 0 100 100"><circle class="trk" cx="50" cy="50" r="47" pathLength="100"/><circle class="arc" cx="50" cy="50" r="47" pathLength="100" stroke-dasharray="0 100"/></svg>
      <span class="kind"></span><span class="badge"></span><span class="bc"><b></b><i></i><i></i><i></i><i></i></span><span class="qph"></span><span class="name"></span></button>`;
function buildRig() {
  const d = DEV(), grid = isGrid(), { rows, cols } = gridRC(), nb = banks().length || 4;
  const sides = Array.isArray(d.sides) ? d.sides : [];
  const key = JSON.stringify([d.id, grid, rows, cols, nb, d.bankMode, sides.map(x => x.key), d.name, d.learned]);
  if (key === rigKey) return false;
  rigKey = key;
  rig.classList.toggle("grid", grid);
  if (!grid) {
    rig.innerHTML = `
  <div class="body">
    <div class="pads">${DEFAULT_NOTES.map((_, i) => padHTML(i)).join("")}</div>
    <div class="bars">${[0,1,2,3].map(pos => `<button class="bar" data-pos="${pos}"><span></span></button>`).join("")}</div>
    <div class="face front"></div><div class="face right"></div>
  </div>
  ${["left","right"].map(s => `<div class="sides ${s}">${[0,1,2].map(k => `<button class="side" data-s="${s}-${k}"><span></span></button>`).join("")}</div>`).join("")}`;
  } else {
    // Generic grid (e.g. TempoPAD) until a custom drawing exists: same pads, rows x cols, bank buttons on screen when the app picks the bank.
    const n = rows * cols, ps = cols <= 4 ? 92 : cols <= 6 ? 74 : 60;
    rig.innerHTML = `
  <div class="gbody" style="--cols:${cols};--ps:${ps}px">
    <div class="ghead"><b>${esc(d.name || "Controller")}</b><span>${rows} x ${cols}${d.learned === false ? " · placeholder · run Learn controller to map the real pads" : ""}</span></div>
    <div class="pads">${Array.from({ length: n }, (_, i) => padHTML(i)).join("")}</div>
    ${d.bankMode === "app" && nb > 1 ? `<div class="gbanks"><span class="eyebrow">Bank</span>${Array.from({ length: nb }, (_, k) => `<button class="bar gbank" data-pos="${k}"><span></span><em></em></button>`).join("")}</div>` : ""}
    ${sides.length ? `<div class="gsides">${sides.map(x => `<button class="side" data-s="${esc(x.key)}"><span></span></button>`).join("")}</div>` : ""}
  </div>`;
  }
  PADS = [...rig.querySelectorAll(".pad")].map(el => ({ el, arc: el.querySelector(".arc"), badge: el.querySelector(".badge"), bc: el.querySelector(".bc"),
    bcN: el.querySelector(".bc b"), dots: [...el.querySelectorAll(".bc i")], kind: el.querySelector(".kind"), name: el.querySelector(".name"), k: "", s: "loaded" }));
  return true;
}

// ─── Render (structure; on update) ───
function render() {
  if (!S) return;
  if (buildRig()) { $(".mixer")._k = ""; if (pdrag) endPadDrag(null); markTarget(null); }
  renderMode();
  renderTop();
  renderStage();
  renderPanel();
  renderFoot();
  renderMixer();
  applyLive();
}

function renderMode() {
  document.body.dataset.mode = mode;
  document.body.dataset.drawer = drawer;
  $$("[data-mode-btn]").forEach(b => b.classList.toggle("on", b.dataset.modeBtn === mode));
  if (renderMode.lx !== mode) { renderMode.lx = mode; try { const X = window.OpenPadLights; if (X && X.onMode) X.onMode(mode); } catch (e) { console.error("openpad: lights.onMode", e); } }
  $$("[data-drawer-btn]").forEach(b => b.classList.toggle("on", b.dataset.drawerBtn === drawer));
}

function renderTop() {
  // Device picker: one button per controller (name + connected dot). Click = `device`.
  const list = devs(), curId = DEV().id;
  setHTML($("[data-devs]"), list.map(d => `<button class="dev ${d.id === curId ? "on" : ""}${d.verified === false ? " ut" : ""}" data-dev="${esc(d.id)}"
      title="${esc(d.name)}${d.connected ? ` · connected${d.port ? " (" + esc(d.port) + ")" : ""}` : " · not connected"}${d.id === curId ? "" : " · click to show it"}">
      <span class="dot ${d.connected ? "live" : "amber"}"></span><strong>${esc(shortName(d))}</strong>${d.connected ? "" : `<span class="mono">not connected</span>`}</button>`).join(""));
  renderDevMenu();
  $$("[data-djapp] button").forEach(b => b.classList.toggle("on", b.dataset.app === djApp()));
  setText($(".tag.ver"), S.version || "");
}
const shortName = d => String(d.name || d.id).replace(/^Synido\s+/i, "");
const profiles = () => Array.isArray(S.profiles) && S.profiles.length ? S.profiles : FALLBACK_PROFILES;

// Device menu (next to the picker): Color check · LED test · Learn controller… · Add controller · Remove.
function renderDevMenu() {
  const M = $(".devmenu"), btn = $("[data-devmenu-btn]");
  btn.classList.toggle("on", devMenuOpen);
  M.hidden = !devMenuOpen;
  if (!devMenuOpen) { rmArm = null; return; }
  const d = DEV(), lit = d.led === "mf3d" || d.led === "noteVelocity", full = devs().length >= 2;
  const item = (act, label, sub, dis, extra = "") => `<button class="dm-item" data-dm="${act}" ${extra} ${dis ? "disabled" : ""}><b>${label}</b><span>${sub}</span></button>`;
  setHTML(M, `
    <div class="dm-head"><span class="eyebrow">${esc(d.name)}</span><span class="mono">${d.connected ? esc(d.port || "connected") : "not connected"}</span></div>
    ${item("color", "Color check", lit ? "Match the app's colours to what the rings really show" : "This controller can't be lit by the computer", !lit)}
    ${item("ledtest", "LED test", d.led === "none" ? "No LEDs the computer can light" : "8 s colour sweep on every ring", d.led === "none")}
    ${item("learn", "Learn controller…", "Press its pads, we write the profile")}
    <div class="dm-sep"></div>
    <div class="dm-sub"><span class="eyebrow">Add controller${full ? " · up to 2 at once" : ""}</span>
      ${WZ() && WZ().openAdd ? item("addpick", "+ Add controller…", "Pick it from the list, verified or untested", full)
        : profiles().map(p => `<button class="dm-item sm" data-dm="add" data-profile="${esc(p.id)}" ${full ? "disabled" : ""}><b>+ ${esc(p.name || p.id)}</b></button>`).join("")}</div>
    ${devs().length > 1 ? `<div class="dm-sep"></div>${item("remove", rmArm === d.id ? `Click again to remove ${esc(shortName(d))}` : `Remove ${esc(shortName(d))}`, "Its banks go with it", false, `data-danger${rmArm === d.id ? " data-armed" : ""}`)}` : ""}`);
}
function devMenu(open) { devMenuOpen = open; renderDevMenu(); }
function devMenuAct(el) {
  const d = DEV(), w = WZ();
  switch (el.dataset.dm) {
    case "color": devMenu(false); try { if (w) w.openColorCheck(d.id); else toast("Color check isn't loaded"); } catch (e) { showError(e && e.message || e); } break;
    case "ledtest": devMenu(false); post({ cmd: "ledTest", device: d.id }); toast(`LED test · colour sweep on ${shortName(d)}`); break;
    case "learn": devMenu(false); try { if (w) w.openLearn(); else toast("Learn isn't loaded"); } catch (e) { showError(e && e.message || e); } break;
    case "add": devMenu(false); post({ cmd: "addDevice", profile: el.dataset.profile }); break;
    case "addpick": devMenu(false); try { if (w && w.openAdd) w.openAdd(); else toast("Add controller isn't loaded"); } catch (e) { showError(e && e.message || e); } break;   // v0.8: Add controller with Verified / Untested badges
    case "remove":
      if (rmArm !== d.id) { rmArm = d.id; renderDevMenu(); return; }
      devMenu(false); post({ cmd: "removeDevice", device: d.id }); toast(`Removed ${shortName(d)}`); break;
  }
}

function renderStage() {
  const order = barOrder();   // §7: tabs and bars read 1 2 3 4 left to right, from barOrder
  const tabsKey = JSON.stringify([order, banks().map(b => [b.name, b.color])]);
  const tabs = $(".banks .tabs");
  if (tabs.dataset.k !== tabsKey) {
    tabs.dataset.k = tabsKey;
    tabs.innerHTML = order.map(n => { const b = banks()[n - 1] || {}; return `<button class="bank-tab" data-b="${n}" style="--c:${led(b.color)}"><i></i><span class="n">${n}</span>${esc(b.name || "Bank " + n)}<em class="live-n"></em></button>`; }).join("");
  }
  PADS.forEach((P, i) => {
    const p = padOf(bank, i), el = P.el;
    el.style.setProperty("--c", led(p.color));
    el.classList.toggle("empty", p.type === "empty");
    el.classList.toggle("sel", sel === i && !side);
    el.classList.toggle("lifted", !!(pdrag && pdrag.on && pdrag.b === bank && pdrag.i === i));
    const ty = typeOf(p);
    if (P.k !== ty) { if (P.k) el.classList.remove("k-" + P.k); el.classList.add("k-" + ty); P.k = ty; }
    setText(P.name, p.type === "empty" ? "" : p.name || "");
    setHTML(P.kind, p.type !== "empty" && KIND_IC[p.type] ? ic(KIND_IC[p.type]) : "");
    const ch = chokeOf(p);
    if (p.type !== "empty" && ch !== "None") el.dataset.choke = ch; else delete el.dataset.choke;
    el.title = p.type === "empty" ? `Empty · note ${noteOf(i)}` : `${p.name} · note ${noteOf(i)}${mode === "load" ? " · drag onto another pad to move (Shift = copy)" : ""}`;
  });
  rig.querySelectorAll(".bar").forEach(el => {
    const pos = +el.dataset.pos, b = order[pos] || pos + 1;
    el.dataset.b = b;
    el.classList.toggle("on", b === bank);
    el.style.setProperty("--c", led((banks()[b - 1] || {}).color));
    const em = el.querySelector("em"); if (em) setText(em, `${b} · ${(banks()[b - 1] || {}).name || ""}`);
  });
  const sides = cfg().sides || {};
  rig.querySelectorAll(".side").forEach(el => {
    el.classList.toggle("sel", el.dataset.s === side);
    setText(el.querySelector("span"), (sides[el.dataset.s] || {}).name || "");
  });
  $$(".bank-tab").forEach(el => el.classList.toggle("on", +el.dataset.b === bank));
  rig.style.setProperty("--bank", led(B().color));
  renderMonitorWait();
}

// ─── Live (on live(); touches only rings, badges, clock, meters, playhead) ───
function applyLive() {
  if (!S) return;
  const lp = livePads();
  // pads in the shown bank
  PADS.forEach((P, i) => {
    const x = stateOf(bank, i), s = x.s;
    if (P.s !== s) { P.el.classList.remove("st-" + P.s); P.el.classList.add("st-" + s); P.s = s; }
    const arc = (s === "play" || s === "loop" || s === "stopping") ? `${(clamp01(x.p) * 100).toFixed(1)} 100` : "0 100";
    if (P._arc !== arc) { P._arc = arc; P.arc.setAttribute("stroke-dasharray", arc); }
    // Loops with a bar counter (§6): "3/4" + 4 beat dots instead of the ×N badge. No bar in live = old ×N badge.
    // §8 stopping: badge "stops in N" (beats) replaces the bar counter while a stop is queued.
    // v0.6: live ph/phOf = the phrase count replaces the loop count (phrase.js); queued on the phrase = dashed "phrase · N" pill.
    const hasPh = !!(PH() && PH().padBc(P, x)), hasQ = !!(PH() && PH().padQph(P, x, L));
    const hasBar = !hasPh && s === "loop" && x.bar != null && x.bars != null;
    setText(P.badge, hasBar || hasPh || hasQ ? "" : s === "loop" && x.n != null ? `×${x.n}` : s === "queued" && x.inBeats != null ? String(x.inBeats)
      : s === "stopping" ? (x.inBeats != null ? `stops in ${x.inBeats}` : "stopping") : "");
    if (P._bc !== (hasBar || hasPh)) { P._bc = hasBar || hasPh; P.bc.classList.toggle("on", P._bc); }
    if (hasBar) {
      setText(P.bcN, `${x.bar}/${x.bars}`);
      const bt = Math.max(1, Math.min(4, +x.beat || 1));
      P.dots.forEach((d, j) => { const on = j < bt; if (d._on !== on) { d._on = on; d.classList.toggle("on", on); } const nw = j === bt - 1; if (d._now !== nw) { d._now = nw; d.classList.toggle("now", nw); } });
      P.bc.title = `bar ${x.bar} of ${x.bars} · beat ${bt}`;
    }
  });
  // bank tab counts (playing + looping + on: the Now strip's pads, minus queued)
  const count = {};
  for (const k in lp) { const s = lp[k] && lp[k].s; if (s === "play" || s === "loop" || s === "stopping" || s === "on") { const b = k.split("-")[0]; count[b] = (count[b] || 0) + 1; } }
  $$(".bank-tab").forEach(el => setText(el.querySelector(".live-n"), count[el.dataset.b] ? `● ${count[el.dataset.b]}` : ""));
  applyClock();
  applyNow(lp);
  // panel bits: state word + playhead (no innerHTML rebuild)
  if (!side && sel != null && T.bank === bank && T.sel === sel) {
    const x = stateOf(bank, sel), w = $(".panel .wave, .panel .ed-wave");
    const word = $(".panel [data-stword]");
    if (word) { const t = stateWord(padOf(bank, sel), x.s); setText(word, t); word.className = "st st-" + x.s; }
    if (w) { const on = x.s === "play" || x.s === "loop" || x.s === "stopping"; w.classList.toggle("playing", on); setVar(w, "--p", on ? clamp01(x.p).toFixed(3) : "0"); }
  }
  // mixer meters
  const lv = (L && L.levels) || {};
  $$(".mixer .ch").forEach(ch => setVar(ch, "--m", meterPct(lv[`${bank}-${ch.dataset.i}`]) + "%"));
  renderMonitorWait();
  if (window.Edit) try { Edit.applyLive(); } catch (e) { console.error("openpad: edit.applyLive", e); }   // v0.5: slice mode on the picture (live.slice)
  if (PH()) try { PH().onLive(L, S, mode); } catch (e) { console.error("openpad: phrase.onLive", e); }   // v0.6: phrase strip + ring mirror (after slice mode)
}
// Meter scale: linear peak → −48..0 dBFS, so normal program level reads from across the room.
const meterPct = l => { l = clamp01(l); return l <= 0.004 ? 0 : Math.round(Math.max(0, Math.min(1, (20 * Math.log10(l) + 48) / 48)) * 100); };
const stateWord = (p, s) => s === "on" ? (p.type === "lights" ? "Look on" : p.type === "dj" ? "On in app" : "On") : STATE_WORD[s] || s;

function applyClock() {
  const k = linkNow(), peers = k.peers || 0, en = !!k.enabled || k.source === "djay";   // v0.4: djay can drive the clock with Link off
  const bpm = +k.bpm || 0, bar = k.bar ?? 1, beat = Math.max(1, Math.min(4, k.beat ?? 1));
  const toBar = k.beatsToBar != null ? k.beatsToBar : 4 - beat + 1;
  let sy = null; try { sy = SY() && SY().chip(); } catch (e) { console.error("openpad: sync.chip", e); }
  const chip = $("[data-link]");
  if (sy) {   // v0.4 §6 text from sync.js
    const dc = "dot" + (sy.dot ? " " + sy.dot : ""); if (chip._dc !== dc) { chip._dc = dc; chip.querySelector(".dot").className = dc; }
    setText(chip.querySelector("strong"), sy.label);
    const lt = $("[data-linktxt]"), h = sy.html || esc(sy.text); if (lt._h !== h) { lt._h = h; lt.innerHTML = h; } if (chip.title !== sy.title) chip.title = sy.title;
  } else {
    chip._dc = null; setText(chip.querySelector("strong"), "Link");
    $("[data-link] .dot").className = "dot" + (en && peers > 0 ? "" : " off");
    setText($("[data-linktxt]"), !en ? "off · click to turn on" : `${bpm.toFixed(1)} BPM · ${peers} ${peers === 1 ? "peer" : "peers"}`);
  }
  $$(".clock").forEach(el => {
    setText(el.querySelector(".bb"), en ? `${bar}.${beat}` : "—.—");
    el.querySelectorAll(".beats i").forEach((d, j) => { const on = en && j < beat, now = en && j === beat - 1;
      if (d._on !== on) { d._on = on; d.classList.toggle("on", on); } if (d._now !== now) { d._now = now; d.classList.toggle("now", now); } });
  });
  setText($(".clock.big .bpm"), bpm ? bpm.toFixed(1) : "—");
  setText($("[data-bpmsub]"), sy && sy.sub ? sy.sub : !en ? "BPM · Link off" : `BPM · Link · ${peers} ${peers === 1 ? "peer" : "peers"}`);
  setText($(".clock.big .nx"), en ? `next bar in ${toBar} ${toBar === 1 ? "beat" : "beats"}` : "");
  if (bpm > 0) setVar(html, "--beat", Math.round(60000 / bpm) + "ms");
  const sync = typeof k.frac === "number";
  if (rig._sync !== sync) { rig._sync = sync; rig.classList.toggle("sync", sync); }
  const half = sync && k.frac >= .5;
  if (rig._half !== half) { rig._half = half; rig.classList.toggle("half", half); }
}

// Now strip: every pad playing / queued / on, across all banks AND all devices (live.now, §3).
// Older native without live.now: this device's live.pads. Rebuild chips only when the set changes.
function applyNow(lp) {
  const box = $(".nowbar .chips");
  const items = [], many = devs().length > 1;
  if (L && Array.isArray(L.now)) {
    L.now.forEach(n => {
      if (!n || !LIVE_S.has(n.s) || !isFinite(+n.bank) || !isFinite(+n.pad)) return;
      const d = n.device || DEV().id, dv = devs().find(z => z.id === d);
      items.push({ k: `${d}/${n.bank}-${n.pad}`, b: +n.bank, i: +n.pad, d, dn: n.deviceName || (dv && dv.name) || d, p: { name: n.name || "", color: n.color, type: n.type }, x: n });
    });
  } else {
    for (const k in lp) {
      const x = lp[k]; if (!x || !LIVE_S.has(x.s)) continue;
      const [b, i] = k.split("-").map(Number), p = padOf(b, i);
      if (p.type === "empty") continue;
      items.push({ k, b, i, d: DEV().id, dn: DEV().name, p, x });
    }
  }
  const di = id => Math.max(0, devs().findIndex(z => z.id === id));
  items.sort((a, z) => di(a.d) - di(z.d) || a.b - z.b || a.i - z.i);
  const sig = items.map(o => `${o.k}:${o.x.s}:${o.p.name}:${o.p.color}`).join("|") + many;
  if (box._sig !== sig) {
    box._sig = sig;
    box.innerHTML = items.length ? items.map(o => `<span class="chip st-${o.x.s}" data-k="${esc(o.k)}" style="--c:${led(o.p.color)}"><i></i>${esc(o.p.name)}<em></em><span class="bk">${many ? esc(shortName({ name: o.dn })) + " · " : ""}B${o.b}</span></span>`).join("")
      : `<span class="none">nothing playing</span>`;
    box._chips = {}; box.querySelectorAll(".chip").forEach(c => { box._chips[c.dataset.k] = c.querySelector("em"); });
  }
  items.forEach(o => {
    const x = o.x, d = x.s === "loop" && x.ph != null && x.phOf ? `bar ${x.ph}/${x.phOf}`
      : x.s === "queued" && x.phrase ? (x.inBeats != null ? `on the phrase · ${Math.max(1, Math.ceil(x.inBeats / phQ()))} ${Math.ceil(x.inBeats / phQ()) <= 1 ? "bar" : "bars"}` : "on the phrase")
      : x.s === "loop" ? (x.bar != null && x.bars != null ? `bar ${x.bar} of ${x.bars} · beat ${Math.max(1, Math.min(4, +x.beat || 1))}` : x.n != null ? `×${x.n}` : "loop")
      : x.s === "queued" ? (x.inBeats != null ? `in ${x.inBeats} ${x.inBeats === 1 ? "beat" : "beats"}` : "queued")
      : x.s === "stopping" ? (x.inBeats != null ? `stops in ${x.inBeats} ${x.inBeats === 1 ? "beat" : "beats"}` : "stopping")
      : x.s === "on" ? (o.p.type === "lights" ? "look on" : "on")
      : x.t != null ? `${(+x.t).toFixed(1)} s` : "playing";
    setText(box._chips[o.k], d);
  });
}

// ─── Inspector panel (Load) ───
function wave(peaks) {
  return peaks.map(v => `<i style="height:${Math.max(4, Math.round(clamp01(v) * 100))}%"></i>`).join("");
}
const seg = (opts, on, key, cls = "") => `<div class="seg ${cls}" data-k="${key}">${opts.map(o => {
  const [v, t] = Array.isArray(o) ? o : [o, o];
  return `<button data-v="${esc(v)}" class="${String(v) === String(on) ? "on" : ""}">${t}</button>`; }).join("")}</div>`;
// v0.6 hint under Start on / Stop on / Phrase. N = the pad's phrase length (override or global).
function startStopHint(p, stoppable) {
  const n = [4, 8, 16].includes(+p.phraseBars) ? +p.phraseBars : phBars(), djay = "With djay, the next section change wins if it comes first.";
  const sP = p.startOn === "Phrase", tP = stoppable && p.stopOn === "Phrase", keep = stoppable ? " Press again while it waits = keep playing." : "";
  if (sP && tP) return `<div class="hint-s">Starts and stops on the next ${n}-bar line. ${djay}${keep}</div>`;
  if (sP) return `<div class="hint-s">Starts on the next ${n}-bar line. ${djay}${stoppable ? ` Press it while it plays: it stops ${STOP_WORD[p.stopOn] || "on the next bar"}.` : ""}${keep}</div>`;
  if (tP) return `<div class="hint-s">Press it while it plays: it stops on the next ${n}-bar line. ${djay}${keep}</div>`;
  return stoppable ? `<div class="hint-s">Press it while it plays: it stops ${STOP_WORD[p.stopOn] || "on the next bar"}.${keep}</div>` : "";
}
const STOP_WORD = { Now: "right away", Beat: "on the next beat", Bar: "on the next bar", "End of loop": "at the end of the loop" };
const slider = (v, key, unit) => { v = Math.max(0, Math.min(100, Math.round(+v || 0)));
  return `<div class="slider" data-k="${key}" data-unit="${unit || "%"}"><div class="fill" style="width:${v}%"></div><div class="thumb" style="left:${v}%"></div></div><span class="val">${unit === "dB" ? dB(v) : v + "%"}</span>`; };

function audioRow() {
  const a = st().audio || {}, devs = (a.devices || []).slice();
  if (!devs.some(d => d.uid === a.deviceUID)) devs.unshift({ uid: a.deviceUID || "", name: a.deviceName || "System output", outs: 2 });
  const dev = devs.find(d => d.uid === (a.deviceUID || "")) || devs[0];
  const ch = (a.channels && a.channels.length ? a.channels : [1, 2]);
  const pairs = [];
  for (let c = 1; c + 1 <= Math.max(2, dev.outs || 2); c += 2) pairs.push(c);
  return `<div class="row out"><label>Out to</label>
      <div class="field select" title="Where our sounds play (every pad)"><span class="txt">${esc(dev.name)}</span>
        <select data-audio="dev">${devs.map(d => `<option value="${esc(d.uid)}" ${d.uid === dev.uid ? "selected" : ""}>${esc(d.name)}</option>`).join("")}</select></div>
      <div class="field select pair"><span class="txt">ch ${ch[0]}/${ch[1] ?? ch[0] + 1}</span>
        <select data-audio="pair">${pairs.map(c => `<option value="${c}" ${c === ch[0] ? "selected" : ""}>ch ${c}/${c + 1}</option>`).join("")}</select></div>
    </div>`;
}

const TEACH_HOW = {
  Serato: "MIDI button (top right), click the control",
  djay: "Settings → MIDI → Learn, click the control",
  SoundSwitch: "MIDI → Learn, click the look",
};
function teachBlock(p, ch, note) {
  const app = p.type === "lights" ? "SoundSwitch" : djApp() === "djay" ? "djay" : "Serato";
  return `<div class="p-sec teach" data-teach><div class="eyebrow">Teach ${app}</div>
    <ol class="steps"><li>In ${app}: ${TEACH_HOW[app]}.</li><li>Press <b>Teach</b> below. We send <code>ch${esc(ch)} · note ${esc(note)}</code> once.</li><li>${app} lights up the control. Done.</li></ol>
    <div data-teachlive></div></div>`;
}
// The live Teach line comes from status.teach and shows for 30 s after `at`.
function updateTeach() {
  const live = $(".panel [data-teachlive]"); if (!live) return;
  const t = S && st().teach, block = live.closest("[data-teach]");
  const mine = t && (T.side ? t.side === T.side : (t.bank === T.bank && t.pad === T.sel && !t.side));
  const left = mine ? 30000 - (Date.now() - (+t.at || 0)) : 0;
  const on = !!mine && left > 0;
  setHTML(live, on ? `<div class="teach-live"><span class="dot live"></span><span class="tx">Sent <code>ch${esc(t.ch)} note ${esc(t.note)} vel 127</code> to ${esc(t.port || portName())} · waiting for ${esc(t.app || "the app")}…</span></div>` : "");
  if (block) block.classList.toggle("on", on);
  clearTimeout(updateTeach.h);
  if (on) updateTeach.h = setTimeout(updateTeach, Math.min(left + 50, 30050));
}

// v0.5: pad.edit stays OUT of the panel key (every editSet echo would rebuild the panel and kill drags + scroll); edit.js redraws its own section.
const editHTML = p => { try { return Edit.render(p, bank, sel); } catch (e) { console.error("openpad: edit.render", e); toast("The loop editor hit a snag: " + (e && e.message || e)); return ""; } };   // one bad edit never takes the panel down
const padNoEdit = (b, i) => { const p = padOf(b, i); if (!p.edit) return p; const { edit, ...rest } = p; return rest; };
function renderPanel() {
  if (mode !== "load") return;   // no panel in Perform / Lights; drawn fresh when Load comes back
  const P = $(".panel .scroll");
  const a = st().audio || {};
  const k = side ? JSON.stringify(["s", side, (cfg().sides || {})[side], sideNote(side), midiOut(), portName()])
    : JSON.stringify(["p", DEV().id, bank, sel, padNoEdit(bank, sel), phBars(), B().name, djApp(), midiOut(), portName(), notes()[sel],
        (st().waves || {})[`${bank}-${sel}`], (st().durations || {})[`${bank}-${sel}`], a.deviceUID, a.deviceName, a.channels, a.devices]);
  if (k === panelKey) { updateTeach(); return; }
  if (busy || P.contains(document.activeElement) && typing()) { renderPanel.pending = true; return; }
  panelKey = k; renderPanel.pending = false;
  T = { bank, sel, side };

  if (side) {
    const s = (cfg().sides || {})[side] || { name: side }, n = sideNote(side);
    const sends = s.job === "midi" ? ` · sends ch${midiOut().sideChannel} · note ${n} on ${esc(portName())}` : " · no light on this button";
    P.innerHTML = `
      <div class="p-head">
        <div class="eyebrow">Side button · ${side.startsWith("left") ? "left" : "right"} ${+side.slice(-1) + 1} of 3 · every bank</div>
        <div class="p-title"><span class="nm" contenteditable="plaintext-only" spellcheck="false" data-name>${esc(s.name)}</span></div>
        <div class="p-meta">ch4 · note <em>${n ?? "?"}</em>${sends}</div>
      </div>
      <div class="p-sec"><div class="eyebrow">What it does</div>
        <div class="field">${esc(s.what || "")}</div>
        <div class="row"><label>Press</label>${seg(["Tap","Hold","Toggle"], s.press || "Tap", "press", "full")}</div>
        ${s.job === "midi" ? `<div data-teachlive></div>` : ""}
      </div>
      ${s.parked ? `<div class="note"><strong>Tilt is parked.</strong> The test on 12/1 saw almost no movement. This button stays here so the layout is ready when tilt comes back.</div>` : ""}
      <div class="note">Side buttons send the same note in every bank, so they are the place for "panic" jobs: stop, blackout, shift.</div>`;
    updateTeach();
    return;
  }

  const p = padOf(bank, sel), note = noteOf(sel), key = `${bank}-${sel}`, x = stateOf(bank, sel);
  const row = Math.floor(sel / COLS()) + 1, col = sel % COLS() + 1, mo = midiOut();
  let body = "", meta = "nothing yet";
  const choke = chokeOf(p);
  const chokeOpts = p.type === "lights" ? ["None","Looks"] : ["None","Horns","Hooks","Drums","Bass"];   // A3: every group visible
  if (!chokeOpts.includes(choke)) chokeOpts.push(choke);   // a stale group (e.g. after a type change) stays visible, never silently hidden
  const chokeRow = `<div class="row"><label>Choke group</label>${seg(chokeOpts, choke, "choke", "full chips")}</div>
      <div class="hint-s">${p.type === "lights" ? "Only one look at a time in a group." : "Pads in the same group cut each other off. One air horn at a time."}</div>`;
  if (p.type === "sound") {
    meta = "our own sound";
    const peaks = (st().waves || {})[key], dur = (st().durations || {})[key];
    const len = !p.file ? "—" : p.loopBars > 0 ? `${p.loopBars} ${p.loopBars === 1 ? "bar" : "bars"}` : fmtDur(dur);
    const on = x.s === "play" || x.s === "loop" || x.s === "stopping";
    const stoppable = (+p.loopBars || 0) > 0 || p.play === "Toggle";   // §8: Stop on only for loops and Toggle sounds
    body = `
      <div class="field click" data-act="chooseFile" title="${esc(p.file || "")}">${ic("file")}<span class="txt ${p.file ? "" : "dim"}">${esc(p.file ? baseName(p.file) : "Choose a sound file…")}</span><span class="mono">${len}</span></div>
      ${p.file && window.Edit ? "" : `<div class="wave ${peaks && peaks.length ? "" : "flat"} ${on ? "playing" : ""}" style="--c:${led(p.color)};--p:${on ? clamp01(x.p) : 0}">${peaks && peaks.length ? wave(peaks) : ""}<b class="head"></b></div>`}
      <div class="row"><label>Press</label>${seg(["One-shot","Hold","Toggle"], p.play, "play", "full")}</div>
      <div class="row"><label>Start on</label>${seg(["Now","Beat","Bar","Phrase"], p.startOn || "Now", "startOn", "full")}</div>
      ${stoppable ? `<div class="row"><label>Stop on</label>${seg(["Now","Beat","Bar",["End of loop","Loop end"],"Phrase"], p.stopOn || "Bar", "stopOn", "full five")}</div>` : ""}
      <div class="row"><label>Phrase</label>${seg([["", `Global <span class="gl">(${phBars()})</span>`],[4,"4"],[8,"8"],[16,"16"]], [4, 8, 16].includes(+p.phraseBars) ? +p.phraseBars : "", "phraseBars", "full")}</div>
      ${startStopHint(p, stoppable)}
      <div class="row vol"><label>Volume</label>${slider(p.volume ?? 80, "volume", "dB")}</div>
      ${chokeRow}
      <div class="row"><label>Loop bars</label>${seg([[0,"Off"],[1,"1"],[2,"2"],[4,"4"],[8,"8"]], p.loopBars || 0, "loopBars", "full")}</div>
      ${audioRow()}`;
  } else if (p.type === "dj") {
    meta = "MIDI out";
    const action = ((p.dj || {})[djApp()] || {}).action || "";
    body = `
      <div class="row"><label>DJ app</label><div class="field select click" data-act="swapApp" title="Switch the DJ app (top bar)">${APP_NAME[djApp()]}<span class="mono">${esc(portName())}</span></div></div>
      <div class="row"><label>Action</label><div class="field"><input data-field="action" value="${esc(action)}" placeholder="What it does in ${APP_NAME[djApp()]}" spellcheck="false"></div></div>
      <div class="row"><label>Deck</label>${seg(["A","B","Both"], p.deck || "Both", "deck", "full")}</div>
      <div class="row"><label>Press</label>${seg(["Tap","Hold","Toggle"], p.press || "Tap", "press", "full")}</div>
      ${teachBlock(p, mo.djChannel, note)}`;
  } else if (p.type === "lights") {
    meta = "SoundSwitch via MIDI";
    body = `
      <div class="row"><label>Look</label><div class="field"><input data-field="look" value="${esc(p.look || "")}" placeholder="SoundSwitch look name" spellcheck="false"><span class="mono">SoundSwitch</span></div></div>
      <div class="row"><label>Press</label>${seg(["Tap","Hold","Latch"], p.press || "Latch", "press", "full")}</div>
      ${chokeRow}
      ${p.memo ? `<div class="p-meta">Note: <em>${esc(p.memo)}</em></div>` : ""}
      ${teachBlock(p, mo.lightsChannel, note)}`;
  } else if (p.type === "key") {
    meta = "keystroke";
    body = `
      <div class="row"><label>Keys</label><div class="keys">${(p.keys || []).map(k => `<span class="key">${esc(k)}</span>`).join("")}</div><button class="btn ghost" style="margin-left:auto" disabled title="Shortcuts come in a later version">Record</button></div>
      <div class="row"><label>Send to</label><div class="field select">${esc(p.app || "Front app")}</div></div>
      <div class="note"><strong>Shortcuts come in a later version.</strong> This pad does nothing yet; the keys are saved for later.</div>`;
  } else if (p.type === "stop") {
    meta = "stops our sounds";
    body = `<div class="note"><strong>Stop all.</strong> Stops every sound and loop this app is playing. It does not touch the DJ app.</div>`;
  } else {
    body = `<div class="dropzone" data-dropzone>${ic("file")}<b>Drop a sound here</b><span>or drag from the Library or the Inbox on the left, or from Finder</span></div>
      <div class="stop-link">Or make it a <button class="link-btn" data-type="stop">Stop all</button> pad.</div>`;
  }

  const ledRow = LED.map(c => `<button class="swatch ${c === "off" ? "off-led" : ""} ${c === p.color ? "on" : ""}" data-c="${c}" style="--c:${led(c)}" title="${c}"></button>`).join("");
  const segType = p.type === "empty" || p.type === "stop" ? "" : p.type;
  P.innerHTML = `
    <div class="p-head">
      <div class="eyebrow">${devs().length > 1 ? esc(shortName(DEV())) + " · " : ""}Bank ${bank}${(B().name || "").trim().toLowerCase() === `bank ${bank}` ? "" : " · " + esc(B().name)} · <span class="nw">row ${row}, pad ${col}</span></div>
      <div class="p-title" style="--c:${led(p.color)}"><span class="sw"></span><span class="nm" contenteditable="plaintext-only" spellcheck="false" data-name>${esc(p.name)}</span></div>
      <div class="p-meta">${isMf3d() ? `ch3 · note <em>${note}</em>` : `pad <em>${sel + 1}</em> · out note <em>${note}</em>`} · ${meta}${p.type !== "empty" ? ` · <span class="st st-${x.s}" data-stword>${stateWord(p, x.s)}</span>` : ""}</div>
    </div>
    <div class="p-sec"><div class="eyebrow">What it does</div>
      <div class="seg full types">${TYPES.map(([t, label]) => `<button data-type="${t}" class="${segType === t ? "on" : ""}">${ic(KIND_IC[t])}${label}</button>`).join("")}</div>
      ${body}
    </div>
    ${p.type === "sound" && p.file && window.Edit ? editHTML(p) : ""}
    <div class="p-sec"><div class="eyebrow">Light</div>
      <div class="swatches">${ledRow}</div>
      <div class="row"><label>Moves</label>${seg([["Solid","Solid"],["Pulse to beat","Pulse"],["Flash on hit","Flash"],["Breathe","Breathe"]], p.anim, "anim", "full")}</div>
      <div class="hint-s">Ring only: loaded = dim · playing = bright + arc · queued = blinks till it starts · stopping = flickers out</div>
    </div>`;
  updateTeach();
}

function renderFoot() {
  let teach = false, test = true, clear = true;
  if (side) { teach = ((cfg().sides || {})[side] || {}).job === "midi"; clear = false; }
  else { const t = padOf(bank, sel).type; teach = t === "dj" || t === "lights"; test = t !== "empty"; clear = t !== "empty"; }
  $("[data-act=teach]").disabled = !teach;
  $("[data-act=test]").disabled = !test;
  $("[data-act=clear]").disabled = !clear;
}

// ─── Bank mixer (Load, drawer) ───
function renderMixer() {
  const M = $(".mixer");
  if (busy) return;   // a fader drag is running; settle() redraws after
  const n = NP();
  const k = JSON.stringify([DEV().id, n, bank, sel, side, (B().pads || []).map(p => [p.type, p.name, p.color, p.volume, !!p.file])]);
  if (M._k === k) return;
  M._k = k;
  M.style.gridTemplateColumns = `repeat(${n}, minmax(0, 1fr))`;
  M.innerHTML = Array.from({ length: n }, (_, i) => {
    const p = padOf(bank, i), snd = p.type === "sound" && !!p.file, v = snd ? Math.max(0, Math.min(100, Math.round(+(p.volume ?? 80)))) : 0;
    // "Loop drums / Loop bass / Loop keys" → DRUMS / BASS / KEYS so the cut-off labels stay different .
    const label = snd ? String(p.name || "").replace(/^Loop\s*(·\s*)?/i, "") || p.name : "—";   // no audio (DJ app, lights, shortcut, empty): "—", never "n/a"
    return `<div class="ch ${snd ? "" : "na"} ${sel === i && !side ? "sel" : ""}" style="--c:${led(p.color)};--v:${v}%;--m:0%" data-i="${i}" title="${esc(p.name)}${snd ? " · " + dB(v) : ""}">
      <div class="fader"><i class="meter"></i><i class="lvl"></i><b></b></div><span>${esc(label)}</span></div>`;
  }).join("");
}

// ─── Library (Load, left): All / Sounds / Loops / Stems / Inbox ───
const inboxItems = () => (LIB && Array.isArray(LIB.inbox)) ? LIB.inbox : [];
// v0.7 search (§6, search.js) + chips + saved searches + To bank + tag editor
const SR = () => window.OpenPadSearch || null;
const TE = () => window.OpenPadTagEdit || null;
let libChip = null, srOpen = false, srBank = null, saveName = null, svArm = null, libListGen = 0, liDragDone = false;
const CHIP_LIST = ["Video Games", "Raffle", "Karaoke", "Hooks", "DJ Classics", "Scratches"];
const savedList = () => (LIB && Array.isArray(LIB.saved)) ? LIB.saved.filter(s => s && typeof s === "object") : [];
const normQ = q => String(q || "").trim().replace(/\s+/g, " ").toLowerCase();
const savedIdx = () => savedList().findIndex(s => normQ(s.q) === normQ(libQ) && (s.chip || null) === (libChip || null));
const searching = () => !!(libQ.trim() || libChip);
const canTag = x => !!(x && LIB && !LIB.fallback && LIB.folder && String(x.path || "").startsWith(String(LIB.folder).replace(/\/+$/, "") + "/") && !/\.(m4a|caf|mp4|aac)$/i.test(x.path || ""));
const capWord = s => String(s || "").trim().replace(/^./, c => c.toUpperCase());
const AT_ICON = { star: '<path d="m12 3 2.7 5.6 6.1.9-4.4 4.3 1 6.1L12 17l-5.4 2.9 1-6.1L3.2 9.5l6.1-.9z"/>', x: '<path d="M18 6 6 18M6 6l12 12"/>',
  grid: '<rect x="3" y="3" width="7" height="7" rx="3.5"/><rect x="14" y="3" width="7" height="7" rx="3.5"/><rect x="3" y="14" width="7" height="7" rx="3.5"/><path d="M17.5 14v7M14 17.5h7"/>' };
Object.assign(ICON, AT_ICON);
function runSearch(items, q, chip) {
  const s = SR(); if (!s) { if (!runSearch.warned) { runSearch.warned = true; showError("search.js didn't load · search is off"); } return { hits: items.map(x => ({ x, why: null, words: [] })), used: [], chip: null }; }
  return s.search(items, q, { chip, aliases: (LIB && LIB.aliases) || {} });
}
function renderLib() {
  const Lb = $(".lib");
  if (!Lb.firstChild) {
    Lb.innerHTML = `
      <div class="lib-head"><label class="field search">${ic("search")}<input data-libq type="search" placeholder="Search sounds, words, games" spellcheck="false" autocomplete="off"><span class="mono">⌘F</span>
          <button class="sr-x" data-srx title="Clear (Esc)" hidden>${ic("x")}</button><button class="sr-star" data-srstar title="Save this search" hidden>${ic("star")}</button></label>
        <div class="sr-chips">${CHIP_LIST.map(c => `<button class="sr-chip" data-chip="${c}">${c}</button>`).join("")}</div>
        <div class="sr-saved"></div>
        <div class="seg full lib-tabs">${["All","Sounds","Loops","Stems"].map(t => `<button data-libtab="${t}">${t}</button>`).join("")}<button data-libtab="Inbox" class="ib-tab">${ic("inbox")}Inbox<em></em></button></div></div>
      <div class="lib-list"></div>
      <div class="te" hidden></div>
      <div class="at-line" hidden></div>
      <div class="lib-foot"><button class="folder" data-libfolder title="Pick the sounds folder">${ic("folder")}<span></span></button><button class="btn ghost sm rescan" data-librescan title="Rescan the sounds folder (⌘R)">${ic("rescan")}<span>Rescan</span></button><button class="btn ghost sm stems" data-stems title="Stems… (coming later)" aria-label="Stems">${ic("split")}</button></div>
      <div class="ib-foot"><span class="mono"></span><button class="btn ghost sm" data-ibclear>Clear list</button><button class="btn primary sm" data-ibimport>Import all</button></div>`;
    if (TE()) TE().mount(Lb.querySelector(".te"), { post, toast, canWrite: canTag, onState: () => { Lb.classList.toggle("te-open", TE().isOpen); renderLibList(); } });
  }
  Lb.dataset.tab = libTab === "Inbox" ? "inbox" : "lib";
  Lb.querySelectorAll("[data-libtab]").forEach(b => b.classList.toggle("on", b.dataset.libtab === libTab));
  const items = (LIB && LIB.items) || [], ib = inboxItems(), fresh = ib.filter(x => x.status !== "assigned").length;
  setText(Lb.querySelector(".ib-tab em"), ib.length ? String(fresh || ib.length) : "");
  Lb.querySelector(".ib-tab").classList.toggle("has", fresh > 0);
  const folder = LIB ? (LIB.fallback ? `Built-in · ${items.length}` : `${baseName(String(LIB.folder || "").replace(/\/+$/, "")) || "Sounds"} · ${items.length}`) : "Scanning…";
  setText(Lb.querySelector(".lib-foot .folder span"), folder);
  Lb.querySelector("[data-libfolder]").title = LIB && LIB.folder && !LIB.fallback ? `${LIB.folder} · click to pick another folder` : "Pick a folder…";
  setText(Lb.querySelector(".ib-foot .mono"), ib.length ? `${ib.length} files · ${fresh} new` : "inbox empty");
  Lb.querySelector("[data-ibimport]").disabled = !fresh;
  Lb.querySelector("[data-ibclear]").disabled = !ib.length;
  Lb.querySelector("[data-ibimport]").title = `Copy every new file into ${LIB && LIB.folder ? baseName(LIB.folder) : "the library folder"} and empty the inbox`;
  const rb = Lb.querySelector("[data-librescan]");
  rb.disabled = !!rescanning; rb.classList.toggle("busy", !!rescanning); setText(rb.querySelector("span"), rescanning ? "Scanning…" : "Rescan");
  if (TE() && TE().isOpen && (libTab === "Inbox" || !LIB || LIB.fallback)) TE().close(true);
  renderAtLine();
  renderLibList();
}
// Head bits that follow the query: ✕, ★, chips, saved row.
function renderLibHead() {
  const Lb = $(".lib"); if (!Lb || !Lb.firstChild) return;
  const has = !!libQ.trim(), si = savedIdx();
  Lb.querySelector(".field.search").classList.toggle("has", !!libQ);
  Lb.querySelector("[data-srx]").hidden = !libQ;
  const star = Lb.querySelector("[data-srstar]");
  star.hidden = !(has || libChip); star.classList.toggle("on", si >= 0); star.title = si >= 0 ? "Saved search · click to remove it" : "Save this search";
  Lb.querySelectorAll("[data-chip]").forEach(b => b.classList.toggle("on", b.dataset.chip === libChip));
  const box = Lb.querySelector(".sr-saved");
  if (saveName != null) {
    if (!box.querySelector("[data-svname]")) {
      box.innerHTML = `<span class="eyebrow">Saved</span><div class="sv-new"><input class="field" data-svname value="${esc(saveName)}" maxlength="40" spellcheck="false"><button class="btn primary" data-svsave>Save</button></div>`;
      const i = box.querySelector("[data-svname]"); i.focus(); i.select();
    }
    return;
  }
  const all = (LIB && LIB.items) || [], sv = savedList();
  setHTML(box, `<span class="eyebrow">Saved</span>${sv.length ? sv.map((s, i) => svArm === i
      ? `<button class="sv rm" data-svrm="${i}" title="Remove this saved search">${ic("x")}Remove ${esc(s.name)}</button>`
      : `<button class="sv ${i === si ? "on" : ""}" data-saved="${i}" title="Run this search · right-click to remove">${ic("star")}${esc(s.name)}<em>${runSearch(all, s.q || "", s.chip || null).hits.length}</em></button>`).join("")
    : `<span class="sv-none">none yet · ★ saves this search</span>`}`);
}
function renderAtLine() {
  const el = $(".lib .at-line"); if (!el) return;
  const a = (LIB && LIB.autotag) || {}, s = a.state, n = Math.max(0, +a.pending || 0);
  if (!LIB || LIB.fallback || !["working", "offline", "error"].includes(s)) { el.hidden = true; el.className = "at-line"; return; }
  el.hidden = false; el.className = "at-line " + s;
  setHTML(el, s === "working" ? `<span class="dot"></span>Tagging ${n}… <em>· ${esc(+a.done || 0)} done</em>`
    : s === "offline" ? `<span class="dot"></span>Tagger offline · ${n} waiting<button class="btn ghost" data-atretry title="Try the tagger now">Retry</button>`
    : `<span class="dot"></span>${esc(capWord(a.lastError || "Auto-tag stopped"))}`);
}
function atPill(x) {
  const a = (LIB && LIB.autotag) || {}, t = x.t;
  if (LIB && LIB.fallback) return "";
  const pend = t ? !!(t.status && t.status.ai === "pending") : (a.state && a.state !== "off");
  if (!pend || (a.state !== "working" && a.state !== "offline")) return "";
  return `<span class="at">${a.state === "working" ? "tagging…" : "waiting for the tagger"}</span>`;
}
// One row. h = search hit {why, words} or null.
function libRow(x, k, h) {
  const t = x.t && typeof x.t === "object" ? x.t : null, w = h ? h.words : [], mk = s => SR() ? SR().mark(s, w) : esc(s);
  const sub = t && (t.source || t.type) ? [t.source, t.type].filter(Boolean).join(" · ") : (x.file || baseName(x.path));
  const said = t && typeof t.said === "string" && t.said.trim() ? t.said : "";
  const pv = preview && preview.path === x.path;
  return `<div class="li ${TE() && TE().path === x.path ? "sel" : ""}" data-k="${k}" title="${esc(x.path)}">
        <button class="prev ${pv ? "on" : ""}" title="Preview">${ic(pv ? "stopf" : "play", 1)}</button>
        <div class="meta"><b>${mk(x.name)}</b><span class="li-sub">${t && (t.source || t.type) ? mk(sub) : esc(sub)}</span></div>
        <div class="mini">${(x.peaks || []).map(v => `<i style="height:${Math.max(8, Math.round(clamp01(v) * 100))}%"></i>`).join("")}</div>
        ${said ? `<div class="li-said">${mk(said)}</div>` : ""}
        <div class="tags">${libTags(x)}${h && h.why ? `<span class="why"><i>${esc(h.why[0])}</i>${esc(h.why[1])}</span>` : ""}${atPill(x)}</div>
      </div>`;
}
const fmtQ = () => libQ.trim() || libChip || "";
function srPop(n) {
  const bs = banks(), np = NP();
  if (srBank == null || srBank > bs.length) srBank = bank;
  const used = b => { let c = 0; for (let i = 0; i < np; i++) if (padOf(b, i).type !== "empty") c++; return c; };
  const reps = [], cls = [];
  for (let i = 0; i < np; i++) { const busy = padOf(srBank, i).type !== "empty"; if (i < n && busy) reps.push(i); cls.push(i >= n ? "keep" : busy ? "rep" : "new"); }
  const nm = i => padOf(srBank, i).name || `Pad ${i + 1}`;
  const list = reps.slice(0, 4).map(nm).join(", ") + (reps.length > 4 ? ` +${reps.length - 4} more` : "");
  return `<div class="sr-pop">
      <div class="sr-q">Load the top <b>${n}</b> onto</div>
      <div class="sr-banks">${bs.map((B, k) => { const u = used(k + 1); return `<button class="${k + 1 === srBank ? "on" : ""}" data-srbank="${k + 1}" style="--c:${led(B.color)}"><i></i>${k + 1} ${esc(B.name || `Bank ${k + 1}`)}<em>${u ? `${u} used` : "empty"}</em></button>`; }).join("")}</div>
      <div class="sr-map"><div class="sr-pads">${cls.map(c => `<i class="${c}"></i>`).join("")}</div>
        <div class="sr-key"><span style="--k:var(--accent)">${n - reps.length} new</span><span style="--k:var(--warm)">${reps.length} replaced</span><span style="--k:var(--border)">${np - n} stay</span></div></div>
      ${reps.length ? `<div class="sr-warn">${plural(reps.length, "pad")} on Bank ${srBank} already ${reps.length === 1 ? "has a sound" : "have sounds"} (${esc(list)}). ${reps.length === 1 ? "It gets" : "They get"} replaced.</div>` : ""}
      <div class="sr-acts"><button class="btn ghost" data-srcancel>Cancel</button><button class="btn primary" data-srgo>${reps.length ? `Replace ${reps.length} · load ${n}` : `Load ${n}`}</button></div>
    </div>`;
}
function loadBankGo(b) {
  const n = Math.min(16, NP(), libView.length); if (!n) return;
  post({ cmd: "loadBank", device: DEV().id, bank: b, paths: libView.slice(0, n).map(x => x.path) });
  srOpen = false; renderLibList();
}
function renderLibList() {
  const box = $(".lib .lib-list"); if (!box) return;
  if (drag) { renderLibList.pending = true; return; }   // never rebuild the row being dragged
  renderLibList.pending = false;
  renderLibHead();
  const gen = ++libListGen;   // before the Inbox return: a pending "rest of the rows" never lands in the Inbox
  if (libTab === "Inbox") return renderInbox(box);
  const items = (LIB && LIB.items) || [], kind = TAB_KIND[libTab];
  const pool = kind ? items.filter(x => x.kind === kind) : items;
  const on = !!libChip || (!!libQ.trim() && (!SR() || SR().parse(libQ, (LIB && LIB.aliases) || {}).length > 0)), res = on ? runSearch(pool, libQ, libChip) : null;
  const hits = res ? res.hits : null;
  libView = hits ? hits.map(h => h.x) : pool;
  if (!LIB) { box.innerHTML = `<div class="lib-empty">Looking for sounds…</div>`; return; }
  if (!libView.length) {
    srOpen = false;
    box.innerHTML = `<div class="lib-empty">${!items.length ? `No sounds here yet. Drop files on the <b>Inbox</b> tab, put .wav or .aiff files in <b>${esc(baseName(LIB.folder) || "the folder")}</b>, or pick another folder below.`
      : on ? `Nothing matches “${esc(fmtQ())}”. Try a game, a word they say, or a tag.` : "Nothing matches."}</div>`;
    return;
  }
  let head = "";
  if (on) {
    const alias = res.used.length ? res.used.map(([k, v]) => `${esc(k)} = <b>${esc(v)}</b>`).join(" · ") : libChip && SR() && SR().CHIPS[libChip] ? esc(SR().CHIPS[libChip].rule) : "";
    const n = Math.min(16, NP(), libView.length);
    head = `<div class="sr-bar"><span class="sr-n">${plural(libView.length, "sound")}</span>${alias ? `<span class="sr-alias">${alias}</span>` : ""}<button class="btn sr-load ${srOpen ? "open" : ""}" data-srload title="Load the top ${n} onto a bank">${ic("grid")}To bank</button></div>${srOpen ? srPop(n) : ""}`;
  } else srOpen = false;
  // First 120 rows now, the rest right after (800-item libraries stay snappy while typing).
  const FIRST = 120, row = (x, k) => libRow(x, k, hits ? hits[k] : null);
  box.innerHTML = head + libView.slice(0, FIRST).map(row).join("");
  if (libView.length > FIRST) setTimeout(() => {
    if (gen !== libListGen || drag) return;
    box.insertAdjacentHTML("beforeend", libView.slice(FIRST).map((x, k) => row(x, k + FIRST)).join(""));
  }, 0);
}
// Rescan (b9): re-read the sounds folder without a restart. Pads keep their sounds (config, not library).
function rescanLib() {
  if (rescanning) return;
  rescanning = setTimeout(() => { rescanning = null; renderLib(); toast("Rescan took too long · try again"); }, 20000);
  renderLib(); post({ cmd: "libraryRescan" });
}
const TAB_KIND = { Sounds: "sound", Loops: "loop", Stems: "stem" };
const plural = (n, w) => `${n} ${w}${+n === 1 ? "" : "s"}`;
const libLen = x => x.kind === "loop" && x.bars ? plural(x.bars, "bar") : fmtDur(x.dur);
const src = f => f && Object.prototype.hasOwnProperty.call(SRC_WORD, f) ? `<i class="src src-${esc(f)}" title="from the ${f === "user" ? "number you set" : f === "audio" ? "audio (beat tracking)" : "file name"}">${SRC_WORD[f]}</i>` : "";
const WARN_T = "Not a whole number of bars at this BPM. Check the bars or the BPM.";
function libTags(x) {
  const t = [];
  if (x.kind === "loop" && x.bars) t.push(`<span>${esc(plural(x.bars, "bar"))}${src(x.barsFrom)}</span>`); else t.push(`<span>${esc(fmtDur(x.dur))}</span>`);
  if (x.bpm) t.push(`<span>${esc(Math.round(x.bpm))}${src(x.bpmFrom)}</span>`);
  if (x.key) t.push(`<span>${esc(x.key)}</span>`);
  if (x.kind === "loop" && x.wholeBars === false) t.push(`<span class="warn" title="${WARN_T}">⚠</span>`);
  return t.join("");
}
// ─── Inbox (§4): drop zone, sort, rename, kind, bars/BPM fix, preview, assign ───
const IB_SORT = [["name", "Name"], ["bpm", "BPM"], ["len", "Length"], ["kind", "Kind"]];
function ibSorted() {
  const q = libQ.trim().toLowerCase(), { k, dir } = ibSort;
  const val = x => k === "bpm" ? (+x.bpm || 0) : k === "len" ? (+x.dur || 0) : k === "kind" ? String(x.kind || "") : String(x.name || "").toLowerCase();
  return inboxItems().filter(x => !q || `${x.name || ""} ${x.bpm || ""} ${x.kind || ""}`.toLowerCase().includes(q))
    .slice().sort((a, z) => { const A = val(a), Z = val(z); return (A < Z ? -1 : A > Z ? 1 : String(a.name).localeCompare(String(z.name))) * dir; });
}
function renderInbox(box) {
  if (box.contains(document.activeElement) && typing()) { renderInbox.pending = true; return; }   // never wipe a rename in progress
  renderInbox.pending = false;
  ibView = ibSorted();
  const tgt = !side && sel != null && sel < NP() ? sel : null;
  const tp = tgt != null ? padOf(bank, tgt) : null;
  const row = x => {
    const loop = x.kind === "loop", pv = preview && preview.id === x.id;
    return `
      <div class="ib ${x.status === "assigned" ? "done" : ""}" data-ib="${esc(x.id)}" title="${esc(x.path)}">
        <div class="ib-top"><button class="prev ${pv ? "on" : ""}" title="Preview">${ic(pv ? "stopf" : "play", 1)}</button>
          <input class="ib-name" data-ibname value="${esc(x.name)}" spellcheck="false" title="Rename (Enter to save)">
          ${x.status === "assigned" ? `<span class="ib-st">on a pad</span>` : ""}
          <button class="ib-x" data-ibrm title="Remove from the inbox (the file stays where it is)">×</button></div>
        <div class="ib-mid">${seg([["sound", "Sound"], ["loop", "Loop"]], loop ? "loop" : "sound", "ibkind", "ib-kind")}
          ${loop ? seg([1, 2, 4, 8, 16], x.bars || "", "ibbars", "ib-bars") : `<span class="ib-one">one-shot · ${esc(fmtDur(x.dur))}</span>`}</div>
        <div class="ib-bot">
          <label class="ib-bpm"><input data-ibbpm value="${x.bpm ? esc(Math.round(x.bpm * 10) / 10) : ""}" placeholder="—" inputmode="decimal" spellcheck="false">BPM${src(x.bpmFrom)}</label>
          ${loop ? `<span class="mono">${esc(fmtDur(x.dur))}${x.bars ? src(x.barsFrom) : ""}</span>` : ""}
          ${loop && x.wholeBars === false ? `<span class="warn" title="${WARN_T}">⚠ not whole bars</span>` : ""}
          <button class="btn sm ib-go" data-ibassign ${tgt == null ? "disabled" : ""} title="${tgt == null ? "Select a pad first" : `Copy into the library and load it on pad ${tgt + 1}${tp && tp.type !== "empty" ? ` (replaces ${esc(tp.name)})` : ""}`}">→ Pad ${tgt == null ? "…" : tgt + 1}</button>
        </div>
      </div>`;
  };
  box.innerHTML = `
    <div class="ib-drop" data-inbox-drop>${ic("inbox")}<b>Drop files here</b><span>Drag a bunch of sounds or loops from Finder.<br>They wait here until you put them on pads.</span></div>
    ${inboxItems().length ? `<div class="ib-sort"><span class="eyebrow">Sort</span>${IB_SORT.map(([k, t]) => `<button data-ibsort="${k}" class="${ibSort.k === k ? "on" : ""}">${t}${ibSort.k === k ? (ibSort.dir > 0 ? " ↑" : " ↓") : ""}</button>`).join("")}</div>` : ""}
    ${ibView.length ? ibView.map(row).join("") : inboxItems().length ? `<div class="lib-empty">Nothing matches.</div>` : `<div class="lib-empty">The inbox is empty. Files you drop stay where they are until you put them on a pad or press <b>Import all</b>.</div>`}
    ${ibView.length ? `<div class="ib-hint">Drag a row onto a pad, or select a pad and press <b>→ Pad</b>.</div>` : ""}`;
}
const ibOf = el => { const r = el && el.closest(".ib"); return r ? inboxItems().find(x => String(x.id) === r.dataset.ib) : null; };
function ibPreview(x) {
  clearTimeout(togglePreview.h);
  if (preview && preview.id === x.id) { post({ cmd: "previewStop" }); preview = null; }
  else {
    post({ cmd: "inboxPreview", id: x.id }); preview = { id: x.id };
    const d = (+x.dur || 2) * (x.kind === "sound" ? 1 : 2);
    togglePreview.h = setTimeout(() => { preview = null; renderLibList(); }, Math.min(60, Math.max(.5, d)) * 1000 + 150);
  }
  renderLibList();
}
function ibAssign(x, i, b = bank) {
  if (i == null || side || i >= NP()) { toast("Select a pad first"); return; }
  post({ cmd: "inboxAssign", id: x.id, device: DEV().id, bank: b, pad: i });
  if (b === bank) selectPad(i);
  toast(`${x.name} → pad ${i + 1}`);
}
function togglePreview(x) {
  clearTimeout(togglePreview.h);
  if (preview && preview.path === x.path) { post({ cmd: "previewStop" }); preview = null; }
  else {
    post({ cmd: "preview", path: x.path }); preview = { path: x.path };
    // No "preview ended" event from native: reset the button after the file's length (loops/stems: 2 passes, max 60 s).
    const d = (+x.dur || 2) * (x.kind === "sound" ? 1 : 2);
    togglePreview.h = setTimeout(() => { preview = null; renderLibList(); }, Math.min(60, Math.max(.5, d)) * 1000 + 150);
  }
  renderLibList();
}

// ─── Small helpers ───
function renderMonitorWait() {
  const Lg = $(".monitor .log"); if (!Lg) return;
  const seen = !!(L && L.midiSeen);
  const w = Lg.querySelector(".wait");
  if (!seen && !Lg.children.length) { const s = document.createElement("span"); s.className = "wait"; s.textContent = "waiting for MIDI…"; Lg.appendChild(s); }
  else if (w && (seen || Lg.children.length > 1)) w.remove();
}
// MIDI lines may hold <b>…</b>; everything else is escaped (pad names come from a user file).
function log(msg) {
  const Lg = $(".monitor .log"); if (!Lg) return; const s = document.createElement("span"); s.innerHTML = esc(msg).replace(/&lt;(\/?)b&gt;/g, "<$1b>"); Lg.prepend(s);
  const w = Lg.querySelector(".wait"); if (w) w.remove();
  while (Lg.children.length > 5) Lg.lastChild.remove();
}
function press(el, down) {
  if (!el) return;
  if (down) { el.classList.remove("hit"); void el.offsetWidth; el.classList.add("hit"); el._t = performance.now(); clearTimeout(el._hh); el._hh = setTimeout(() => el.classList.remove("hit"), 3000); }   // safety if the up is lost
  else { const left = Math.max(0, 140 - (performance.now() - (el._t || 0))); clearTimeout(el._hh); el._hh = setTimeout(() => el.classList.remove("hit"), left); }
}
function toast(t, ms = 1600, pos) { const el = $(".toast"); el.textContent = t; el.classList.remove("act"); el.classList.toggle("t-low", pos === "bottom"); el.classList.add("show"); clearTimeout(toast.h); toast.h = setTimeout(() => el.classList.remove("show"), ms); }
// v0.7: toast with an Undo button (load-to-bank). `t` is plain text (escaped here).
function toastUndo(t, ms = 6000) { const el = $(".toast"); el.innerHTML = `${esc(t)}<button class="undo" data-undobank>Undo</button>`; el.classList.remove("t-low"); el.classList.add("show", "act"); clearTimeout(toast.h); toast.h = setTimeout(() => el.classList.remove("show", "act"), ms); }
function settle() { panelKey = ""; clearTimeout(settle.h); settle.h = setTimeout(render, 400); }
const setPad = patch => { if (T.side || T.sel == null) return; post({ cmd: "setPad", bank: T.bank, pad: T.sel, patch }); settle(); };
const setSide = patch => { if (!T.side) return; post({ cmd: "setSide", key: T.side, patch }); settle(); };
function selectPad(i) { sel = i; side = null; panelKey = ""; render(); }
function selectSide(k) { side = k; sel = null; panelKey = ""; render(); }
function setMode(m) {
  if (m !== "perform" && m !== "load" && m !== "lights") return;
  if (m === mode) return;
  mode = m; lastUiMode = m; modeClick = performance.now(); panelKey = "";
  if (m !== "load") { endLibDrag(false); if (pdrag) endPadDrag(null); }
  else drawer = "mixer";   // Load opens with the Bank mixer showing
  post({ cmd: "mode", mode: m });
  render();
}
function setDrawer(d) {
  drawer = d === "mixer" ? "mixer" : "midi";
  try { localStorage.setItem("openpad.drawer", drawer); } catch (_) {}
  renderMode();
}
function setView(v) {
  rig.closest(".floor").dataset.view = v;
  try { localStorage.setItem("openpad.view", v); } catch (_) {}
}
function switchBank(b) {
  bankClick = performance.now();
  if (b !== bank) { bank = b; if (side == null && sel == null) sel = 0; panelKey = ""; render(); }
  post({ cmd: "bank", bank: b });
}

// v0.7 Library clicks: search ✕/★, chips, saved searches, To bank card, auto-tag Retry, row → tag editor. true = handled.
function saveSearch(name) {
  name = String(name || "").trim().slice(0, 40);
  saveName = null;
  if (name && searching()) post({ cmd: "savedSearch", op: "add", name, q: libQ.trim(), chip: libChip || null });
  renderLibHead();
}
function libClick(t) {
  if (libClick.skip) { libClick.skip = false; return true; }
  if (!t.closest(".lib")) { if (svArm != null) { svArm = null; renderLibHead(); } return false; }
  if (svArm != null && !t.closest("[data-svrm]")) { svArm = null; renderLibHead(); }
  if (t.closest("[data-srx]")) { libQ = ""; const i = $("[data-libq]"); i.value = ""; i.focus(); srOpen = false; renderLibList(); return true; }
  if (t.closest("[data-srstar]")) {
    const si = savedIdx();
    if (si >= 0) { const s = savedList()[si]; post({ cmd: "savedSearch", op: "remove", name: s.name, q: s.q || "", chip: s.chip || null }); }
    else { saveName = libChip && !libQ.trim() ? libChip : capWord(libQ.trim() || libChip || "").slice(0, 40); renderLibHead(); }
    return true;
  }
  if (t.closest("[data-svsave]")) { const i = $("[data-svname]"); saveSearch(i ? i.value : ""); return true; }
  if (t.closest(".sv-new")) return true;
  const chip = t.closest("[data-chip]");
  if (chip) { libChip = libChip === chip.dataset.chip ? null : chip.dataset.chip; srOpen = false; renderLibList(); return true; }
  const sv = t.closest("[data-saved]");
  if (sv) { const s = savedList()[+sv.dataset.saved]; if (s) { libQ = String(s.q || ""); $("[data-libq]").value = libQ; libChip = CHIP_LIST.includes(s.chip) ? s.chip : null; srOpen = false; renderLibList(); } return true; }
  const rm = t.closest("[data-svrm]");
  if (rm) { const s = savedList()[+rm.dataset.svrm]; svArm = null; if (s) post({ cmd: "savedSearch", op: "remove", name: s.name, q: s.q || "", chip: s.chip || null }); renderLibHead(); return true; }
  if (t.closest("[data-srload]")) { srOpen = !srOpen; srBank = bank; renderLibList(); return true; }
  if (t.closest("[data-srcancel]")) { srOpen = false; renderLibList(); return true; }
  const sb = t.closest("[data-srbank]");
  if (sb) {
    const b = +sb.dataset.srbank, n = Math.min(16, NP(), libView.length);
    let reps = 0; for (let i = 0; i < n; i++) if (padOf(b, i).type !== "empty") reps++;
    if (!reps && b === srBank) { loadBankGo(b); return true; }   // nothing to replace: a click on the picked bank loads at once
    srBank = b; renderLibList(); return true;
  }
  if (t.closest("[data-srgo]")) { loadBankGo(srBank || bank); return true; }
  if (t.closest("[data-atretry]")) { post({ cmd: "autotagNow" }); toast("Asking the tagger…"); return true; }
  const li = t.closest(".lib .li");
  if (li && !t.closest(".prev") && !liDragDone && TE() && LIB && !LIB.fallback) {
    const x = libView[+li.dataset.k]; if (!x) return true;
    if (TE().path === x.path) TE().close(false);
    else if (TE().open(x)) requestAnimationFrame(() => { const r = $(".lib .li.sel"); if (r) r.scrollIntoView({ block: "nearest" }); });
    return true;
  }
  return false;
}
// Right-click (or hold 500 ms) a saved pill → "Remove".
document.addEventListener("contextmenu", e => { const sv = e.target.closest && e.target.closest("[data-saved]"); if (!sv) return; e.preventDefault(); svArm = +sv.dataset.saved; renderLibHead(); });
document.addEventListener("pointerdown", e => {
  const sv = e.target.closest && e.target.closest("[data-saved]"); if (!sv || e.button !== 0) return;
  const k = +sv.dataset.saved, h = setTimeout(() => { svArm = k; libClick.skip = true; renderLibHead(); }, 500);
  const end = () => { clearTimeout(h); ["pointerup", "pointercancel"].forEach(t => window.removeEventListener(t, end)); setTimeout(() => { libClick.skip = false; }, 60); };
  ["pointerup", "pointercancel"].forEach(t => window.addEventListener(t, end));   // the click after a hold must not run the search
});

// ─── Clicks ───
document.addEventListener("click", e => {
  if (!S) return;
  const t = e.target;
  if (t.closest(".lib .te")) return;   // v0.7: the tag editor handles its own clicks (tagedit.js)
  if (t.closest("[data-undobank]")) { post({ cmd: "undoLoadBank" }); $(".toast").classList.remove("show", "act"); return; }   // native toasts "Bank N put back" / "Nothing to undo"
  if (libClick(t)) return;
  // Device menu + picker (top bar)
  if (t.closest("[data-devmenu-btn]")) { devMenu(!devMenuOpen); return; }
  const dm = t.closest(".devmenu [data-dm]"); if (dm) { if (!dm.disabled) devMenuAct(dm); return; }
  if (devMenuOpen && !t.closest(".devmenu")) devMenu(false);
  if (t.closest(".syncmenu")) return;   // v0.4: sync.js owns clicks inside the Sync popover
  const dv = t.closest("[data-dev]"); if (dv) { if (dv.dataset.dev !== DEV().id) post({ cmd: "device", device: dv.dataset.dev }); return; }
  const mb = t.closest("[data-mode-btn]"); if (mb) { setMode(mb.dataset.modeBtn); return; }
  const db = t.closest("[data-drawer-btn]"); if (db) { setDrawer(db.dataset.drawerBtn); return; }
  const pad = t.closest(".pad"), bar = t.closest(".bar"), tab = t.closest(".bank-tab"), sd = t.closest(".side");
  if (pad) { if (mode === "load" && !padDragDone) selectPad(+pad.dataset.i); return; }    // Perform: handled on pointerdown/up
  if (bar || tab) { switchBank(+(bar || tab).dataset.b); return; }
  if (sd) {
    if (mode === "load") { selectSide(sd.dataset.s); return; }
    performSide(sd); return;
  }
  const app = t.closest("[data-djapp] button");
  if (app) { if (app.dataset.app !== djApp()) post({ cmd: "djApp", app: app.dataset.app }); return; }
  if (t.closest("[data-link]")) { if (SY()) SY().toggle(); else post({ cmd: "link", enabled: !linkNow().enabled }); return; }   // v0.4: opens Sync
  const ltab = t.closest("[data-libtab]");
  if (ltab) { libTab = ltab.dataset.libtab; renderLib(); return; }
  // Inbox
  const ibs = t.closest("[data-ibsort]");
  if (ibs) { const k = ibs.dataset.ibsort; ibSort = ibSort.k === k ? { k, dir: -ibSort.dir } : { k, dir: k === "bpm" || k === "len" ? -1 : 1 }; renderLibList(); return; }
  if (t.closest("[data-ibimport]")) { post({ cmd: "inboxImportAll" }); return; }
  if (t.closest("[data-ibclear]")) {
    const btn = t.closest("[data-ibclear]");
    if (!clearArm) { clearArm = true; btn.textContent = "Sure? Clear"; setTimeout(() => { clearArm = false; btn.textContent = "Clear list"; }, 3000); return; }
    clearArm = false; btn.textContent = "Clear list"; post({ cmd: "inboxClear" }); return;
  }
  const ibx = ibOf(t);
  if (ibx) {
    if (t.closest(".prev")) { ibPreview(ibx); return; }
    if (t.closest("[data-ibrm]")) { post({ cmd: "inboxRemove", id: ibx.id }); return; }
    if (t.closest("[data-ibassign]")) { ibAssign(ibx, sel); return; }
    const sb = t.closest(".seg[data-k] button");
    if (sb) {
      const k = sb.parentElement.dataset.k;
      sb.parentElement.querySelectorAll("button").forEach(b => b.classList.toggle("on", b === sb));
      if (k === "ibkind" && sb.dataset.v !== ibx.kind) post({ cmd: "inboxSetKind", id: ibx.id, kind: sb.dataset.v });
      if (k === "ibbars") post({ cmd: "setBars", id: ibx.id, bars: +sb.dataset.v });
      return;
    }
    return;
  }
  const prev = t.closest(".li .prev");
  if (prev) { const x = libView[+prev.closest(".li").dataset.k]; if (x) togglePreview(x); return; }
  if (t.closest("[data-libfolder]")) { post({ cmd: "libraryFolder" }); return; }
  if (t.closest("[data-librescan]")) { rescanLib(); return; }
  if (t.closest("[data-stems]")) { toast("Stems come in a later version"); return; }
  const ch = t.closest(".mixer .ch");
  if (ch && !ch._dragged) { selectPad(+ch.dataset.i); return; }
  const sw = t.closest(".panel .swatch");
  if (sw && sel != null && !side) { setPad({ color: sw.dataset.c }); return; }
  const typ = t.closest(".panel [data-type]");
  if (typ && sel != null && !side) { if (typ.dataset.type !== padOf(bank, sel).type) post({ cmd: "setType", bank, pad: sel, type: typ.dataset.type }); return; }
  const sb = t.closest(".panel .seg[data-k] button");
  if (sb) {
    const k = sb.parentElement.dataset.k; let v = sb.dataset.v;
    if (k === "loopBars") v = +v;
    if (k === "phraseBars") v = v === "" ? null : +v;   // v0.6: "Global" removes the pad override
    sb.parentElement.querySelectorAll("button").forEach(b => b.classList.toggle("on", b === sb));
    if (T.side) setSide({ [k]: v }); else setPad({ [k]: v });
    return;
  }
  const act = t.closest("[data-act]");
  if (!act || act.disabled) return;
  const target = side ? { side } : { bank, pad: sel };
  switch (act.dataset.act) {
    case "test": post({ cmd: "test", ...target }); break;
    case "teach": post({ cmd: "teach", ...target }); break;
    case "clear": if (!side) post({ cmd: "clear", bank, pad: sel }); break;
    case "copy": toast("Coming soon"); break;
    case "chooseFile": post({ cmd: "chooseFile", bank, pad: sel }); break;
    case "swapApp": post({ cmd: "djApp", app: djApp() === "serato" ? "djay" : "serato" }); break;
  }
});

// Perform: a side button does its job where the bridge allows it (stop all; MIDI jobs via `test`).
function performSide(sd) {
  const k = sd.dataset.s, s = (cfg().sides || {})[k] || {};
  press(sd, true); setTimeout(() => press(sd, false), 0);
  if (s.job === "stopAll") { post({ cmd: "stopAll", mode: "bar" }); toast("Stop all · at the next bar"); }
  else if (s.job === "midi") post({ cmd: "test", side: k });
  else toast(`${s.name || "This button"}: use it on the controller`);
}

// ─── Perform: pads play on press / release ───
document.addEventListener("pointerdown", e => {
  if (!S || (mode !== "perform" && mode !== "lights") || e.button !== 0) return;   // v0.9: pads play in Lights too
  const pad = e.target.closest(".rig .pad"); if (!pad) return;
  const i = +pad.dataset.i, b = bank;
  if (padOf(b, i).type === "empty") return;
  e.preventDefault();
  capture(pad, e.pointerId);
  post({ cmd: "trigger", bank: b, pad: i, down: true }); press(pad, true);
  onDragEnd(pad, () => { post({ cmd: "trigger", bank: b, pad: i, down: false }); press(pad, false); });
});

// ─── Stop all: tap = at the bar, hold ≥400 ms = fade now ───
document.addEventListener("pointerdown", e => {
  const btn = e.target.closest("[data-stopall]"); if (!btn || !S || e.button !== 0) return;
  e.preventDefault();
  capture(btn, e.pointerId);
  btn.classList.add("held");
  let fired = false;
  const h = setTimeout(() => { fired = true; post({ cmd: "stopAll", mode: "fade" }); toast("Stop all · fading out now"); }, 400);
  onDragEnd(btn, released => {
    clearTimeout(h); btn.classList.remove("held");
    if (!fired && released) { post({ cmd: "stopAll", mode: "bar" }); toast("Stop all · at the next bar"); }
  });
});

// ─── Keys: Tab = Perform/Load, ⌘F = search, Enter/Esc in fields ───
document.addEventListener("keydown", e => {
  if (wzOpen()) return;   // a wizard (Learn / Color check) owns the keys while it is open
  const f = e.target.closest && e.target.closest("[data-name], [data-field], [data-ibname], [data-ibbpm]");
  if (f) {
    if (e.key === "Enter") { e.preventDefault(); f.blur(); }
    if (e.key === "Escape") { f.dataset.cancel = "1"; f.blur(); }
    return;
  }
  if (e.target.matches && e.target.matches("[data-libq]") && e.key === "Escape") {   // v0.7: Esc clears the text, then the chip
    e.preventDefault();
    if (libQ) { libQ = e.target.value = ""; } else if (libChip) libChip = null; else e.target.blur();
    srOpen = false; renderLibList(); return;
  }
  if (e.target.matches && e.target.matches("[data-svname]")) {
    if (e.key === "Enter") { e.preventDefault(); saveSearch(e.target.value); }
    if (e.key === "Escape") { e.preventDefault(); saveName = null; renderLibHead(); }
    return;
  }
  if (e.key === "Escape" && drag) { endLibDrag(false); return; }
  if (e.key === "Escape" && !typing() && mode === "load" && srOpen) { srOpen = false; renderLibList(); return; }
  if (e.key === "Escape" && !typing() && mode === "load" && TE() && TE().isOpen) { TE().close(false); return; }
  if (e.key === "Escape" && pdrag) { endPadDrag(null); return; }
  if (e.key === "Escape" && devMenuOpen) { devMenu(false); return; }
  if (e.key === "Tab" && !e.repeat && !e.metaKey && !e.ctrlKey && !e.altKey && S && !typing()) { e.preventDefault(); setMode(mode === "perform" ? "load" : "perform"); return; }
  if ((e.key || "").toLowerCase() === "r" && e.metaKey && !e.shiftKey && !e.altKey && S) { e.preventDefault(); if (mode !== "load") setMode("load"); rescanLib(); return; }
  if ((e.key || "").toLowerCase() === "s" && e.metaKey && !e.shiftKey && !e.altKey && S) {   // v0.8: ⌘S = save the loaded layout (Save / Load)
    e.preventDefault(); const X = window.OpenPadSaveLoad; if (X && X.save) X.save(); else toast("Save isn't loaded"); return; }
  if (e.key === "f" && (e.metaKey || e.ctrlKey) && S) { e.preventDefault(); if (mode !== "load") setMode("load"); const i = $("[data-libq]"); if (i) { i.focus(); i.select(); } }
});
document.addEventListener("input", e => {
  if (e.target.matches("[data-libq]")) { libQ = e.target.value; srOpen = false; svArm = null; renderLibList(); }
});
document.addEventListener("focusout", e => {
  const f = e.target;
  if (f.matches && f.matches("[data-ibname], [data-ibbpm]")) {
    const cancel = f.dataset.cancel; delete f.dataset.cancel;
    const x = ibOf(f), v = f.value.trim();
    if (x && !cancel) {
      if (f.matches("[data-ibname]") && v && v !== x.name) post({ cmd: "inboxRename", id: x.id, name: v });
      if (f.matches("[data-ibbpm]")) { const n = parseFloat(v.replace(",", ".")); if (isFinite(n) && n >= 40 && n <= 250 && Math.abs(n - (+x.bpm || 0)) > .05) post({ cmd: "setBpm", id: x.id, bpm: n }); else if (v && !(n >= 40 && n <= 250)) toast("BPM must be 40-250"); }
    }
    setTimeout(() => renderLibList(), 0);   // shows the saved value (or puts back a rejected one)
    return;
  }
  if (!f.matches || !f.matches("[data-name], [data-field]")) return;
  const cancel = f.dataset.cancel; delete f.dataset.cancel;
  if (!cancel) {
    const v = (f.matches("[data-name]") ? f.textContent : f.value).trim();
    if (f.matches("[data-name]")) {
      const old = T.side ? ((cfg().sides || {})[T.side] || {}).name : padOf(T.bank, T.sel).name;
      if (v && v !== old) T.side ? setSide({ name: v }) : setPad({ name: v });
    } else if (f.dataset.field === "action") {
      const p = padOf(T.bank, T.sel), dj = JSON.parse(JSON.stringify(p.dj || {}));
      if (v !== ((dj[djApp()] || {}).action || "")) { dj[djApp()] = { ...(dj[djApp()] || {}), action: v }; setPad({ dj }); }
    } else if (f.dataset.field === "look") {
      if (v !== (padOf(T.bank, T.sel).look || "")) setPad({ look: v });
    }
  }
  if (cancel || renderPanel.pending) { panelKey = ""; setTimeout(render, 0); }   // Esc restores; apply updates held back while typing
});

// ─── Selects: audio out ───
document.addEventListener("change", e => {
  const s = e.target.closest("select[data-audio]");
  if (!s) return;
  const a = st().audio || {}, devs = a.devices || [];
  if (s.dataset.audio === "dev") {
    const d = devs.find(x => x.uid === s.value), ch = a.channels || [1, 2];
    const keep = d && ch[1] <= (d.outs || 2);
    post({ cmd: "audioOut", uid: s.value, channels: keep ? ch : [1, 2] });
  } else {
    const n = +s.value;
    post({ cmd: "audioOut", uid: a.deviceUID || "", channels: [n, n + 1] });
  }
  s.blur(); settle();
});

// ─── Volume: live while dragging (setVolume, ~20/s), shared by the panel slider and the mixer faders ───
function volumeSender(b, i) {
  let last = 0, timer = 0, val = null;
  const flush = () => { timer = 0; last = performance.now(); post({ cmd: "setVolume", bank: b, pad: i, volume: val }); };
  return {
    send(v) { val = v; if (timer) return; const wait = 50 - (performance.now() - last); if (wait <= 0) flush(); else timer = setTimeout(flush, wait); },
    end(v) { val = v; clearTimeout(timer); flush(); },
  };
}

// One idempotent "end" for pointer drags: pointerup, pointercancel, lostpointercapture or the window losing focus.
function onDragEnd(el, fn) {
  let done = false;
  const end = ev => {
    if (done) return; done = true;
    ["pointerup", "pointercancel", "lostpointercapture"].forEach(t => el.removeEventListener(t, end));
    window.removeEventListener("blur", end);
    fn(ev && ev.type === "pointerup");
  };
  ["pointerup", "pointercancel", "lostpointercapture"].forEach(t => el.addEventListener(t, end));
  window.addEventListener("blur", end);
  return end;
}
const capture = (el, id) => { try { el.setPointerCapture(id); } catch (_) {} };

// b5: drags must never leave a blue text highlight. Text only selects in real fields + the wizard log (CSS does the rest).
const EDITABLE = "input, textarea, select, [contenteditable]:not([contenteditable='false']), .wz-json";
const editable = t => { const el = t && (t.nodeType === 1 ? t : t.parentElement); return !!(el && el.closest && el.closest(EDITABLE)); };
// Never touches a field being edited, or text someone selected on purpose in the wizard log.
const clearSel = () => { if (typing()) return; try { const s = window.getSelection(); if (s && s.rangeCount && !editable(s.anchorNode)) s.removeAllRanges(); } catch (_) {} };
// Starting a drag: stop the browser's own selection, and still let a field being edited lose focus (it commits on blur).
const dragStartGuard = e => {
  if (editable(e.target)) return;
  e.preventDefault();
  if (typing() && !document.activeElement.contains(e.target)) document.activeElement.blur();
};
document.addEventListener("selectstart", e => { if (!editable(e.target)) e.preventDefault(); });

// Panel sliders: volume sends live; others send one setPad on release.
document.addEventListener("pointerdown", e => {
  const sl = e.target.closest(".panel .slider");
  if (!sl || e.button !== 0) return;
  e.preventDefault();
  busy++; sl.classList.add("drag"); capture(sl, e.pointerId);
  const valEl = sl.nextElementSibling, k = sl.dataset.k, unit = sl.dataset.unit;
  const vs = k === "volume" && !T.side ? volumeSender(T.bank, T.sel) : null;
  const at = x => { const r = sl.getBoundingClientRect(); return Math.round(clamp01((x - r.left) / r.width) * 100); };
  const show = v => { sl.querySelector(".fill").style.width = v + "%"; sl.querySelector(".thumb").style.left = v + "%"; if (valEl) valEl.textContent = unit === "dB" ? dB(v) : v + "%"; };
  let v = at(e.clientX); show(v); if (vs) vs.send(v);
  const move = ev => { v = at(ev.clientX); show(v); if (vs) vs.send(v); };
  sl.addEventListener("pointermove", move);
  onDragEnd(sl, () => {
    sl.removeEventListener("pointermove", move);
    sl.classList.remove("drag"); busy = Math.max(0, busy - 1);
    if (vs) { vs.end(v); settle(); }
    else if (T.side) setSide({ [k]: v }); else setPad({ [k]: v });
  });
});

// Mixer faders (vertical).
document.addEventListener("pointerdown", e => {
  const fd = e.target.closest(".mixer .fader");
  if (!fd || e.button !== 0) return;
  const ch = fd.closest(".ch"), i = +ch.dataset.i, b = bank;
  if (ch.classList.contains("na")) return;
  e.preventDefault();
  busy++; capture(fd, e.pointerId);
  const vs = volumeSender(b, i), label = ch.querySelector("span"), name = label.textContent;
  const at = y => { const r = fd.getBoundingClientRect(); return Math.round(clamp01((r.bottom - y) / r.height) * 100); };
  const show = v => { ch.style.setProperty("--v", v + "%"); label.textContent = dB(v); };
  // A plain click only selects the channel; the level changes once the pointer really moves.
  const y0 = e.clientY; let moved = false, v = 0;
  const move = ev => { if (!moved && Math.abs(ev.clientY - y0) <= 2) return; moved = true; v = at(ev.clientY); show(v); vs.send(v); };
  fd.addEventListener("pointermove", move);
  onDragEnd(fd, () => {
    fd.removeEventListener("pointermove", move);
    busy = Math.max(0, busy - 1); if (moved) vs.end(v); label.textContent = name;
    ch._dragged = moved; setTimeout(() => { ch._dragged = false; }, 0);
    $(".mixer")._k = ""; settle();
  });
});

// ─── Library drag → pad (pointer-based, so the native Finder-drop view can't swallow it) ───
let drag = null;
const card = $(".dragcard");
function dragTarget(x, y) {
  const el = document.elementFromPoint(x, y);
  const pad = el && el.closest(".pad");
  if (pad) return { pad: +pad.dataset.i, el: pad };
  const dz = el && el.closest("[data-dropzone]");
  if (dz && !T.side && T.sel != null && T.bank === bank) return { pad: T.sel, el: dz, zone: true };
  return null;
}
function markTarget(tg) {
  $$(".pad.droptarget").forEach(p => { if (!tg || p !== tg.el) { p.classList.remove("droptarget"); delete p.dataset.verb; } });
  $$("[data-dropzone].hot").forEach(z => { if (!tg || z !== tg.el) z.classList.remove("hot"); });
  if (tg) tg.el.classList.add(tg.zone ? "hot" : "droptarget");
}
function showCard(item, x, y, padIdx) {
  card.classList.remove("move");
  card.querySelector("b").textContent = "Drop to load";
  card.querySelector(".nm").textContent = item.name;
  card.querySelector(".sub").textContent = `${libLen(item)} · ${KIND_WORD[item.kind] || "sound"}${padIdx != null ? ` · pad ${padIdx + 1}` : ""}`;
  card.style.transform = `translate(${Math.round(x - 150)}px, ${Math.round(y - 70)}px)`;
  card.classList.add("show");
}
document.addEventListener("pointerdown", e => {
  if (!S || mode !== "load" || e.button !== 0 || wzOpen()) return;
  const li = e.target.closest(".li, .ib"); if (!li || e.target.closest(".prev, button, [data-ibbpm]")) return;
  if (e.target.matches("input") && e.target === document.activeElement) return;   // editing the name: no drag
  const ibx = li.classList.contains("ib") ? ibOf(li) : null;
  const item = ibx ? Object.assign({ inbox: true }, ibx) : libView[+li.dataset.k]; if (!item) return;
  if (drag) endLibDrag(false);
  dragStartGuard(e);
  capture(li, e.pointerId);
  drag = { item, li, x0: e.clientX, y0: e.clientY, on: false, tg: null, id: e.pointerId };
  window.addEventListener("pointermove", dragMove);
  window.addEventListener("pointerup", dragUp);
  window.addEventListener("pointercancel", dragCancel);
  window.addEventListener("blur", dragCancel);
  li.addEventListener("lostpointercapture", dragCancel);
});
function dragMove(e) {
  if (!drag || e.pointerId !== drag.id) return;
  if (!drag.on) {
    if (Math.hypot(e.clientX - drag.x0, e.clientY - drag.y0) < 5) return;
    drag.on = true; drag.li.classList.add("lifted"); document.body.classList.add("dragging");
    if (typing()) document.activeElement.blur();
    clearSel();
  }
  drag.tg = dragTarget(e.clientX, e.clientY);
  markTarget(drag.tg);
  showCard(drag.item, e.clientX, e.clientY, drag.tg ? drag.tg.pad : null);
}
function dragUp(e) { if (drag && e.pointerId === drag.id) endLibDrag(true); }
function dragCancel(e) { if (drag && (e.type === "blur" || e.pointerId === drag.id)) endLibDrag(false); }
function endLibDrag(drop) {
  window.removeEventListener("pointermove", dragMove);
  window.removeEventListener("pointerup", dragUp);
  window.removeEventListener("pointercancel", dragCancel);
  window.removeEventListener("blur", dragCancel);
  const d = drag; drag = null;
  if (d) d.li.removeEventListener("lostpointercapture", dragCancel);
  if (renderLibList.pending) setTimeout(renderLibList, 0);
  card.classList.remove("show"); document.body.classList.remove("dragging"); markTarget(null);
  if (!d) return;
  if (d.on) { clearSel(); liDragDone = true; setTimeout(() => { liDragDone = false; }, 0); }
  d.li.classList.remove("lifted");
  if (drop && d.on && d.tg) {
    if (d.item.inbox) { ibAssign(d.item, d.tg.pad); return; }
    post({ cmd: "loadToPad", device: DEV().id, bank, pad: d.tg.pad, path: d.item.path });
    selectPad(d.tg.pad);
    toast(`Loaded ${d.item.name} → pad ${d.tg.pad + 1}`);
  }
}

// ─── Drag pad → pad (Load, §6): move; full target = swap; Shift held at drop = copy. Hover a bank tab/bar = switch bank. ───
document.addEventListener("pointerdown", e => {
  if (!S || mode !== "load" || e.button !== 0 || wzOpen() || drag) return;
  if (pdrag) endPadDrag(null);
  const el = e.target.closest(".rig .pad"); if (!el) return;
  const i = +el.dataset.i; if (padOf(bank, i).type === "empty") return;
  dragStartGuard(e);
  pdrag = { i, b: bank, dev: DEV().id, el, x0: e.clientX, y0: e.clientY, on: false, tg: null, id: e.pointerId, shift: e.shiftKey, x: e.clientX, y: e.clientY };
  window.addEventListener("pointermove", padMove);
  window.addEventListener("pointerup", padUp);
  window.addEventListener("pointercancel", padCancel);
  window.addEventListener("blur", padCancel);
});
function padMove(e) {
  if (!pdrag || e.pointerId !== pdrag.id) return;
  if (!pdrag.on) {
    if (Math.hypot(e.clientX - pdrag.x0, e.clientY - pdrag.y0) < 6) return;
    pdrag.on = true; clearSel(); document.body.classList.add("dragging"); PADS[pdrag.i] && pdrag.b === bank && PADS[pdrag.i].el.classList.add("lifted");
  }
  pdrag.shift = e.shiftKey; pdrag.x = e.clientX; pdrag.y = e.clientY;
  const el = document.elementFromPoint(e.clientX, e.clientY);
  const bt = el && el.closest(".bank-tab, .rig .bar");
  if (bt && +bt.dataset.b !== bank) {
    if (pdrag.bt !== bt) { pdrag.bt = bt; clearTimeout(pdrag.bh); pdrag.bh = setTimeout(() => { if (pdrag && pdrag.bt === bt) { switchBank(+bt.dataset.b); padCard(); } }, 450); }
  } else { pdrag.bt = null; clearTimeout(pdrag.bh); }
  const pe = el && el.closest(".rig .pad"), ti = pe ? +pe.dataset.i : null;
  pdrag.tg = pe && !(ti === pdrag.i && bank === pdrag.b) ? { pad: ti, el: pe } : null;
  markTarget(pdrag.tg);
  padCard();
}
function padCard() {
  if (!pdrag || !pdrag.on) return;
  const p = padOf(pdrag.b, pdrag.i), tg = pdrag.tg, tp = tg ? padOf(bank, tg.pad) : null;
  const verb = pdrag.shift ? "Copy" : tp && tp.type !== "empty" ? "Swap" : "Move";
  card.classList.add("move");
  card.style.setProperty("--c", led(p.color));
  card.querySelector("b").textContent = verb;
  card.querySelector(".nm").textContent = p.name || "Pad";
  card.querySelector(".sub").textContent = tg
    ? `B${pdrag.b} pad ${pdrag.i + 1} → B${bank} pad ${tg.pad + 1}${verb === "Swap" ? ` · ${tp.name} comes back` : ""}`
    : "drop on a pad · Shift = copy";
  card.style.transform = `translate(${Math.round(pdrag.x + 14)}px, ${Math.round(pdrag.y - 34)}px)`;
  card.classList.add("show");
  if (tg) tg.el.dataset.verb = verb;
}
function padUp(e) { if (pdrag && e.pointerId === pdrag.id) endPadDrag(e); }
function padCancel(e) { if (pdrag && (e.type === "blur" || e.pointerId === pdrag.id)) endPadDrag(null); }
function endPadDrag(e) {
  window.removeEventListener("pointermove", padMove);
  window.removeEventListener("pointerup", padUp);
  window.removeEventListener("pointercancel", padCancel);
  window.removeEventListener("blur", padCancel);
  const d = pdrag; pdrag = null;
  if (!d) return;
  clearTimeout(d.bh);
  card.classList.remove("show", "move"); document.body.classList.remove("dragging"); markTarget(null);
  if (d.on) clearSel();
  $$(".rig .pad.lifted").forEach(p => p.classList.remove("lifted"));
  if (!d.on) return;
  padDragDone = true; setTimeout(() => { padDragDone = false; }, 0);
  if (!e || !d.tg) return;
  const copy = !!e.shiftKey, tp = padOf(bank, d.tg.pad), from = padOf(d.b, d.i);
  const swap = !copy && tp.type !== "empty";
  post({ cmd: "movePad", from: { device: d.dev, bank: d.b, pad: d.i }, to: { device: DEV().id, bank, pad: d.tg.pad }, copy });
  selectPad(d.tg.pad);
  toast(copy ? `Copied ${from.name} → pad ${d.tg.pad + 1}` : swap ? `Swapped ${from.name} ⇄ ${tp.name}` : `Moved ${from.name} → pad ${d.tg.pad + 1}`);
}
["keydown", "keyup"].forEach(t => document.addEventListener(t, e => { if (pdrag && pdrag.on && e.key === "Shift") { pdrag.shift = t === "keydown"; padCard(); } }));

// ─── Errors: never fail silently ───
function showError(msg) {
  console.error("openpad:", msg);
  const now = performance.now(), m = String(msg);
  if (m === showError.last && now - showError.t < 10000) return;   // a 15 Hz error must not spam
  showError.last = m; showError.t = now;
  toast("Something went wrong · " + m.slice(0, 80), 4000);
}
window.addEventListener("error", e => showError(e.message));
window.addEventListener("unhandledrejection", e => showError(e.reason && e.reason.message || e.reason));
$(".panel .scroll").innerHTML = `<div class="note"><strong>Waiting for the app…</strong> The editor fills in when the app sends its state.</div>`;
setTimeout(() => { if (!S) $(".panel .scroll").innerHTML = `<div class="note"><strong>No state from the app.</strong> Quit and reopen OpenPad. (In a browser, open <em>ui/index.html?dev</em> through a local server.)</div>`; }, 4000);

// ─── Native API ───
window.openpad = {
  post: m => post(m),   // v0.8: saveload.js / share.js send through the same bridge
  update(state) {
    if (!state || !state.config) { showError("bad state from app (no config)"); return; }
    const first = !S;
    S = state;
    // Device switch (§3): bank, selection and the drawn controller follow the shown device.
    const did = DEV().id, devChanged = devShown !== null && devShown !== did;
    if (devChanged) {
      if (pdrag) endPadDrag(null);
      if (drag) endLibDrag(false);
      if (L) L = Object.assign({}, L, { pads: {}, levels: {} });   // the old device's states must not show on the new one
      if (preview) { post({ cmd: "previewStop" }); preview = null; clearTimeout(togglePreview.h); }
      bank = Math.max(1, +state.bank || 1); sel = 0; side = null; panelKey = "";
    }
    devShown = did;
    if (sel != null && sel >= NP()) sel = 0;
    // Right after a bank/mode click, an update already in flight may carry the old value: skip it for 400 ms,
    // then re-check (so a real native change in that window still wins).
    if (state.bank >= 1 && state.bank <= Math.max(1, banks().length) && state.bank !== bank) {
      if (first || performance.now() - bankClick > 400) bank = state.bank; else recheck();
    }
    const um = (cfg().ui || {}).mode;
    if ((um === "perform" || um === "load" || um === "lights") && (first || um !== lastUiMode)) {
      if (first || performance.now() - modeClick > 400) { mode = um; lastUiMode = um; } else recheck();
    }
    if (sel == null && side == null) sel = 0;
    if (renderPanel.pending && !busy && !typing()) panelKey = "";
    if (first) { renderLib(); if (Q.has("drag")) setTimeout(fakeDrag, 0); }
    try { if (SY()) SY().onUpdate(S); } catch (e) { showError(e && e.message || e); }   // v0.4 sync.js (before render: the clock chip reads it)
    render();
    if (window.Edit) try { Edit.onUpdate(); } catch (e) { console.error("openpad: edit.onUpdate", e); }   // v0.5: pad.edit / deckKey changed: the editor redraws itself
    if (libTab === "Inbox") renderLibList();   // "→ Pad N" follows the selected pad
    try { const w = WZ(); if (w && w.onUpdate) w.onUpdate(S); } catch (e) { console.error("openpad: wizards.onUpdate", e); }
    try { const X = window.OpenPadLights; if (X && X.onUpdate) X.onUpdate(S); } catch (e) { console.error("openpad: lights.onUpdate", e); }   // v0.9
  },
  live(frame) {
    if (!frame || typeof frame !== "object") return;
    L = frame;
    if (!S) return;
    try { if (SY()) SY().onLive(L); } catch (e) { showError("sync: " + (e && e.message || e)); }   // v0.4: its own try, so a bad djay frame never stops the pads
    try { applyLive(); } catch (e) { showError(e && e.message || e); }
  },
  library(lib) {
    if (!lib || typeof lib !== "object") return;
    const before = LIB ? inboxItems().length : null;
    LIB = { folder: lib.folder || "", fallback: !!lib.fallback, items: Array.isArray(lib.items) ? lib.items : [], inbox: Array.isArray(lib.inbox) ? lib.inbox : [],
      aliases: lib.aliases && typeof lib.aliases === "object" ? lib.aliases : {}, autotag: lib.autotag && typeof lib.autotag === "object" ? lib.autotag : null,
      saved: Array.isArray(lib.saved) ? lib.saved : [] };   // v0.7 §6
    if (TE() && TE().isOpen) { const p = TE().path; TE().onItem(LIB.fallback ? null : LIB.items.find(x => x.path === p) || null); }
    if (preview && !(preview.id != null ? LIB.inbox.some(x => x.id === preview.id) : LIB.items.some(x => x.path === preview.path))) { preview = null; clearTimeout(togglePreview.h); }
    if (before != null && LIB.inbox.length > before && mode === "load" && !libQ) libTab = "Inbox";   // files just dropped: show them
    const box = $(".lib .lib-list"), top = box ? box.scrollTop : 0;
    renderLib();
    if (box && box.scrollTop !== top) box.scrollTop = top;   // b9: a refreshed list keeps its scroll spot
  },
  event(ev) {
    if (!ev) return;
    try { const w = WZ(); if (w && w.onEvent && w.onEvent(ev) === true) return; } catch (e) { console.error("openpad: wizards.onEvent", e); }
    try { const X = window.OpenPadLights; if (X && X.onEvent) X.onEvent(ev); } catch (e) { console.error("openpad: lights.onEvent", e); }   // v0.9 show bursts, tilt
    if (ev.kind === "tilt") return;
    const other = ev.device != null && S && ev.device !== DEV().id;   // §3: hit/side gain device; only the shown device flashes
    if (ev.kind === "hit") {
      const P = PADS[Number(ev.pad)];
      if (P && !other && (ev.bank === bank || ev.bank == null)) press(P.el, ev.down !== false);
    } else if (ev.kind === "side") {
      if (!other) press([...rig.querySelectorAll(".side")].find(el => el.dataset.s === String(ev.key)), ev.down !== false);
    } else if (ev.kind === "inbox") {
      if (ev.text) toast(ev.text);
      if (ev.show && mode === "load") { libTab = "Inbox"; renderLib(); }
    } else if (ev.kind === "midi") {
      log(ev.text || "");
    } else if (ev.kind === "editInfo") {
      if (window.Edit) try { Edit.onInfo(ev); } catch (e) { console.error("openpad: edit.onInfo", e); }
    } else if (ev.kind === "rescanned") {   // b9: the answer to Rescan / ⌘R
      if (rescanning) { clearTimeout(rescanning); rescanning = null; renderLib(); }
      toast(plural(+ev.count || 0, "sound") + (ev.fallback ? " · using the built-in sounds" : ""));
    } else if (ev.kind === "tagged") {   // v0.7: answer to tagSet
      if (TE()) TE().onEvent(ev); else if (ev.ok === false) toast("Couldn't save the tags · " + String(ev.error || "").slice(0, 80), 4000);
    } else if (ev.kind === "bankLoaded") {   // v0.7: answer to loadBank → toast with Undo
      toastUndo(`Loaded ${+ev.count || 0} on bank ${+ev.bank || ""}`);
    } else if (ev.kind === "toast" && /^Loaded \d+/.test(ev.text || "") && $(".toast").classList.contains("act")) {
      toastUndo(ev.text);   // native's "Loaded n (of m) on bank b" keeps the Undo button
    } else if (ev.kind === "deviceCheck") {   // v0.8 untested chip → "Check it now": watch MIDI in while pressing every pad
      if (mode !== "load") setMode("load");
      setDrawer("midi");
      toast("Press each pad and knob · it should light up in the same spot here", 6000, "bottom");
    } else if (ev.kind === "toast") {
      toast(ev.text || "", ev.pos === "bottom" ? 1500 : undefined, ev.pos);   // v0.4: section actions sit above the Now strip 
    }
  },
  padAt(x, y) {
    const el = document.elementFromPoint(x, y);
    const p = el && el.closest(".rig .pad");
    return p ? +p.dataset.i : -1;
  },
  // §4 Finder drops: where would a drop at (x, y) go? Pads only in Load (also the empty-pad drop zone in the panel).
  // The library (any tab) = the Inbox. Anywhere else = null (native adds to the Inbox + toast).
  dropTarget(x, y, count) {
    const el = document.elementFromPoint(x, y); if (!el) return null;
    if (mode === "load" && S && (+count || 1) <= 1) {   // several files never land on one pad: they go to the Inbox
      const tg = dragTarget(x, y);
      if (tg && tg.pad != null && tg.pad < NP()) return { kind: "pad", pad: tg.pad };
    }
    if (el.closest(".lib")) return { kind: "inbox" };
    return null;
  },
  // While Finder files hover (native calls it on every move; dropHover(null) on exit/drop): lime ring + card.
  dropHover(x, y, name, count) {
    const lib = $(".lib");
    if (x == null) { markTarget(null); card.classList.remove("show"); lib.classList.remove("hot"); clearSel(); return null; }
    const n = Math.max(1, +count || 1), tg = window.openpad.dropTarget(x, y, 1);
    const toPad = tg && tg.kind === "pad" && n === 1;
    markTarget(toPad ? dragTarget(x, y) : null);
    lib.classList.toggle("hot", !!tg && (tg.kind === "inbox" || tg.kind === "pad" && n > 1));
    showCard({ name: n > 1 ? `${n} files` : (name || "Sound file"), kind: "sound", dur: null }, x, y, toPad ? tg.pad : null);
    if (!toPad) card.querySelector("b").textContent = "Add to Inbox";
    card.querySelector(".sub").textContent = toPad ? `from Finder · pad ${tg.pad + 1}` : n > 1 && tg && tg.kind === "pad" ? "several files go to the Inbox" : "from Finder · sort them in the Inbox";
    return tg;
  },
};

function recheck() {
  clearTimeout(recheck.h);
  recheck.h = setTimeout(() => {
    if (!S) return;
    let changed = false;
    if (S.bank >= 1 && S.bank <= Math.max(1, banks().length) && S.bank !== bank && performance.now() - bankClick > 400) { bank = S.bank; changed = true; }
    const um = (cfg().ui || {}).mode;
    if ((um === "perform" || um === "load" || um === "lights") && um !== mode && performance.now() - modeClick > 400) { mode = um; lastUiMode = um; changed = true; }
    if (changed) { panelKey = ""; render(); }
  }, 450);
}

// ?drag: freeze a drag in progress for screenshots (row 1 lifted, card over pad N).
function fakeDrag() {
  let tries = 0;
  const go = () => {
    if (mode !== "load") return;
    const li = $(".lib .li"); if (!li) { if (++tries < 60) setTimeout(go, 50); return; }
    const i = Q.get("drag") ? +Q.get("drag") : 15, pad = PADS[i] && PADS[i].el; if (!pad) return;
    const r = pad.getBoundingClientRect(), item = libView[0];
    li.classList.add("lifted"); pad.classList.add("droptarget");
    showCard(item, r.left + r.width * .25, r.top + r.height * .1, i);
  };
  go();
}

// view: URL wins, then last used. Drawer: URL, then last used.
let v0 = Q.get("view"); try { v0 = v0 || localStorage.getItem("openpad.view"); } catch (_) {}
if (v0 === "angle" || v0 === "flat") setView(v0);
drawer = Q.get("drawer") === "midi" ? "midi" : "mixer";   // v0.3: Load always opens on the Bank mixer
renderMode();

// v0.5 hook: the helpers edit.js needs (app.js is an IIFE)
window.OpenPadApp = { post, toast, esc, led, padOf, stateOf, st: () => (S && S.status) || {}, bpm: () => +linkNow().bpm || 0,
  get bank() { return bank; }, get sel() { return sel; }, get mode() { return mode; }, get dev() { return S ? DEV().id : null; }, get live() { return L; },
  get device() { return S ? DEV() : null; } };

post({ cmd: "ready" });
})();
