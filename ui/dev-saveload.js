// Dev mode only (ui/index.html?dev): fakes the engine side of Save / Load + Export (piece E).
// Adds S.store to every state push and registers handlers into window.__devBridge.handlers:
// storeList storeSave storeLoad storeRename storeDelete setAutoload exportInfo exportItem communityShare importPick.
// Test hooks (window.__devSL): sent[] (every command), next = "cancel" | "fail" (the next exportItem answer), dirty(bool), push().
(() => {
"use strict";
if (!new URLSearchParams(location.search).has("dev")) return;
const DB = () => window.__devBridge;
if (!DB()) return;

const clone = o => JSON.parse(JSON.stringify(o));
const now = new Date(), at = (daysAgo, h, m) => { const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - daysAgo, h, m); return d.toISOString(); };
const slug = s => String(s).toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || "untitled";
const MF = { device: "mf3d", deviceName: "Midi Fighter 3D" };

const X = {
  layout: [
    { id: "party-starter", name: "Party Starter", ...MF, created: at(20, 10, 0), modified: new Date(Date.now() - 40 * 60e3).toISOString(), banks: 4, pads: 52, sounds: 41, audioBytes: 212e6, colors: ["gold", "purple", "amber", "white"] },
    { id: "raffle-night", name: "Raffle Night", ...MF, created: at(9, 9, 0), modified: at(1, 21, 5), banks: 3, pads: 38, sounds: 30, audioBytes: 96e6, colors: ["pink", "cyan", "gold", "off"] },
    { id: "warm-up-hour", name: "Warm-up Hour", ...MF, created: at(8, 9, 0), modified: at(4, 18, 30), banks: 2, pads: 24, sounds: 20, audioBytes: 140e6, colors: ["green", "blue"] },
    { id: "crowd-cheer-set", name: "Crowd Cheer Set", device: "korg-nanopad2", deviceName: "Korg nanoPAD2", created: at(12, 9, 0), modified: at(9, 12, 0), banks: 2, pads: 16, sounds: 16, audioBytes: 22e6, colors: ["orange", "red"] },
    { id: "sound-board-basics", name: "Sound Board Basics", ...MF, created: at(16, 9, 0), modified: at(16, 9, 30), banks: 1, pads: 16, sounds: 16, audioBytes: 9e6, colors: ["gold"] },
  ],
  mapping: [
    { id: "mf3d-party", name: "My MF3D — party", ...MF, created: at(6, 9, 0), modified: new Date(Date.now() - 90 * 60e3).toISOString(), summary: "side: bank up/down, stop all, tap tempo · 8 buttons", sides: 8, knobs: 0 },
    { id: "mf3d-karaoke", name: "My MF3D — karaoke", ...MF, created: at(5, 9, 0), modified: at(3, 20, 0), summary: "side: mute, stop all, blackout · 8 buttons", sides: 8, knobs: 0 },
    { id: "tempopad-basic", name: "TempoPAD — basic", device: "synido-tempopad", deviceName: "Synido TempoPAD", verified: true, created: at(10, 9, 0), modified: at(10, 9, 0), summary: "4 buttons: bank, stop all", sides: 4, knobs: 0 },
    { id: "mpd218-knobs", name: "MPD218 — knobs to volume", device: "akai-mpd218", deviceName: "Akai MPD218", verified: false, created: at(7, 9, 0), modified: at(7, 9, 0), summary: "6 knobs: master, bank 1–4, pad", sides: 0, knobs: 6 },
  ],
};
const STORE = {
  layout: { id: "party-starter", name: "Party Starter", dirty: true, changedPads: 2 },
  mapping: { id: "mf3d-party", name: "My MF3D — party", dirty: false, autoload: true, lastMapping: "mf3d-party" },
};
const T = window.__devSL = { sent: [], next: null, X, STORE,
  dirty(on, what = "layout") { STORE[what].dirty = !!on; if (what === "layout") STORE.layout.changedPads = on ? 2 : 0; push(); },
  push };

function push() { DB().send(); }
const ev = e => DB().ev(e);
const newest = a => a.slice().sort((p, q) => new Date(q.modified) - new Date(p.modified));
const list = what => {
  if (what === "device") return [{ id: "mf3d", name: "Midi Fighter 3D", device: "mf3d", deviceName: "Midi Fighter 3D", verified: true, created: at(30, 9, 0), modified: at(30, 9, 0) }];
  return newest(X[what] || []).map(clone);
};
const sendList = what => ev({ kind: "store", what, items: list(what) });
const rec = m => T.sent.push(clone(m));

// S.store on every state (in place, so any wrapper order works)
function wrapUpdate() {
  const o = window.openpad;
  if (!o || o.__devsl) return !!o;
  const u = o.update;
  if (typeof u !== "function") return false;
  o.update = function (s) { if (s && typeof s === "object") s.store = clone(STORE); return u.apply(this, arguments); };
  o.__devsl = true;
  return true;
}
// The dev bridge sends its first state after boot, so S.store rides along once the wrapper is on.
if (!wrapUpdate()) { const later = () => { wrapUpdate(); }; if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", later); else setTimeout(later, 0); }

Object.assign(DB().handlers, {
  storeList(m) { rec(m); sendList(m.what); },
  storeSave(m) {
    rec(m);
    const a = X[m.what]; if (!a) return;
    let it = m.id ? a.find(x => x.id === m.id) : null;
    const t = new Date().toISOString();
    if (it) { it.modified = t; if (m.name) it.name = m.name; }
    else {
      let id = slug(m.name), k = 2; while (a.some(x => x.id === id)) id = `${slug(m.name)}-${k++}`;
      const base = m.what === "layout" ? { banks: 4, pads: 52, sounds: 41, audioBytes: 212e6, colors: ["gold", "purple", "amber", "white"] } : { summary: "side: bank up/down, stop all · 8 buttons", sides: 8, knobs: 0 };
      it = { id, name: m.name, ...MF, created: t, modified: t, ...base }; a.push(it);
    }
    Object.assign(STORE[m.what], { id: it.id, name: it.name, dirty: false }); if (m.what === "layout") STORE.layout.changedPads = 0;
    ev({ kind: "stored", what: m.what, id: it.id, name: it.name });
    sendList(m.what);
    ev({ kind: "toast", text: `Saved ${it.name}` });
    push();
  },
  storeLoad(m) {
    rec(m);
    if (m.what === "mapping" && m.id === "__default") Object.assign(STORE.mapping, { id: "__default", name: "Default", dirty: false, autoload: false, lastMapping: "__default" });
    else {
      const it = (X[m.what] || []).find(x => x.id === m.id); if (!it) return;
      Object.assign(STORE[m.what], { id: it.id, name: it.name, dirty: false });
      if (m.what === "layout") STORE.layout.changedPads = 0; else { STORE.mapping.autoload = true; STORE.mapping.lastMapping = it.id; }
    }
    ev({ kind: "toast", text: `Loaded ${STORE[m.what].name}` });
    push();
  },
  storeRename(m) {
    rec(m);
    const it = (X[m.what] || []).find(x => x.id === m.id); if (!it) return;
    it.name = m.name; it.modified = new Date().toISOString();
    if (STORE[m.what].id === m.id) STORE[m.what].name = m.name;
    sendList(m.what); push();
  },
  storeDelete(m) {
    rec(m);
    const a = X[m.what]; if (!a) return;
    const i = a.findIndex(x => x.id === m.id); if (i < 0) return;
    const [it] = a.splice(i, 1);
    if (STORE[m.what].id === m.id) Object.assign(STORE[m.what], { id: null, name: null, dirty: false, changedPads: 0 });   // like the engine: nothing loaded any more
    sendList(m.what);
    ev({ kind: "toast", text: `Moved ${it.name} to OpenPad's trash` });
    push();
  },
  setAutoload(m) { rec(m); STORE.mapping.lastMapping = m.id; STORE.mapping.autoload = STORE.mapping.id === m.id; push(); },
  exportInfo(m) {
    rec(m);
    const what = m.what;
    let it = m.id ? (X[what] || []).find(x => x.id === m.id) : null;
    if (what === "device") it = { id: m.id, name: "Midi Fighter 3D" };
    if (!it && what === "layout" && m.id == null) it = Object.assign({}, X.layout[0], { name: STORE.layout.name || "Untitled" });
    if (!it && what === "mapping" && m.id == null) it = { name: "Default", sides: 8, knobs: 0 };
    if (!it) { ev({ kind: "exportInfo", what, id: m.id ?? null, missing: true }); return; }
    const bytes = 2000 + (it.pads ?? 64) * 450 + (it.sounds ?? 0) * 220;
    ev({ kind: "exportInfo", what, id: m.id ?? null, name: it.name, bytes, fileName: `${slug(it.name)}.openpad`,
      banks: it.banks ?? 4, pads: it.pads ?? 64, sounds: it.sounds ?? 0, audioBytes: it.audioBytes ?? 0,
      device: it.deviceName || "Midi Fighter 3D", padsPerBank: 16, sides: it.sides ?? 8, knobs: it.knobs ?? 0 });
  },
  exportItem(m) {
    rec(m);
    const n = T.next; T.next = null;
    if (n === "cancel") ev({ kind: "exported", ok: false, cancelled: true });
    else if (n === "fail") ev({ kind: "exported", ok: false, error: "disk full" });
    else ev({ kind: "exported", ok: true, path: `/Users/you/Desktop/${slug(m.name)}.openpad` });
  },
  communityShare(m) { rec(m); ev({ kind: "toast", text: "Opened GitHub in your browser · add the file there" }); },
  importPick(m) { rec(m); ev({ kind: "toast", text: "(dev) the Open panel would show here" }); },
});
})();
