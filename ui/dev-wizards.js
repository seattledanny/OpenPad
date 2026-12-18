// Dev mode only (ui/index.html?dev): fakes the native side of the wizards. Loaded by wizards.js.
// Fakes: learn sources + presses, ledShow echo, setLedColor/Levels, learnProbe log, learnSave reply.
// Keys while Learn is open (a fake "Synido TempoPad P16", 4x4, Key mode notes 36-51 from the bottom-left):
//   1 2 3 4 / 5 6 7 8 / 9 0 q w / e r t y = pads row by row (top-left first)   a = press all pads in order
//   v b n m = bank 1-4 buttons (cc 110-113; banks shift notes +16)           s d f = side buttons (cc 20-22)
//   x = press on the other source (Midi Fighter 3D)                           every press sends note-on then note-off
(() => {
if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.openpad) return;
const H = window.webkit.messageHandlers.openpad, realPost = H.postMessage.bind(H);
const SOURCES = ["Synido TempoPad P16", "Midi Fighter 3D", "IAC Driver Bus 1"];
const DEVICES = [
  { id: "mf3d", name: "Midi Fighter 3D", profile: "mf3d", connected: true, port: "Midi Fighter 3D", grid: { rows: 4, cols: 4 }, view: "mf3d",
    led: "mf3d", ring: true, banks: 4, bankMode: "noteOffset", sides: [], learned: true, hwBank: 1,
    palette: { off: 0, red: 15, orange: 27, amber: 27, gold: 41, lime: 51, green: 63, cyan: 75, blue: 87, purple: 99, pink: 111, white: 124 } },
  { id: "synido-tempopad", name: "Synido TempoPAD", profile: "synido-tempopad", connected: true, port: "Synido TempoPad P16", grid: { rows: 4, cols: 4 },
    view: "grid", led: "none", ring: false, banks: 1, bankMode: "none", sides: [], learned: false, hwBank: 1, palette: {} },
];
const X = { learn: null, ledShow: null, devices: DEVICES.map(d => ({ ...d })), cfg: { mf3d: { ledMap: {}, ledLevels: { dim: 22, bright: 33 } } } };
const log = [];
let last = null, bankOff = 0;

const W = () => window.OpenPadWizards;
const ev = e => { const w = W(); if (w) w.onEvent(e); };
function push() { const w = W(); if (w) w.onUpdate(last || {}); }

window.__devWizards = {
  log, X,
  merge(s) {
    s = { ...(s || {}) };
    s.device = s.device || "mf3d";
    if (!s.devices) s.devices = X.devices;
    s.learn = X.learn; s.ledShow = X.ledShow;
    s.config = { ...(s.config || {}) };
    if (!s.config.devices) s.config.devices = Object.entries(X.cfg).map(([id, v]) => ({ id, ...v }));
    return s;
  },
  press, sources: SOURCES,
};

// Capture the dev-bridge state (window.openpad is defined by app.js; wrap it once it exists).
(function hook(n = 0) {
  if (!window.openpad || !window.openpad.update) return n < 200 ? setTimeout(() => hook(n + 1), 50) : console.warn("[dev-wizards] no window.openpad");
  const orig = window.openpad.update;
  window.openpad.update = s => { last = s; orig(s); push(); };   // onUpdate is idempotent; fine if app.js also calls it
  push();
})();

const handlers = {
  ledShow(m) { X.ledShow = { device: m.device, until: Date.now() + 60000 }; push(); },
  ledShowEnd() { X.ledShow = null; push(); },
  setLedColor(m) { (X.cfg[m.device] = X.cfg[m.device] || { ledMap: {} }).ledMap[m.color] = m.velocity;
    const d = X.devices.find(x => x.id === m.device); if (d) d.palette = { ...d.palette, [m.color]: m.velocity }; push(); },
  setLedLevels(m) { (X.cfg[m.device] = X.cfg[m.device] || { ledMap: {} }).ledLevels = { dim: m.dim, bright: m.bright }; push(); },
  learnStart() { X.learn = { active: true, sources: SOURCES.slice(0, 1) }; push();
    setTimeout(() => { if (X.learn) { X.learn.sources = SOURCES.slice(); push(); } }, 600); },
  learnStop() { X.learn = null; bankOff = 0; push(); },
  learnProbe() {},
  learnSave(m) {
    const p = m.profile, path = `/Volumes/DJ/Library/Application Support/OpenPad/profiles/${p.id}.json`;
    setTimeout(() => {
      if (m.addDevice && !X.devices.some(d => d.id === p.id))
        X.devices.push({ id: p.id, name: p.name, profile: p.id, connected: true, port: p.match[0], grid: p.grid, view: "grid", led: p.led.type,
          ring: false, banks: p.banks.count, bankMode: p.banks.mode, sides: p.sides.map(s => ({ key: s.key, label: s.label })), learned: true, hwBank: 1,
          palette: p.led.palette || {} });
      ev({ kind: "learnSaved", id: p.id, path });
      push();
    }, 350);
  },
};
H.postMessage = msg => {
  log.push(msg);
  if (handlers[msg.cmd]) { console.log("[dev-wizards] →", JSON.stringify(msg)); setTimeout(() => handlers[msg.cmd](msg), 0); return; }
  realPost(msg);
};

// ─── fake presses ───
const KEYS = "1234567890qwerty";
const noteOf = i => { const r = Math.floor(i / 4), c = i % 4; return 36 + (3 - r) * 4 + c; };   // bottom-left = 36
function send(source, type, ch, d1, d2) { if (X.learn) ev({ kind: "learn", source, type, ch, d1, d2 }); }
function press(i, source = SOURCES[0]) {
  const n = noteOf(i) + bankOff;
  send(source, "on", 1, n, 100);
  setTimeout(() => send(source, "off", 1, n, 0), 120);
}
function cc(n, source = SOURCES[0]) { send(source, "cc", 1, n, 127); setTimeout(() => send(source, "cc", 1, n, 0), 120); }
window.addEventListener("keydown", e => {
  if (!X.learn || e.metaKey || e.ctrlKey || /INPUT|TEXTAREA/.test((e.target && e.target.tagName) || "")) return;
  const k = e.key.toLowerCase(), i = KEYS.indexOf(k);
  if (i >= 0) press(i);
  else if ("vbnm".includes(k) && k.length === 1) { const b = "vbnm".indexOf(k); bankOff = 16 * b; cc(110 + b); }
  else if ("sdf".includes(k) && k.length === 1) cc(20 + "sdf".indexOf(k));
  else if (k === "x") send(SOURCES[1], "on", 3, 39, 127);
  else if (k === "a") for (let j = 0; j < 16; j++) setTimeout(() => press(j), j * 180);
});
console.log("[dev-wizards] ready. Learn keys: 1-9 0 q-y pads, a all, v b n m banks, s d f sides, x other source");
})();
