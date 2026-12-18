// Dev mode only (ui/index.html?dev): fakes the engine side of share.js (piece E) and the 5b profile badges.
// Load after dev-bridge.js (before or after app.js both work). Without ?dev, or inside the real app, it does nothing.
// Fakes: state.profiles (verified flags), devices[].verified/sources (the TempoPAD is untested), state.store,
//   communityIndex (6 items; &shoffline = offline list), communityAdd (device → importConfirm first; layout → imported),
//   importFile, layoutFindSound / layoutSetSound → layoutSound, storeLoad / storeDelete, deviceCheck / deviceVerify, openUrl.
// Test hooks: window.__devShare = { sent, importLayout(), importConfirm(), askMapping(), community(over), ver }.
// Generic names only.
(() => {
const Q = new URLSearchParams(location.search);
if (!Q.has("dev")) return;
const B = window.__devBridge;
if (!B || !B.handlers) return;            // the real app (or no dev bridge): nothing to fake
const ev = e => window.openpad && window.openpad.event(e);
const sent = [];
const VER = { mf3d: true, tempopad: false, "tempopad-2": false };
const SRC = { tempopad: ["https://example.com/charts/tempopad-midi-chart.pdf", "https://example.com/tempopad/manual"] };
const PROFILES = [
  { id: "akai-mpd218", name: "Akai MPD218", verified: false, pads: 16, knobs: 6, banks: 3, note: "16 pads · 6 knobs · 3 banks", sources: ["https://example.com/charts/mpd218.pdf"] },
  { id: "korg-nanopad2", name: "Korg nanoPAD2", verified: false, pads: 16, banks: 1, note: "16 pads · X-Y pad passes through", sources: [] },
  { id: "mf3d", name: "Midi Fighter 3D", verified: true, pads: 16, banks: 4, note: "16 pads · 6 side buttons · 4 banks", sources: [] },
  { id: "synido-tempopad", name: "Synido TempoPAD", verified: false, pads: 16, banks: 1, note: "16 pads · 4 x 4 grid", sources: [] },
];
const store = { layout: { id: "party-starter", name: "Party Starter", dirty: true, changedPads: 2 }, mapping: { id: "my-mf3d-party", name: "MF3D party sides", dirty: false, autoload: true } };

// "Plugged in now" in the Add-controller list: pretend an MPD218 is on USB too.
// dev-wizards.js may load after this file (wizards.js pulls it in): add the port once it's there.
(function addPort(n) {
  const W = window.__devWizards;
  if (W && Array.isArray(W.sources)) { if (!W.sources.includes("MPD218 Port A")) W.sources.unshift("MPD218 Port A"); return; }
  if (n < 60) setTimeout(() => addPort(n + 1), 50); else console.warn("[dev-share] dev-wizards never loaded: no MPD218 port");
})(0);

function inject(s) {
  if (!s || typeof s !== "object") return;
  s.profiles = PROFILES.map(p => ({ ...p }));
  s.store = JSON.parse(JSON.stringify(store));
  for (const d of s.devices || []) {
    d.verified = VER[d.id] !== false;
    d.sources = SRC[d.id] ? SRC[d.id].slice() : [];
    d.profileName = d.profile === "synido-tempopad" ? "Synido TempoPAD" : d.name;
  }
}
(function hook(n = 0) {
  const op = window.openpad;
  if (!op || typeof op.update !== "function") { if (n < 200) setTimeout(() => hook(n + 1), 50); return; }
  if (op.__devShare) return;
  const u = op.update;
  op.update = function (s) { inject(s); return u.apply(this, arguments); };   // in place, so every wrapper sees it
  op.__devShare = true;
  B.send();
})();

// ─── fake data ───
const S16 = [
  ["air-horn-2", "Air Horn 2", "sfx", "horn", 1.2, 0, "/Sounds/Drops/air-horn-2.wav", "name"],
  ["crowd-cheer", "Crowd Cheer", "sfx", "cheer", 3.4, 0, "/Sounds/Crowd/crowd-cheer-big.wav", "tags"],
  ["drum-roll-long", "Drum Roll Long", "sfx", "roll", 4.0, 0, null, "missing"],
  ["rimshot", "Rimshot", "sfx", "drum", 0.4, 0, "/Sounds/Drums/rimshot.wav", "name"],
  ["winner-sting", "Winner Sting", "sting", "fanfare", 0, 120, null, "missing"],
  ["ticket-spin", "Ticket Spin Loop", "loop", "spin", 0, 120, null, "missing"],
  ["applause-short", "Applause Short", "sfx", "applause", 2.1, 0, "/Sounds/Crowd/applause-short.wav", "name"],
  ["count-in", "Crowd Count In", "voice", "count", 3, 0, "/Sounds/Voice/count-in-crowd.wav", "tags"],
  ["buzzer", "Buzzer", "sfx", "buzzer", 0.8, 0, "/Sounds/Drops/buzzer.wav", "name"],
  ["cheer-2", "Cheer 2", "sfx", "cheer", 2.6, 0, "/Sounds/Crowd/cheer-2.wav", "name"],
  ["whoosh", "Whoosh", "sfx", "whoosh", 1.0, 0, "/Sounds/Drops/whoosh.wav", "file"],
  ["bell", "Bell", "sfx", "bell", 1.5, 0, "/Sounds/Drops/bell.wav", "name"],
  ["kick", "Kick", "drum", "kick", 0.3, 0, "/Sounds/Drums/kick.wav", "builtin"],
  ["clap", "Clap", "drum", "clap", 0.4, 0, "/Sounds/Drums/clap.wav", "builtin"],
  ["hat", "Hat", "drum", "hat", 0.2, 0, "/Sounds/Drums/hat.wav", "tags"],
  ["stop", "Stop", "sfx", "stop", 0.6, 0, "/Sounds/Drops/stop.wav", "name"],
];
const COL = ["gold", "gold", "gold", "gold", "pink", "pink", "pink", "pink", "cyan", "cyan", "cyan", "cyan", "purple", "purple", "purple", "purple"];
function layoutEvent(id = "raffle-night", name = "Raffle Night") {
  return { kind: "imported", ok: true, what: "layout", id, name, file: `${id}.openpad`, hasSounds: false, warnings: [], device: "Midi Fighter 3D", grid: { rows: 4, cols: 4 },
    banks: [{ name: "Raffle", color: "gold" }, { name: "Prizes", color: "pink" }, { name: "Music", color: "cyan" }],
    sounds: S16.map(([sound, nm, type, tag, dur, bpm, path, how], i) => ({
      sound, name: nm, info: { type, tags: [tag], dur, bpm: bpm || undefined, bars: bpm ? (type === "loop" ? 4 : 2) : undefined },
      pads: i < 4 ? [[1, i], [2, i + 4]] : [[1, i]], bankColor: COL[i], path, how, score: path ? .9 : 0,
      ...(path && how !== "builtin" ? { fileName: path.split("/").pop() } : {}) })) };
}
const COMMUNITY = [
  { kind: "layout", id: "layouts/party-starter", name: "Party Starter", device: "mf3d", deviceName: "Midi Fighter 3D", author: "pad-crew", verified: true, hasSounds: true, sizeBytes: 18e6,
    colors: COL.map((c, i) => ["gold", "pink", "cyan", "purple"][i >> 2]), tags: ["party", "hype"] },
  { kind: "layout", id: "layouts/raffle-night", name: "Raffle Night", device: "mf3d", deviceName: "Midi Fighter 3D", author: "lowend", verified: true, hasSounds: false,
    colors: [..."gggggg"].map(() => "gold").concat([..."pppppp"].map(() => "pink"), ["cyan", "cyan", "cyan", "cyan"]), tags: ["raffle", "event"] },
  { kind: "device", id: "devices/akai-mpd218", name: "Akai MPD218", device: "akai-mpd218", deviceName: "Akai MPD218", author: "OpenPad", verified: false, hasSounds: false,
    pads: 16, knobs: 6, banks: 3, note: "Built from Akai’s published MIDI chart. Nobody has checked it on real hardware yet." },
  { kind: "mapping", id: "mappings/mf3d-party-sides", name: "MF3D party sides", device: "mf3d", deviceName: "Midi Fighter 3D", author: "kc-sounds", verified: true, hasSounds: false,
    note: "Bank up/down, stop all, tap tempo, blackout on the side buttons." },
  { kind: "layout", id: "layouts/crowd-cheer-pack", name: "Crowd Cheer Pack", device: "korg-nanopad2", deviceName: "Korg nanoPAD2", author: "nightshift", verified: false, hasSounds: true, sizeBytes: 9e6,
    colors: Array.from({ length: 16 }, (_, i) => i < 8 ? "orange" : "red"), tags: ["crowd"] },
  { kind: "device", id: "devices/korg-nanopad2", name: "Korg nanoPAD2", device: "korg-nanopad2", deviceName: "Korg nanoPAD2", author: "OpenPad", verified: false, hasSounds: false,
    pads: 16, note: "Built from Korg’s MIDI chart. X-Y pad passes MIDI through for now." },
];
let added = ["layouts/raffle-night"];
const community = (over = {}) => ev(Object.assign({ kind: "community", ok: true, offline: Q.has("shoffline"), updated: new Date(new Date().setHours(9, 2, 0, 0)).toISOString(),
  items: JSON.parse(JSON.stringify(COMMUNITY)), added: added.slice() }, over));

// ─── handlers (the dev bridge looks them up per message) ───
const rec = (cmd, fn) => { B.handlers[cmd] = m => { sent.push(JSON.parse(JSON.stringify(m))); if (fn) fn(m); }; };
rec("communityIndex", () => setTimeout(() => community(), 120));
rec("communityAdd", m => {
  const x = COMMUNITY.find(c => c.id === m.id);
  if (!x) { ev({ kind: "toast", text: "That item isn't in the list any more" }); return; }
  if (x.kind === "device" && !m.confirmed) { ev({ kind: "importConfirm", path: `/tmp/${x.id.split("/").pop()}.openpad`, name: x.name, from: "community", id: x.id }); return; }
  added.push(x.id);
  if (x.kind === "layout") ev(Object.assign(layoutEvent(x.id.split("/").pop(), x.name), { hasSounds: !!x.hasSounds, community: x.id }));
  else ev({ kind: "imported", ok: true, what: x.kind, id: x.id.split("/").pop(), name: x.name, file: `${x.id.split("/").pop()}.openpad`, hasSounds: false, warnings: [], sounds: [], banks: [], verified: false, community: x.id });
});
rec("importFile", m => {
  if (!m.confirmed) { ev({ kind: "importConfirm", path: m.path, name: "Shared Pad", from: "file" }); return; }
  ev({ kind: "imported", ok: true, what: "device", id: "shared-pad", name: "Shared Pad", file: String(m.path || "").split("/").pop(), hasSounds: false, warnings: [], sounds: [], banks: [], verified: false });
});
rec("layoutFindSound", m => setTimeout(() => ev({ kind: "layoutSound", id: m.id, sound: m.sound, path: `/Sounds/Picked/${m.sound === "winner-sting" ? "winner-fanfare" : m.sound}.wav`, name: `${m.sound === "winner-sting" ? "winner-fanfare" : m.sound}.wav` }), 60));
rec("layoutSetSound", m => setTimeout(() => ev({ kind: "layoutSound", id: m.id, sound: m.sound, path: m.path || null, name: m.path ? m.path.split("/").pop() : null }), 60));
// dev-saveload.js (loaded first) owns the store fakes: chain to it so both test pages work on the wired index.html.
const prevLoad = B.handlers.storeLoad, prevDelete = B.handlers.storeDelete;
rec("storeLoad", m => prevLoad ? prevLoad(m) : ev({ kind: "toast", text: `Loaded ${m.id}` }));
rec("storeDelete", m => prevDelete ? prevDelete(m) : ev({ kind: "toast", text: `Moved ${m.id} to OpenPad's trash` }));
rec("deviceCheck", m => ev({ kind: "deviceCheck", device: m.device, name: m.device }));
rec("deviceVerify", m => { VER[m.device] = true; B.send(); });
rec("openUrl", () => {});
const addDev = B.handlers.addDevice;
if (addDev) rec("addDevice", m => addDev(m));

window.__devShare = {
  sent, ver: VER, community,
  importLayout: () => ev(layoutEvent()),
  importConfirm: (name = "Akai MPD218", from = "file") => ev({ kind: "importConfirm", path: "/tmp/akai-mpd218.openpad", name, from, id: from === "community" ? "devices/akai-mpd218" : undefined }),
  askMapping: (name = "MF3D party sides") => ev({ kind: "askMapping", device: "mf3d", deviceName: "Midi Fighter 3D", id: "my-mf3d-party", name }),
};
if (Q.has("share")) setTimeout(() => {   // ?dev&share=import|browse|confirm|ask opens one for a quick look
  const w = Q.get("share");
  if (w === "import") window.__devShare.importLayout(); else if (w === "confirm") window.__devShare.importConfirm(); else if (w === "ask") window.__devShare.askMapping();
  else if (window.OpenPadShare) window.OpenPadShare.open("browse");
}, 600);
})();
