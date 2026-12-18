// Dev mode only: open ui/index.html?dev in a browser and this fakes the Swift side (v0.2 + v0.3 bridge).
// Without ?dev this file does nothing (the real app provides webkit.messageHandlers.openpad).
// Options: &mode=perform|load  &bank=N  &disc (controller unplugged, no MIDI seen)  &nolink  &nodemo (no fake playing pads)
//          &fallback (library = built-in sounds)  &emptylib  &teach (pretend Teach was just pressed on the selected pad)  &still (frozen clock)
//          v0.3: &device=tempopad (start on the grid device)  &onedev (only the MF3D)  &noinbox (empty inbox)
//          v0.4: &djay (fake djay Pro OSC session: deck 1 "Night Drive" 128 BPM)  &djbar=15.2 (still: bar.beat)  &djfrac=0.35 (still: frac)
//                &dropfx (dropFx on)  &djbusy (port busy error)  &source=link|djay|auto
//          v0.5: loop editor fakes: editInfo / editSet / editReset / screwIt / matchKey / setKey / slicePlay / sliceStop,
//                status.deckKey (deck 1 F#m · 11A; &nodeck = none), live.slice (hold a pad with slices > 300 ms in Perform).
//                Bank 2 · Loop vox starts edited like the design (&noedit = clean, &screw = Screw it on too).
//                &slice = freeze slice mode on Bank 2 · Loop vox with slice 3 playing (screenshots).
//          v0.6: phrases: live.phrase (Link: counts on the fake Link beat; djay: on the track bars, with a section
//                history incl. a 16-bar Chorus 49→65 and Groove 73→89), pad ph/phOf, queued phrase:true, phraseSet, setPad phraseBars/startOn/stopOn Phrase.
//                &phrasebar=60.3 (still: bar.beat for BOTH clocks; djay wins over &djbar)  &phrasebars=4|16 (global N)  &phrings (rings on)
//                &djseen=97 (pretend we played to bar 97 before: future blocks show "seen")  &phpeak (freeze the downbeat tick at its peak)
// v0.3 fakes: 2 devices (MF3D + TempoPAD placeholder grid), per-device banks/bank, live bar counter (bar/bars/beat),
//             live.now across both devices, inbox (one ⚠ not-whole-bars item), movePad (move / swap / copy), device cmds,
//             LED + Learn stubs (so the wizards have something to talk to; dev-wizards.js may override handlers).
(() => {
const Q = new URLSearchParams(location.search);
if (!Q.has("dev")) return;
if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.openpad) return;   // real app: never replace the native bridge
const STILL = Q.has("still");

const DUR = { airhorn: 1.8, rewind: 1.2, crowd: 3.4, siren: 2.6, laser: .6, scratch: .9, impact: 2.1, bell: 1.5, noise: 1.4,
  clap: .4, riser: 8.2, count: 2.0, whoosh: 1.0, kick: .3, sub: 2.4, shot: .7, "hook-a": 1.94, "hook-b": 1.94 };
const peaks = (seed, n = 64) => { let x = seed * 9301 + 49297; const out = [];
  for (let i = 0; i < n; i++) { x = (x * 9301 + 49297) % 233280; out.push(+((.18 + .82 * (x / 233280)) * Math.max(.08, 1 - i / n)).toFixed(3)); }
  return out; };
const clone = o => JSON.parse(JSON.stringify(o));
const log = (...a) => console.log("[dev-bridge]", ...a);

let state = null;
const DEVS = {};            // id → { meta (public devices[] entry), banks, sides, controller, bank }
let ORDER = [];             // device ids in order
const cur = () => DEVS[state.device];
// Projection rule (§3): config.banks/sides/controller = the viewed device's.
function project() {
  const d = cur();
  state.config.banks = d.banks; state.config.sides = d.sides; state.config.controller = d.controller || undefined;
  state.bank = d.bank;
  state.devices = ORDER.map(id => clone(DEVS[id].meta));
  state.config.devices = ORDER.map(id => ({ id, name: DEVS[id].meta.name, profile: DEVS[id].meta.profile, banks: DEVS[id].banks }));   // native ships config.devices (v0.4 section-action picker)
  state.status.controller = { connected: DEVS[state.device].meta.connected, name: DEVS[state.device].meta.port };
}
const send = () => { if (!window.openpad) return; project(); window.openpad.update(clone(state)); };
const ev = e => window.openpad && window.openpad.event(e);
const keyOf = (b, i, d = state.device) => `${d}/${b}-${i}`;
const pad = (b, i, d = state.device) => DEVS[d].banks[b - 1].pads[i];
const EMPTY = () => ({ type: "empty", name: "Empty", color: "off", anim: "Solid", idle: 0 });
const outNote = (d, b, i) => d === "mf3d" ? DEVS.mf3d.controller.notes[i] + 16 * (b - 1) : 36 + 16 * (b - 1) + i;

// ─── Fake Link clock (124 BPM). Still = frozen at bar 17 · beat 3 like the design shots. ───
const BPM = 124, BEAT = 60 / BPM;
const t0 = performance.now() / 1000 - (16 * 4 + 2 + .35) * BEAT;
// v0.6 &phrasebar=B.b pins the still position (bar.beat; &djfrac = frac) for screenshots
const phStill = (() => { if (!Q.has("phrasebar")) return null; const m = String(Q.get("phrasebar")).split("."), f = Q.has("djfrac") ? +Q.get("djfrac") : .35;
  return (Math.max(1, +m[0] || 1) - 1) * 4 + (Math.max(1, Math.min(4, +m[1] || 1)) - 1) + Math.max(0, Math.min(.999, f || 0)); })();
const linkStill = phStill != null ? phStill : 16 * 4 + 2 + .35;
const beatPos = () => STILL ? linkStill : (performance.now() / 1000 - t0) / BEAT;   // beats since bar 1 beat 1
const nextBar = () => (Math.floor(beatPos() / 4) + 1) * 4;

// ─── Fake engine: voices keyed "device/bank-pad" ───
const V = {};
const nowS = () => STILL ? 100 : performance.now() / 1000;
function durOf(b, i, d) { const p = pad(b, i, d); const stem = String(p.file || "").split("/").pop().replace(/\.\w+$/, ""); return DUR[stem] ?? 2.0; }
function chokeOut(b, i, d = state.device) {
  const p = pad(b, i, d), g = p.choke || (p.type === "lights" ? "Looks" : "None");
  if (g === "None") return;
  DEVS[d].banks[b - 1].pads.forEach((q, j) => { const gq = q.choke || (q.type === "lights" ? "Looks" : "None"); if (j !== i && gq === g) delete V[keyOf(b, j, d)]; });
}
function startVoice(b, i, d = state.device) {
  const p = pad(b, i, d), k = keyOf(b, i, d);
  chokeOut(b, i, d);
  if (p.loopBars > 0) V[k] = { kind: "loop", start: beatPos(), bars: p.loopBars };
  else V[k] = { kind: "play", start: nowS(), dur: durOf(b, i, d) };
}
function trigger(b, i, down) {
  const p = pad(b, i), k = keyOf(b, i), curV = V[k], dv = state.device;
  if (down) { ev({ kind: "hit", device: dv, bank: b, pad: i, down: true }); ev({ kind: "midi", text: `${DEVS[dv].meta.name}: note ${outNote(dv, b, i)} vel 127 → <b>${p.name}</b>` }); }
  else ev({ kind: "hit", device: dv, bank: b, pad: i, down: false });
  if (p.type === "sound") {
    const loop = p.loopBars > 0;
    if (p.play === "Hold") { if (down) startVoice(b, i); else delete V[k]; return; }
    if (!down) return;
    if (loop || p.play === "Toggle") {
      if (curV && curV.pending) { if (curV.kind === "idle") delete V[k]; else delete curV.pending; return; }
      if (curV) {   // §8 Stop on: Now / Beat / Bar (default) / End of loop
        const so = p.stopOn || "Bar", bp = beatPos();
        if (so === "Now") { delete V[k]; return; }
        let at = so === "Beat" ? Math.floor(bp) + 1 : so === "Phrase" ? phraseTarget(padN(p)).beat : nextBar();
        if (so === "End of loop" && curV.kind === "loop") { const len = curV.bars * 4; at = curV.start + Math.ceil((bp - curV.start + 1e-6) / len) * len; }
        curV.pending = { at, then: "stop" };
        return;
      }
      if (p.startOn === "Bar") V[k] = { kind: "idle", pending: { at: nextBar(), then: "start" } };
      else if (p.startOn === "Phrase") V[k] = { kind: "idle", pending: { at: phraseTarget(padN(p)).beat, then: "start", phrase: true } };
      else startVoice(b, i);
      return;
    }
    if (p.startOn === "Phrase") V[k] = { kind: "idle", pending: { at: phraseTarget(padN(p)).beat, then: "start", phrase: true } };
    else if (p.startOn === "Bar") V[k] = { kind: "idle", pending: { at: nextBar(), then: "start" } };
    else if (p.startOn === "Beat") V[k] = { kind: "idle", pending: { at: Math.ceil(beatPos()), then: "start" } };
    else startVoice(b, i);
  } else if (p.type === "dj" || p.type === "lights") {
    const latch = p.press === "Toggle" || p.press === "Latch";
    if (latch) { if (down) { if (curV) delete V[k]; else { chokeOut(b, i); V[k] = { kind: "on" }; } } }
    else if (p.press === "Hold") { if (down) V[k] = { kind: "on" }; else delete V[k]; }
  } else if (p.type === "stop" && down) stopAll("fade");
}
function stopAll(mode) {
  for (const k in V) {
    const [d, rest] = k.split("/"), [b, i] = rest.split("-").map(Number);
    if (pad(b, i, d).type !== "sound") continue;
    if (mode === "fade" || V[k].kind === "idle") delete V[k];
    else V[k].pending = { at: nextBar(), then: "stop" };
  }
}

function seedDemo() {
  if (Q.has("nodemo")) return;
  const p0 = beatPos();
  V["mf3d/2-0"] = { kind: "loop", start: p0 - 2.62 * 16, bars: 4 };           // ×3, bar 3 of 4
  V["mf3d/2-1"] = { kind: "loop", start: p0 - 2.62 * 16, bars: 4 };
  V["mf3d/2-2"] = { kind: "idle", pending: { at: 0, then: "start", sticky: true, phrase: true } };   // v0.6: Loop keys waits for the phrase
  V["mf3d/2-3"] = { kind: "loop", start: p0 - 1.4 * 16, bars: 4, pending: { at: nextBar(), then: "stop", sticky: true } };   // §8: Loop vox stopping at the bar
  V["mf3d/2-4"] = { kind: "play", start: nowS() - .58, dur: 1.94, demo: true }; // re-fires every 2 bars
  V["mf3d/1-0"] = { kind: "play", start: nowS() - .6, dur: 1.8, demo: true };
  V["mf3d/2-6"] = { kind: "on" };
  V["mf3d/3-1"] = { kind: "on" };
  if (DEVS.tempopad) V["tempopad/1-4"] = { kind: "loop", start: p0 - 1.3 * 8, bars: 2 };   // TempoPAD shaker loop, bar 2 of 2
}

// ─── v0.4 fake djay Pro OSC. Sections change every 8 bars; still = bar 15 beat 2 (Chorus → "DROP in 2 bars"). ───
const DJAY = Q.has("djay"), DJ_BPM = 128, DJ_BEAT = 60 / DJ_BPM;
// v0.6: section changes by track bar (8-bar lines, two 16-bar sections like the 12/8 capture), repeating every 96 bars.
const DJ_MAP = [[1, "Intro"], [9, "Chorus"], [17, "Drop"], [25, "Verse"], [33, "Build"], [41, "Verse"], [49, "Chorus"], [65, "Drop"], [73, "Groove"], [89, "Outro"]], DJ_LEN = 96;
const djStill = phStill != null ? phStill : (() => { const m = String(Q.get("djbar") || "15.2").split("."), f = Q.has("djfrac") ? +Q.get("djfrac") : .35;
  return (Math.max(1, +m[0] || 15) - 1) * 4 + (Math.max(1, Math.min(4, +m[1] || 1)) - 1) + Math.max(0, Math.min(.999, f || 0)); })();
const djT0 = performance.now() / 1000 - (12 * 4) * DJ_BEAT;   // live: starts at bar 13 so the first Drop comes quickly
const djPos = () => STILL ? djStill : (performance.now() / 1000 - djT0) / DJ_BEAT;   // track beats since bar 1 beat 1
const secAt = bar => { const b = ((bar - 1) % DJ_LEN + DJ_LEN) % DJ_LEN + 1; let t = DJ_MAP[0][1]; for (const [m, n] of DJ_MAP) if (m <= b) t = n; return t; };
const nextChange = bar => { const base = Math.floor((bar - 1) / DJ_LEN) * DJ_LEN, b = bar - base; const m = DJ_MAP.find(([x]) => x > b); return m ? base + m[0] : base + DJ_LEN + 1; };
function djayLive(frame) {
  const c = state.config.clock, mode = c.source, listening = mode !== "link";
  const err = listening && Q.has("djbusy") ? `port ${c.oscPort} is busy` : null;
  const data = DJAY && listening && !err;
  const dj = { mode, listening, port: c.oscPort, error: err, active: data, rate: data ? (STILL ? 1100 : 1080 + Math.round(Math.random() * 40)) : 0,
    live: data ? 1 : null, track: null, section: null, flash: 0, seen: [],
    decks: [1, 2, 3, 4].map(n => ({ n, loaded: data && n <= 2, playing: data && n === 1, title: data ? (n === 1 ? (Q.has("neutral") ? "Demo Track A" : "Night Drive") : n === 2 ? (Q.has("neutral") ? "Demo Track B" : "Morning Glow") : "") : "", gain: data && n === 1 ? 1 : 0 })) };
  if (data) {
    const bp = djPos(), bi = Math.floor(bp), bar = Math.floor(bi / 4) + 1, beat = bi % 4 + 1, now = secAt(bar);
    const nextBar = nextChange(bar), next = secAt(nextBar), fxs = c.dropFxSections || [];
    dj.track = { deck: 1, title: Q.has("neutral") ? "Demo Track A" : "Night Drive", artist: Q.has("neutral") ? "Demo Artist" : "Nova Lane, Kiko Rae", bpm: DJ_BPM, key: "Dm", camelot: "7A", playing: true, bar, beat, segment: now };
    dj.section = { now, next, nextBar, barsToNext: nextBar - bar, beatsToNext: Math.ceil((nextBar - 1) * 4 - bp), fx: fxs.includes(next) };
    let start = bar; while (start > 1 && secAt(start - 1) === now && (start - 1) % DJ_LEN !== 0) start--;
    const since = bp - (start - 1) * 4;   // beats since this section started
    dj.flash = c.dropFx && fxs.includes(now) && since < 1 ? +(1 - since).toFixed(3) : 0;
    const seen = new Set(["Build"]); for (let b = 1; b <= bar; b += 8) seen.add(secAt(b));
    dj.seen = [...seen];
  }
  frame.djay = dj;
  frame.link.source = mode === "link" ? "link" : mode === "djay" || data ? "djay" : "link";
  if (data && frame.link.source === "djay") {   // active clock = djay (§6): bar/beat/frac/bpm follow the live deck
    const bp = djPos(), bi = Math.floor(bp);
    Object.assign(frame.link, { bpm: DJ_BPM, bar: Math.floor(bi / 4) + 1, beat: bi % 4 + 1, frac: +(bp % 1).toFixed(3), beatsToBar: 4 - bi % 4 });
  }
}

function liveFrame() {
  const bp = beatPos(), beatI = Math.floor(bp), Lk = state.status.link;
  const frame = {
    link: { enabled: Lk.enabled, bpm: Lk.enabled ? BPM : 0, peers: Lk.peers, bar: Math.floor(beatI / 4) + 1, beat: beatI % 4 + 1, frac: +(bp % 1).toFixed(3), beatsToBar: 4 - beatI % 4 },
    pads: {}, levels: {}, now: [], midiSeen: !Q.has("disc"),
  };
  djayLive(frame);   // first: the phrase grid (djay or Link) needs this frame's clock source
  lastDj = frame.djay; lastSrc = frame.link.source;
  for (const k of Object.keys(V)) {
    const [d, rest] = k.split("/"), [b, i] = rest.split("-").map(Number);
    if (!DEVS[d]) { delete V[k]; continue; }
    const v = V[k], p = pad(b, i, d), q = v.pending;
    if (q && bp >= q.at && !STILL) {
      if (q.sticky) q.at = q.phrase ? phraseTarget(padN(p)).beat : nextBar();
      else if (q.then === "start") startVoice(b, i, d);
      else { delete V[k]; continue; }
    }
    const w = V[k];
    let x = null;
    if (w.kind === "idle" && w.pending.sticky && w.pending.phrase) w.pending.at = phraseTarget(padN(p)).beat;   // demo pad: always waiting
    if (w.kind === "idle") x = { s: "queued", inBeats: Math.max(1, Math.ceil(w.pending.at - bp)) };
    else if (w.kind === "loop") {
      const len = w.bars * 4, el = Math.max(0, bp - w.start), pos = el % len, stopping = w.pending && w.pending.then === "stop";
      x = { s: stopping ? "stopping" : "loop", ...(stopping ? { inBeats: Math.max(1, Math.ceil(w.pending.at - bp)) } : {}), p: +(pos / len).toFixed(3), n: Math.floor(el / len) + 1, bar: Math.floor(pos / 4) + 1, bars: w.bars, beat: Math.floor(pos % 4) + 1 };
    } else if (w.kind === "play") {
      const el = nowS() - w.start;
      if (el >= w.dur) {
        if (w.demo && !STILL) { const bar2 = Math.floor(bp / 8); if (w.fired !== bar2) { w.fired = bar2; w.start = nowS(); } else continue; }
        else { delete V[k]; continue; }
      }
      x = { s: "play", p: +(Math.min(1, el / w.dur)).toFixed(3), t: +Math.max(0, w.dur - el).toFixed(1) };
      if (w.pending && w.pending.then === "stop") Object.assign(x, { s: "stopping", inBeats: Math.max(1, Math.ceil(w.pending.at - bp)) });
    } else if (w.kind === "on") x = { s: "on" };
    if (!x) continue;
    frame.now.push({ device: d, deviceName: DEVS[d].meta.name, bank: b, pad: i, name: p.name, color: p.color, ...x });
    if (d !== state.device) continue;
    frame.pads[`${b}-${i}`] = x;
    if ((x.s === "play" || x.s === "loop" || x.s === "stopping") && p.type === "sound") {
      const wob = STILL ? .7 : .55 + .45 * Math.abs(Math.sin(bp * Math.PI + i));
      frame.levels[`${b}-${i}`] = +((p.volume ?? 80) / 100 * wob).toFixed(3);
    }
  }
  frame.phrase = phraseLive(frame);
  for (const k in frame.pads) phrasePad(frame.pads[k], k);
  frame.now.forEach(n => { if (n.device === state.device) Object.assign(n, frame.pads[`${n.bank}-${n.pad}`] || {}); });
  frame.slice = sliceLive();
  return frame;
}

// ─── v0.6 fake phrases (Phrase.swift in JS) ───
const PQ = 4, PLENS = [4, 8, 16];
const phN = () => PLENS.includes(+(state.config.phrase || {}).bars) ? +state.config.phrase.bars : 8;
const padN = p => PLENS.includes(+(p && p.phraseBars)) ? +p.phraseBars : phN();
function phCount(b, n, q = PQ) {
  const bi = Math.floor(b + 1e-6), barNo = Math.floor(bi / q) + 1, beat = ((bi % q) + q) % q + 1, frac = Math.max(0, b - bi);
  const bar = (((barNo - 1) % n) + n) % n + 1;
  return { bar, of: n, beat, frac: +frac.toFixed(3), phrase: Math.floor((barNo - 1) / n) + 1, barNo, downbeat: bar === 1 && beat === 1 };
}
const nextLine = (b, n, q = PQ) => (Math.floor(b / (n * q) + 1e-9) + 1) * n * q;
// The clock's grid now: djay live deck track beat when djay is the clock, else Link's beat. shift: engine beat = grid + shift.
function grid() {
  const dj = DJAY && lastDj && lastDj.active && lastDj.section && lastSrc === "djay";
  if (!dj) return { b: beatPos(), shift: 0, djay: false };
  const g = djPos(); return { b: g, shift: Math.round(beatPos() - g), djay: true };
}
let lastDj = null, lastSrc = "link";
// Start on / Stop on Phrase target in ENGINE beats (the section wins when it comes first, or on the line).
function phraseTarget(n, lead = 0) {
  const g = grid(), b = g.b + lead, line = nextLine(b, n);
  let at = line, why = "phrase";
  if (g.djay) { const sb = (nextChange(Math.floor(g.b / PQ) + 1) - 1) * PQ; if (sb > b && sb <= line) { at = sb; why = "section"; } }
  return { beat: at + g.shift, grid: at, why };
}
const LOG_MAX = () => Q.has("djseen") ? Math.max(1, +Q.get("djseen") || 1) : 0;
function timeline(bar, now, next, nextBar, line = 8, before = 2, after = 3) {
  const played = Math.max(bar, LOG_MAX());                     // bars we have seen (the fake section log)
  const logType = b => b <= played ? secAt(b) : null;
  const cb = Math.floor((bar - 1) / line) * line + 1, out = [];
  for (let k = -before; k <= after; k++) {
    const b = cb + k * line; if (b < 1) continue;
    let type, st;
    if (k < 0) { type = logType(b); st = "past"; }
    else if (k === 0) { type = now || logType(bar); st = "now"; }
    else if (next && nextBar != null && b < nextBar) { type = now; st = "now"; }
    else if (next && b === nextBar) { type = next; st = "next"; }
    else if (played > bar) { type = logType(b); st = type ? "seen" : "unknown"; }
    else { type = null; st = "unknown"; }
    const prev = out[out.length - 1];
    out.push({ bar: b, bars: line, type: type || null, state: st, cont: !!(prev && type && prev.type === type) });
  }
  return out;
}
function phraseLive(frame) {
  const n = phN(), g = grid(), c = phCount(g.b, n), t = phraseTarget(n);
  const inBeats = Math.max(1, Math.ceil(t.grid - g.b - 1e-6));
  const out = { bars: n, source: g.djay ? "djay" : "link", bar: c.bar, beat: c.beat, frac: c.frac, phrase: c.phrase, barNo: c.barNo, downbeat: c.downbeat,
    next: { beat: t.beat, inBars: Math.max(1, Math.floor(t.grid / PQ) + 1 - c.barNo), inBeats, why: t.why }, sections: null, hint: "sections need djay",
    rings: !!(state.config.phrase || {}).rings };
  const s = g.djay && frame.djay.section;
  if (s) {
    out.sections = { now: s.now, next: s.next || null, nextBar: s.nextBar, inBars: s.barsToNext, inBeats: s.beatsToNext,
      blocks: timeline(c.barNo, s.now, s.next || null, s.nextBar) };
    out.hint = null;
  }
  return out;
}
// Pad entries: playing/stopping gain ph/phOf (this pad's N); queued on the phrase gains phrase:true.
function phrasePad(x, k) {
  const [b, i] = k.split("-").map(Number), p = pad(b, i), v = V[keyOf(b, i)];
  if (x.s === "loop" || x.s === "play" || x.s === "stopping") { const n = padN(p), c = phCount(grid().b, n); x.ph = c.bar; x.phOf = n; }
  if (x.s === "queued" && v && v.pending && v.pending.phrase) x.phrase = true;
}
const sendLive = () => window.openpad && window.openpad.live && window.openpad.live(liveFrame());

// ─── Fake library (~12 items) + inbox ───
// [name, file, kind, dur, bpm, key, bars, bpmFrom, barsFrom]
const LIB_ITEMS = [
  ["Air horn 2", "airhorn-2.wav", "sound", 1.6], ["Air horn triple", "airhorn-x3.wav", "sound", 2.4], ["Gun shot", "shot.wav", "sound", .7],
  ["Bomb drop", "bomb.wav", "sound", 2.9], ["Hey! (crowd)", "hey.wav", "sound", .5], ["Lazer zap", "zap.wav", "sound", .4],
  ["Afro perc", "afro-perc-124.wav", "loop", 7.74, 124, null, 4, "name", "audio"], ["House organ", "organ-124-Am.wav", "loop", 15.48, 124, "Am", 8, "name", "audio"],
  ["Disco strings", "strings-120-F.wav", "loop", 8.0, 120, "F", 4, "audio", "user"], ["Clap loop", "clap-loop-124.wav", "loop", 3.87, 124, null, 2, "name", "name"],
  ...(Q.has("neutral") ? [["Funk groove · vocal", "funk-vox.wav", "stem", 215.0, 126, "Am", null, "audio", null], ["Funk groove · drums", "funk-drums.wav", "stem", 215.0, 126, "Am", null, "audio", null]]
    : [["Groove line · vocal", "groove-line-vox.wav", "stem", 215.0, 126, "Am", null, "audio", null], ["Groove line · drums", "groove-line-drums.wav", "stem", 215.0, 126, "Am", null, "audio", null]]),
];
let INBOX = Q.has("noinbox") ? [] : [
  { id: "ib1", path: "/Volumes/DJ/Downloads/Pack/Tribal Drums 122.wav", name: "Tribal Drums 122", kind: "loop", dur: 7.87, bpm: 122, bars: 4, bpmFrom: "name", barsFrom: "audio", wholeBars: true, conf: .92, status: "new" },
  { id: "ib2", path: "/Volumes/DJ/Downloads/Pack/vox_chop_heyyy.wav", name: "vox chop heyyy", kind: "sound", dur: 1.1, bpm: null, bars: null, bpmFrom: null, barsFrom: null, wholeBars: true, conf: 0, status: "new" },
  { id: "ib3", path: "/Volumes/DJ/Downloads/Pack/Sax riff (live).wav", name: "Sax riff (live)", kind: "loop", dur: 10.3, bpm: 118, bars: 4, bpmFrom: "audio", barsFrom: "audio", wholeBars: false, conf: .41, status: "new" },
  { id: "ib4", path: "/Volumes/DJ/Downloads/Pack/Bass wobble 124 Fm.wav", name: "Bass wobble 124 Fm", kind: "loop", dur: 15.48, bpm: 124, bars: 8, bpmFrom: "name", barsFrom: "audio", wholeBars: true, conf: .88, status: "new" },
  { id: "ib5", path: "/Volumes/DJ/Downloads/Pack/Big Room Riser.wav", name: "Big Room Riser", kind: "sound", dur: 7.9, bpm: 128, bars: null, bpmFrom: "audio", barsFrom: null, wholeBars: true, conf: .6, status: "assigned" },
].map((x, k) => ({ ...x, peaks: peaks(k + 30, 32) }));
let ibN = 10;
const libFolder = () => Q.has("fallback") ? "/Applications/MF3D.app/Contents/Resources/samples" : state.libFolder;
const TAGGED_SRC = [   // [folder, name, source, publisher, type, said, tags, use, dur] · from fixtures/MF3D Sounds/_tags.json
  ["Video Games","Perfect 1","Steel Fist","Pixel Works","voice line","Perfect!",["90s","announcer","arcade","pixel works","fighting game","steel fist","video game","win"],["fun","hype","win"],0.53],
  ["Video Games","Perfect 2","Steel Fist","Pixel Works","voice line","Perfect!",["90s","announcer","arcade","pixel works","fighting game","steel fist","video game","win"],["fun","hype","win"],0.58],
  ["Video Games","Flame Wave 1","Steel Fist","Pixel Works","voice line","Flame wave!",["90s","arcade","pixel works","fighting game","fireball","move","taro","steel fist","video game"],["fun","hype"],0.35],
  ["Video Games","Flame Wave 2","Steel Fist","Pixel Works","voice line","Flame wave!",["90s","arcade","pixel works","fighting game","fireball","move","taro","steel fist","video game"],["fun","hype"],0.37],
  ["Video Games","KO 1","Steel Fist","Pixel Works","voice line","K.O.!",["90s","announcer","arcade","pixel works","fighting game","knockout","steel fist","video game","win"],["fun","hype","win"],0.34],
  ["Video Games","KO 2","Steel Fist","Pixel Works","voice line","K.O.!",["90s","announcer","arcade","pixel works","fighting game","knockout","steel fist","video game","win"],["fun","hype","win"],0.45],
  ["Video Games","Round 1 Fight","Steel Fist","Pixel Works","voice line","Round 1... Fight!",["90s","announcer","arcade","pixel works","countdown","fighting game","start","steel fist","video game"],["fun","hype"],0.6],
  ["Video Games","Come Back Here 1","Shadow Klash","Neon Forge","voice line","Come back here!",["90s","arcade","catchphrase","fighting game","neon forge","shadow klash","ninja","video game"],["fun","hype"],0.47],
  ["Video Games","Come Back Here 2","Shadow Klash","Neon Forge","voice line","Come back here!",["90s","arcade","catchphrase","fighting game","neon forge","shadow klash","ninja","video game"],["fun","hype"],0.6],
  ["Video Games","Finish Them","Shadow Klash","Neon Forge","voice line","Finish them!",["90s","announcer","arcade","catchphrase","fighting game","neon forge","shadow klash","warlord","video game"],["fun","hype"],0.39],
  ["Video Games","Final Blow","Shadow Klash","Neon Forge","game sfx","Final Blow theme",["90s","arcade","fighting game","neon forge","shadow klash","music","sting","video game","win"],["fun","hype","win"],0.74],
  ["Video Games","Crispy","Shadow Klash","Neon Forge","voice line","Crispy!",["90s","arcade","catchphrase","comedy","easter egg","fighting game","neon forge","shadow klash","video game"],["fun","hype","comedy"],0.96],
  ["Video Games","Chain Breaker","Combo King","Blue Comet","voice line","Chain breaker!",["90s","announcer","arcade","fighting game","combo king","blue comet","video game"],["fun","hype"],0.71],
  ["Video Games","Its Go Time","Jump Hero","Tiny Planet","voice line","It's go time!",["8-bit","catchphrase","3d era","cart","tiny planet","retro","jump hero","video game","voice"],["fun","hype"],0.98],
  ["Video Games","Hero Coin 1","Jump Hero","Tiny Planet","game sfx",null,["8-bit","chime","coin","money","cart","tiny planet","retro","jump hero","video game","win"],["fun","hype","win"],0.69],
  ["Video Games","Hero Coin 2","Jump Hero","Tiny Planet","game sfx",null,["8-bit","chime","coin","money","cart","tiny planet","retro","jump hero","video game","win"],["fun","hype","win"],0.5],
  ["Video Games","Hero Extra Life","Jump Hero","Tiny Planet","game sfx",null,["1up","8-bit","extra life","cart","tiny planet","retro","jump hero","video game","win"],["fun","hype","win"],0.68],
  ["Video Games","Hero Power Up","Jump Hero","Tiny Planet","game sfx",null,["8-bit","level up","potion","cart","tiny planet","power up","retro","jump hero","video game"],["fun","hype"],0.52],
  ["Video Games","Hero Game Over","Jump Hero","Tiny Planet","game sfx",null,["8-bit","fail","game over","jingle","lose","cart","tiny planet","retro","jump hero","video game"],["fun","hype","comedy"],0.43],
  ["Video Games","Hero Level Clear","Jump Hero","Tiny Planet","game sfx",null,["8-bit","jingle","level complete","cart","tiny planet","retro","jump hero","victory","video game","win"],["fun","hype","win"],0.7],
  ["Video Games","Quest Item Found","Crystal Quest","Tiny Planet","game sfx",null,["chest","item","jingle","tiny planet","retro","reveal","crystal quest","video game","win"],["fun","hype","win"],0.56],
  ["Video Games","Quest Secret","Crystal Quest","Tiny Planet","game sfx",null,["chime","tiny planet","puzzle","retro","reveal","secret","crystal quest","video game"],["fun","hype"],0.8],
  ["Video Games","Fox Ring","Turbo Fox","Bolt Games","game sfx",null,["16-bit","chime","coin","console","retro","ring","bolt games","turbo fox","video game"],["fun","hype"],0.34],
  ["Video Games","Muncher Lose","Maze Muncher","Dot Arcade","game sfx",null,["8-bit","80s","arcade","fail","game over","lose","dot arcade","maze muncher","retro","video game"],["fun","hype","comedy"],0.65],
  ["Video Games","Slam Time","Hoop Slam","Neon Forge","voice line","Slam time!",["90s","announcer","arcade","basketball","catchphrase","dunk","hype","neon forge","hoop slam","sports","video game"],["fun","hype"],0.6],
  ["Video Games","Hes Unstoppable","Hoop Slam","Neon Forge","voice line","He's unstoppable!",["90s","announcer","arcade","basketball","catchphrase","hype","neon forge","hoop slam","sports","video game"],["fun","hype"],0.63],
  ["Video Games","Saga Victory","Star Saga","Moon Crest","game sfx",null,["fanfare","star saga","jingle","rpg","moon crest","victory","video game","win"],["fun","hype","win"],0.55],
  ["Video Games","Headshot","Arena Rush","Bright Peak","voice line","Headshot!",["2000s","announcer","bright peak","fps","arena rush","video game"],["fun","hype"],0.86],
  ["Video Games","Two Down","Orbit Strike","Ring Labs","voice line","Two down!",["2000s","announcer","fps","orbit strike","multikill","video game","ring labs"],["fun","hype"],0.85],
  ["Video Games","Three Down","Orbit Strike","Ring Labs","voice line","Three down!",["2000s","announcer","fps","orbit strike","multikill","video game","ring labs"],["fun","hype"],0.7],
  ["DJ FX","Air Horn 1",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.65],
  ["DJ FX","Air Horn 2",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.81],
  ["DJ FX","Air Horn 3",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.73],
  ["DJ FX","Air Horn 4",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.38],
  ["DJ FX","Air Horn 5",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.42],
  ["DJ FX","Air Horn 6",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.41],
  ["DJ FX","Air Horn 7",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.6],
  ["DJ FX","Air Horn 8",null,null,"sfx",null,["air horn","dj classic","horn","hype"],["hype","drop"],0.35],
  ["DJ FX","Are You Ready",null,null,"vocal",null,["hype","shout","vocal"],["hype","intro"],0.7],
  ["DJ FX","Bomb Drop 1",null,null,"sfx",null,["boom","drop","explosion","impact"],["drop","transition"],0.54],
  ["DJ FX","Bomb Drop 2",null,null,"sfx",null,["boom","drop","explosion","impact"],["drop","transition"],0.72],
  ["DJ FX","Dancehall Siren",null,null,"sfx",null,["dancehall","dj classic","reggae","siren"],["hype"],0.86],
  ["DJ FX","Downlifter",null,null,"sfx",null,["downlifter","fx","sweep"],["transition"],0.89],
  ["DJ FX","Reggae Gunshot 1",null,null,"sfx",null,["dancehall","dj classic","gunshot","reggae"],["hype"],0.63],
  ["DJ FX","Reggae Gunshot 2",null,null,"sfx",null,["dancehall","dj classic","gunshot","reggae"],["hype"],0.35],
  ["DJ FX","Rewind Pull Up 1",null,null,"sfx",null,["dancehall","dj classic","pull up","rewind","wheel up"],["transition","hype"],0.79],
  ["DJ FX","Rewind Pull Up 2",null,null,"sfx",null,["dancehall","dj classic","pull up","rewind","wheel up"],["transition","hype"],0.7],
  ["DJ FX","Riser 1",null,null,"sfx",null,["build up","edm","fx","riser","sweep"],["build","transition"],0.88],
  ["DJ FX","Riser 2",null,null,"sfx",null,["build up","edm","fx","riser","sweep"],["build","transition"],0.8],
  ["DJ FX","Riser 3",null,null,"sfx",null,["build up","edm","fx","riser","sweep"],["build","transition"],0.54],
  ["DJ FX","Vinyl Stop",null,null,"sfx",null,["brake","record stop","turntable","vinyl stop"],["transition","comedy"],0.55],
  ["Crowd","Applause Big 1",null,null,"crowd",null,["applause","big crowd","cheer","clapping"],["karaoke","raffle","award"],0.38],
  ["Crowd","Applause Big 2",null,null,"crowd",null,["applause","big crowd","cheer","clapping"],["karaoke","raffle","award"],0.45],
  ["Crowd","Applause Big 3",null,null,"crowd",null,["applause","big crowd","cheer","clapping"],["karaoke","raffle","award"],0.39],
  ["Crowd","Applause Small Room",null,null,"crowd",null,["applause","clapping","small crowd"],["karaoke","toast","award"],0.58],
  ["Crowd","Crowd Aww",null,null,"crowd",null,["aww","reaction","sympathy"],["karaoke","comedy"],0.36],
  ["Crowd","Crowd Boo",null,null,"crowd",null,["boo","reaction"],["comedy","game"],0.58],
  ["Crowd","Crowd Cheer 1",null,null,"crowd",null,["cheer","reaction","yay"],["karaoke","raffle","win"],0.92],
  ["Crowd","Crowd Cheer 2",null,null,"crowd",null,["cheer","reaction","yay"],["karaoke","raffle","win"],0.9],
  ["Crowd","Crowd Cheer 3",null,null,"crowd",null,["cheer","reaction","yay"],["karaoke","raffle","win"],0.79],
  ["Crowd","Crowd Wow",null,null,"crowd",null,["gasp","ooh","reaction","wow"],["karaoke","reveal","comedy"],0.78],
  ["Crowd","Encore Chant",null,null,"crowd",null,["applause","chant","encore"],["karaoke","last song"],0.97],
  ["Crowd","Laugh Track 1",null,null,"crowd",null,["laugh","reaction","sitcom"],["comedy","karaoke"],0.36],
  ["Crowd","Laugh Track 2",null,null,"crowd",null,["laugh","reaction","sitcom"],["comedy","karaoke"],0.46],
  ["Game Show","Cha-Ching",null,null,"sfx",null,["cash register","ka-ching","money"],["raffle","giveaway","win"],0.31],
  ["Game Show","Countdown Tick",null,null,"sfx",null,["clock","countdown","suspense","ticking"],["raffle","game"],0.43],
  ["Game Show","Drumroll",null,null,"sfx",null,["drum roll","drumroll","suspense"],["raffle","reveal","award"],0.3],
  ["Game Show","Drumroll and Crash",null,null,"sfx",null,["crash","cymbal","drum roll","drumroll","suspense"],["raffle","reveal","award"],0.67],
  ["Game Show","Game Show Correct Ding",null,null,"sfx",null,["bell","correct","ding","game show"],["raffle","trivia","game"],0.7],
  ["Game Show","Jackpot",null,null,"sfx",null,["casino","jackpot","money","slot machine"],["raffle","giveaway","win"],0.78],
  ["Game Show","Game Show Losing Horn",null,null,"sfx",null,["fail","game show","losing horn","big loss","tv"],["comedy","raffle","lose"],0.97],
  ["Game Show","Rimshot 1",null,null,"sfx",null,["ba dum tss","drums","joke","rimshot"],["comedy","toast"],0.77],
  ["Game Show","Rimshot 2",null,null,"sfx",null,["ba dum tss","drums","joke","rimshot"],["comedy","toast"],0.62],
  ["Game Show","Sad Trombone 1",null,null,"sfx",null,["fail","sad trombone","wah wah"],["comedy","lose"],0.86],
  ["Game Show","Sad Trombone 2",null,null,"sfx",null,["fail","sad trombone","wah wah"],["comedy","lose"],0.58],
  ["Game Show","Ta-Da",null,null,"sfx",null,["fanfare","reveal","ta-da"],["raffle","reveal","win"],0.37],
  ["Game Show","Victory Sting",null,null,"sfx",null,["sting","victory","win"],["raffle","win","award"],0.58],
  ["Game Show","Winner Fanfare",null,null,"sfx",null,["announcement","fanfare","trumpet","winner"],["raffle","award","win"],0.35],
  ["Game Show","Wrong Buzzer",null,null,"sfx",null,["buzzer","fail","game show","wrong"],["trivia","game","comedy"],0.61],
  ["Scratches","Ahh Fresh Scratch",null,null,"scratch",null,["ahh","fresh","hip hop","scratch","turntablism","vocal"],["transition","hype"],0.54],
  ["Scratches","Baby Scratch 1",null,null,"scratch",null,["baby scratch","scratch","turntablism"],["transition"],0.37],
  ["Scratches","Baby Scratch 2",null,null,"scratch",null,["baby scratch","scratch","turntablism"],["transition"],0.41],
  ["Scratches","Scratch 1",null,null,"scratch",null,["scratch","turntablism"],["transition"],0.96],
  ["Scratches","Scratch 2",null,null,"scratch",null,["scratch","turntablism"],["transition"],0.32],
  ["Scratches","Scratch 3",null,null,"scratch",null,["scratch","turntablism"],["transition"],0.73],
  ["Scratches","Scratch 4",null,null,"scratch",null,["scratch","turntablism"],["transition"],0.74],
];
// &neutral (README screenshots): only generic demo sounds, no game / TV / song names.
const NEUTRAL_DROP = r => Q.has("neutral") && (r[0] === "Video Games" || /game show losing horn/i.test(r[1]));
// ─── v0.7 fake tags: the fixture library with t tags, aliases, autotag status, saved searches ───
// &autotag=working|offline|error|off (default idle) · &nosaved (no saved searches) · &tagfail (tagSet answers ok:false)
const SK_FIX = { "Come Back Here 1": ["voice line", "Come back here!", 1.8], "Come Back Here 2": ["voice line", "Come back here!", 1.4], "Finish Them": ["voice line", "Finish them!", 1.2],
  "Final Blow": ["voice line", "Final blow.", 1.6], "Crispy": ["voice line", "Crispy!", .9] };   // = the design's rows
const TAGGED = [
  { folder: "", name: "Untitled Drop 3", file: "Untitled Drop 3.wav", kind: "sound", dur: 2.1, t: { name: "Untitled Drop 3", source: null, publisher: null, type: "sfx", said: null, tags: [], use: [], origin: null, auto: ["type"], user: [], status: { said: "pending", ai: "pending" }, v: 2 } },
  { folder: "", name: "Drum Loop 120", file: "Drum Loop 120.wav", kind: "loop", dur: 8, bpm: 120, bars: 4, t: { name: "Drum Loop 120", source: null, publisher: null, type: "loop", said: null, tags: [], use: [], origin: null, auto: ["type"], user: [], status: { said: "pending", ai: "pending" }, v: 2 } },
  { folder: "", name: "New Download", file: "new-download.wav", kind: "sound", dur: 1.3, t: null },
].concat(TAGGED_SRC.filter(r => !NEUTRAL_DROP(r)).map(([folder, name, source, publisher, type, said, tags, use, dur]) => {
  const mk = SK_FIX[name], gh1 = name === "Come Back Here 1";
  return { folder, name, file: name + ".wav", kind: "sound", dur: mk ? mk[2] : dur,
    t: { name, source, publisher, type: mk ? mk[0] : type, said: mk ? mk[1] : said, tags: gh1 ? ["video game", "shadow klash", "ninja", "catchphrase"] : tags, use: gh1 ? ["hype", "raffle", "comedy"] : use,
      origin: null, auto: gh1 ? ["source", "publisher", "type", "said", "tags"] : ["source", "publisher", "type", "said", "tags", "use"], user: gh1 ? ["name", "use"] : ["name"],
      status: { said: said ? "done" : "none", ai: "done" }, v: 2 } };
}));
TAGGED.forEach((x, k) => { x.peaks = peaks(k + 40, 32); });
let AUTOTAG = { state: ["working", "offline", "error", "off"].includes(Q.get("autotag")) ? Q.get("autotag") : "idle", pending: 5, done: 82, lastError: Q.get("autotag") === "error" ? "tagger refused the app (token)" : null, lastOK: Date.now() };
let SAVED = Q.has("nosaved") ? [] : [{ name: "Raffle", q: "", chip: "Raffle" }, Q.has("neutral") ? { name: "Crowd", q: "crowd", chip: null } : { name: "SK", q: "sk", chip: null }, { name: "Hype horns", q: "air horn", chip: null }];
const ALIASES = { sk: "shadow klash", "shadow clash": "shadow klash", sf: "steel fist", sf2: "steel fist", airhorn: "air horn", horn: "air horn", clap: "applause", claps: "applause",
  "drum roll": "drumroll", cart: "tiny planet", hero: "jump hero", quest: "crystal quest", ar: "arena rush", ck: "combo king", ss: "star saga", "quiz show": "game show",
  giveaway: "raffle", "record scratch": "scratch", boo: "crowd boo" };
const tagPath = x => `${libFolder()}/${x.folder ? x.folder + "/" : ""}${x.file}`;
const tagFind = p => TAGGED.find(x => tagPath(x) === p);
let bankSnap = null;
function sendLibrary() {
  const folder = libFolder();
  const lib = ({
    folder, fallback: Q.has("fallback"),
    items: Q.has("emptylib") ? [] : (Q.has("fallback") ? [] : TAGGED.map(x => ({ path: tagPath(x), name: x.name, file: x.file, folder: x.folder, kind: x.kind, dur: x.dur,
        bpm: x.bpm || null, key: null, bars: x.bars || null, bpmFrom: x.bpm ? "name" : null, barsFrom: x.bars ? "audio" : null, wholeBars: true, conf: .8, peaks: x.peaks, t: clone(x.t) })))
      .concat(LIB_ITEMS.map(([name, file, kind, dur, bpm = null, key = null, bars = null, bpmFrom = null, barsFrom = null], k) =>
      ({ path: `${folder}/${file}`, name, file, folder: "", kind, dur, bpm, key, bars, bpmFrom: bpm ? bpmFrom || "name" : null, barsFrom: bars ? barsFrom || "name" : null,
         wholeBars: true, conf: .8, peaks: peaks(k + 3, 32), t: null }))),
    inbox: clone(INBOX),
    aliases: clone(ALIASES), autotag: Q.has("fallback") ? { state: "off", pending: 0, done: 0, lastError: null, lastOK: null } : clone(AUTOTAG), saved: clone(SAVED),
  });
  if (window.__devBridge) window.__devBridge.lastLib = clone(lib);   // tests replay a changed library
  if (window.openpad && window.openpad.library) window.openpad.library(lib);
}

function rebuildMedia() {
  const w = {}, d = {};
  cur().banks.forEach((B, bi) => B.pads.forEach((p, i) => {
    if (p.type !== "sound" || !p.file) return;
    w[`${bi + 1}-${i}`] = peaks(i + (bi + 1) * 16); d[`${bi + 1}-${i}`] = durOf(bi + 1, i);
  }));
  state.status.waves = w; state.status.durations = d;
}

const DEFAULTS = {
  sound:  { file: "", play: "One-shot", startOn: "Now", stopOn: "Bar", loopBars: 0, volume: 80, anim: "Flash on hit", idle: 35, choke: "None" },
  dj:     { press: "Tap", deck: "Both", anim: "Solid", idle: 35, dj: { serato: { action: "Sampler slot 1" }, djay: { action: "Sampler slot 1" } } },
  lights: { look: "Candle Light", press: "Latch", anim: "Breathe", idle: 35, memo: "", choke: "Looks" },
  key:    { keys: ["⌘", "…"], app: "Serato DJ Pro", press: "Tap", anim: "Solid", idle: 35 },
  stop:   { anim: "Solid", idle: 35 },
  empty:  { anim: "Solid", idle: 0 },
};
const COLOR = { sound: "gold", dj: "cyan", lights: "amber", key: "white", stop: "red", empty: "off" };

function loadInto(d, bank, i, it) {   // it = { path, name, kind, bars, dur }
  const loop = it.kind !== "sound", old = pad(bank, i, d);
  DEVS[d].banks[bank - 1].pads[i] = { type: "sound", name: it.name, color: old.type === "empty" ? (loop ? "purple" : "gold") : old.color, file: it.path,
    play: loop ? "Toggle" : "One-shot", startOn: loop ? "Bar" : "Now", stopOn: "Bar", loopBars: loop ? (it.bars || 4) : 0, volume: 80, anim: loop ? "Pulse to beat" : "Flash on hit", idle: 35, choke: "None" };
  if (it.dur) DUR[it.path.split("/").pop().replace(/\.\w+$/, "")] = it.dur;
  delete V[keyOf(bank, i, d)];
}
const ibFind = id => INBOX.find(x => x.id === id);
const PROFILES = { "mf3d": "Midi Fighter 3D", "synido-tempopad": "Synido TempoPAD" };

const handlers = {
  ready() { send(); sendLibrary(); sendLive(); },
  bank({ bank }) { cur().bank = bank; cur().meta.hwBank = bank; ev({ kind: "midi", text: `ch4 note ${bank - 1} → <b>bank ${bank}</b>` }); send(); },
  mode({ mode }) { state.config.ui = { ...(state.config.ui || {}), mode }; send(); },
  // v0.9 Lights: settings saved in config.lights; frames are only counted (no controller in the browser).
  lightsSet({ patch }) { state.config.lights = { ...(state.config.lights || {}), ...(patch || {}) }; send(); },
  lightsFrame({ rgb }) { window.__devBridge.lightsFrames = (window.__devBridge.lightsFrames || 0) + (Array.isArray(rgb) && rgb.length === 48 ? 1 : 0); window.__devBridge.lightsLast = rgb; },
  setPad({ bank, pad: i, patch }) {
    Object.assign(pad(bank, i), patch);
    if ("phraseBars" in patch && !PLENS.includes(+patch.phraseBars)) delete pad(bank, i).phraseBars;   // v0.6: null (or junk) = global
    if (["loopBars", "play", "file", "startOn"].some(f => f in patch)) { delete V[keyOf(bank, i)]; sendLive(); }
    rebuildMedia(); send();
  },
  setVolume({ bank, pad: i, volume }) { pad(bank, i).volume = Math.max(0, Math.min(100, Math.round(volume))); volCount++; send(); },
  setType({ bank, pad: i, type }) {
    const P = cur().banks[bank - 1].pads, old = P[i];
    P[i] = { type, name: type === "empty" ? "Empty" : type === "stop" ? "Stop all" : old.type === "empty" ? "New pad" : old.name,
      color: old.color === "off" || type === "empty" ? COLOR[type] : old.color, ...clone(DEFAULTS[type]) };
    delete V[keyOf(bank, i)];
    rebuildMedia(); send();
  },
  setSide({ key, patch }) { Object.assign(cur().sides[key], patch); send(); },
  clear({ bank, pad: i }) { handlers.setType({ bank, pad: i, type: "empty" }); ev({ kind: "toast", text: "Pad cleared" }); },
  test(m) {
    if (m.side) {
      const s = cur().sides[m.side];
      ev({ kind: "side", device: state.device, key: m.side, down: true }); setTimeout(() => ev({ kind: "side", device: state.device, key: m.side, down: false }), 160);
      ev({ kind: "midi", text: `ch4 note ${(cur().controller || { sideNotes: {} }).sideNotes[m.side]} → <b>${s.name}</b>` });
      return;
    }
    trigger(m.bank, m.pad, true); sendLive(); setTimeout(() => { trigger(m.bank, m.pad, false); sendLive(); }, 160);
  },
  trigger({ bank, pad: i, down }) {
    if (SLICE && !SLICE.frozen && SLICE.bank === bank && down && i !== SLICE.pad) { slicePress(i); return; }   // slice mode: other pads play slices
    if (SLICE && !SLICE.frozen && SLICE.bank === bank && !down && i !== SLICE.pad) return;
    if (!down && SLICE && SLICE.bank === bank && SLICE.pad === i && !SLICE.frozen) { SLICE = null; ev({ kind: "hit", device: state.device, bank, pad: i, down: false }); sendLive(); return; }
    const k = keyOf(bank, i), before = V[k] ? clone(V[k]) : null;
    trigger(bank, i, down); sendLive();
    clearTimeout(holdT);
    if (down && sliceSet(pad(bank, i))) holdT = setTimeout(() => {   // held past 300 ms: undo the down, slice mode on
      if (before) V[k] = before; else delete V[k];
      SLICE = { device: state.device, bank, pad: i, playing: [] }; sendLive();
    }, 300);
  },
  stopAll({ mode }) { stopAll(mode === "fade" ? "fade" : "bar"); sendLive(); },
  teach(m) {
    const mo = state.config.midiOut, base = ORDER.indexOf(state.device) * 3;
    let ch, n, app;
    if (m.side) { ch = mo.sideChannel + base; n = (cur().controller || { sideNotes: {} }).sideNotes[m.side]; app = "SoundSwitch"; }
    else { const p = pad(m.bank, m.pad); ch = (p.type === "dj" ? mo.djChannel : mo.lightsChannel) + base; n = outNote(state.device, m.bank, m.pad);
      app = p.type === "lights" ? "SoundSwitch" : state.config.djApp === "djay" ? "djay" : "Serato"; }
    state.status.teach = { bank: m.side ? null : m.bank, pad: m.side ? null : m.pad, side: m.side || null, ch, note: n, port: mo.portName, app, at: Date.now() };
    send();
  },
  loadToPad({ device, bank, pad: i, path }) {
    const tg = tagFind(path);
    if (tg) { loadInto(device || state.device, bank, i, { path, name: tg.name, kind: tg.kind, dur: tg.dur, bars: tg.bars }); rebuildMedia(); send(); sendLive(); return; }
    const it = LIB_ITEMS.find(x => path.endsWith("/" + x[1]));
    loadInto(device || state.device, bank, i, it ? { path, name: it[0], kind: it[2], dur: it[3], bars: it[6] } : { path, name: path.split("/").pop().replace(/\.\w+$/, ""), kind: "sound" });
    rebuildMedia(); send(); sendLive();
  },
  preview({ path }) { log("preview", path); },
  previewStop() { log("preview stop"); },
  libraryFolder() { state.libFolder = "/Volumes/DJ/Music/Wedding Drops"; ev({ kind: "toast", text: "Folder picked · Wedding Drops" }); sendLibrary(); },
  libraryRescan() { setTimeout(() => { sendLibrary(); ev({ kind: "rescanned", count: Q.has("emptylib") ? 0 : LIB_ITEMS.length + (Q.has("fallback") ? 0 : TAGGED.length), fallback: Q.has("fallback") }); }, 700); },   // b9: like a real scan, so "Scanning…" shows
  chooseFile({ bank, pad: i }) { handlers.setPad({ bank, pad: i, patch: { file: "/Volumes/DJ/Samples/picked-sample.wav" } }); },
  djApp({ app }) { state.config.djApp = app; send(); },
  audioOut({ uid, channels }) {
    const d = state.status.audio.devices.find(x => x.uid === uid);
    Object.assign(state.status.audio, { deviceUID: uid, deviceName: d ? d.name : "System output", channels });
    send();
  },
  // v0.4 clock cmds (§7)
  clock({ source }) { if (["link", "djay", "auto"].includes(source)) state.config.clock.source = source; send(); sendLive(); },
  clockSet({ patch }) {
    const c = state.config.clock, p = patch || {};
    if ("oscPort" in p && Number.isInteger(+p.oscPort) && +p.oscPort >= 1024 && +p.oscPort <= 65535) c.oscPort = +p.oscPort;
    if ("oscOffsetMs" in p && isFinite(+p.oscOffsetMs)) c.oscOffsetMs = Math.max(-100, Math.min(100, +p.oscOffsetMs));
    if ("dropFx" in p) c.dropFx = !!p.dropFx;
    if (Array.isArray(p.dropFxSections)) c.dropFxSections = p.dropFxSections.map(String);
    send(); sendLive();
  },
  phraseSet({ patch }) {   // v0.6 §5: merge, bad values dropped
    const c = state.config.phrase, p = patch || {};
    if ("bars" in p && PLENS.includes(+p.bars)) c.bars = +p.bars;
    if ("rings" in p && typeof p.rings === "boolean") c.rings = p.rings;
    send(); sendLive();
  },
  sectionAction({ section, pad: k }) { const a = state.config.clock.sectionActions; if (k) a[section] = k; else delete a[section]; send(); },
  link({ enabled }) { state.status.link.enabled = enabled; state.status.link.peers = enabled ? 2 : 0; send(); sendLive(); },

  // ─── v0.3: devices ───
  device({ device }) { if (!DEVS[device]) return; state.device = device; state.config.ui = { ...(state.config.ui || {}), device }; rebuildMedia(); send(); sendLive(); },
  addDevice({ profile }) {
    if (ORDER.length >= 2) { ev({ kind: "toast", text: "Up to 2 controllers at once" }); return; }
    const id = profile === "mf3d" ? (DEVS.mf3d ? "mf3d-2" : "mf3d") : (DEVS.tempopad ? "tempopad-2" : "tempopad");
    DEVS[id] = profile === "mf3d" ? makeMf3d(id, emptyBanks(4)) : makeTempo(id, emptyBanks(4), false);
    ORDER.push(id); state.device = id; ev({ kind: "toast", text: `Added ${DEVS[id].meta.name}` }); rebuildMedia(); send(); sendLive();
  },
  removeDevice({ device }) {
    if (ORDER.length < 2 || !DEVS[device]) return;
    ORDER = ORDER.filter(x => x !== device); delete DEVS[device];
    if (state.device === device) state.device = ORDER[0];
    rebuildMedia(); send(); sendLive();
  },
  movePad({ from, to, copy }) {
    const fd = from.device || state.device, td = to.device || state.device;
    const A = DEVS[fd].banks[from.bank - 1].pads, Bp = DEVS[td].banks[to.bank - 1].pads;
    const a = A[from.pad], b = Bp[to.pad];
    delete V[keyOf(from.bank, from.pad, fd)]; delete V[keyOf(to.bank, to.pad, td)];
    if (copy) Bp[to.pad] = clone(a);
    else { Bp[to.pad] = a; A[from.pad] = b && b.type !== "empty" ? b : EMPTY(); }
    rebuildMedia(); send(); sendLive();
  },
  ledTest({ device }) { ev({ kind: "toast", text: `LED test · colour sweep on ${(DEVS[device || state.device] || cur()).meta.name}` }); },
  ledShow({ device, velocities }) { state.ledShow = { device, until: Date.now() + 60000 }; log("ledShow", device, velocities && velocities.length); send(); },
  ledShowEnd() { state.ledShow = null; send(); },
  setLedColor({ device, color, velocity }) { const d = DEVS[device]; if (d) { d.meta.palette = { ...(d.meta.palette || {}), [color]: velocity }; } send(); },
  setLedLevels({ device, dim, bright }) { log("ledLevels", device, dim, bright); send(); },
  learnStart() { state.learn = { active: true, sources: ["Synido TempoPad P16", "Midi Fighter 3D"] }; send(); },
  learnProbe(m) { log("learnProbe", m); },
  learnSave({ profile, addDevice }) { ev({ kind: "toast", text: `Saved profile ${profile && profile.id}` }); state.learn = null; if (addDevice) handlers.addDevice({ profile: profile && profile.id }); else send(); },
  learnStop() { state.learn = null; send(); },

  // ─── v0.3: inbox ───
  inboxAdd({ paths }) {
    (paths || []).forEach(p => {
      const name = p.split("/").pop().replace(/\.\w+$/, ""), m = name.match(/(\d{2,3})/), bpm = m && +m[1] >= 70 && +m[1] <= 180 ? +m[1] : null;
      INBOX.push({ id: "ib" + (++ibN), path: p, name, kind: bpm ? "loop" : "sound", dur: bpm ? 4 * 4 * 60 / bpm : 1.2, bpm, bars: bpm ? 4 : null,
        bpmFrom: bpm ? "name" : null, barsFrom: bpm ? "audio" : null, wholeBars: true, conf: .7, status: "new", peaks: peaks(ibN, 32) });
    });
    ev({ kind: "toast", text: `Added ${(paths || []).length} to the Inbox` }); sendLibrary();
  },
  inboxRename({ id, name }) { const x = ibFind(id); if (x && name) x.name = name; sendLibrary(); },
  inboxSetKind({ id, kind }) { const x = ibFind(id); if (x) { x.kind = kind; if (kind === "loop" && !x.bars) { x.bars = 4; x.barsFrom = "user"; } } sendLibrary(); },
  setBars({ id, path, bars }) { const x = id ? ibFind(id) : INBOX.find(y => y.path === path); if (x) { x.bars = bars; x.barsFrom = "user"; x.wholeBars = true; } sendLibrary(); },
  setBpm({ id, path, bpm }) { const x = id ? ibFind(id) : INBOX.find(y => y.path === path); if (x) { x.bpm = bpm; x.bpmFrom = "user"; } sendLibrary(); },
  inboxAssign({ id, device, bank, pad: i }) {
    const x = ibFind(id); if (!x) return;
    loadInto(device || state.device, bank, i, { path: `${state.libFolder}/${x.name}.wav`, name: x.name, kind: x.kind, bars: x.bars, dur: x.dur });
    x.status = "assigned"; rebuildMedia(); send(); sendLive(); sendLibrary();
  },
  inboxImportAll() {
    const n = INBOX.filter(x => x.status === "new");
    n.forEach(x => LIB_ITEMS.push([x.name, x.name + ".wav", x.kind, x.dur, x.bpm, null, x.bars, x.bpmFrom, x.barsFrom]));
    INBOX = INBOX.filter(x => x.status !== "new");
    ev({ kind: "toast", text: `Imported ${n.length} into the library` }); sendLibrary();
  },
  inboxRemove({ id }) { INBOX = INBOX.filter(x => x.id !== id); sendLibrary(); },
  inboxClear() { INBOX = []; sendLibrary(); },
  inboxPreview({ id }) { log("inbox preview", id); },

  // ─── v0.7: tags, auto-tag, saved searches, load-to-bank (§6) ───
  tagSet({ path, patch }) {
    log("tagSet", path, JSON.stringify(patch)); (window.__devBridge.sent = window.__devBridge.sent || []).push({ cmd: "tagSet", path, patch: clone(patch) });
    const x = tagFind(path);
    setTimeout(() => {
      if (Q.has("tagslow")) return;   // never answers (save timeout test)
      if (!x || Q.has("tagfail")) { ev({ kind: "tagged", path, ok: false, error: x ? "the file is locked" : "not in the library" }); return; }
      if (!x.t) x.t = { name: x.name, source: null, publisher: null, type: null, said: null, tags: [], use: [], origin: null, auto: [], user: [], status: { said: "done", ai: "done" }, v: 2 };
      for (const k of Object.keys(patch || {})) {
        if (!["name", "source", "publisher", "type", "said", "tags", "use"].includes(k)) continue;
        const v = patch[k]; x.t[k] = Array.isArray(v) ? v.map(s => String(s).trim().toLowerCase()).filter(Boolean) : v == null || v === "" ? (k === "said" ? "" : null) : String(v);
        x.t.auto = x.t.auto.filter(a => a !== k); if (!x.t.user.includes(k)) x.t.user.push(k);
      }
      x.t.v = 2;
      ev({ kind: "tagged", path, ok: true }); sendLibrary();
    }, 250);
  },
  tagAuto({ path }) {
    const x = tagFind(path); if (!x) return;
    if (x.t) x.t.status = { ...(x.t.status || {}), ai: "pending" };
    sendLibrary();
    setTimeout(() => { if (x.t) { x.t.status.ai = "done"; if (!x.t.user.includes("tags") && !x.t.tags.includes("retagged")) { x.t.tags.push("retagged"); if (!x.t.auto.includes("tags")) x.t.auto.push("tags"); } } sendLibrary(); }, 1500);
  },
  autotagNow() {
    AUTOTAG = { ...AUTOTAG, state: "working" }; sendLibrary();
    setTimeout(() => { TAGGED.forEach(x => { if (x.t && x.t.status) x.t.status.ai = "done"; }); AUTOTAG = { ...AUTOTAG, state: "idle", done: AUTOTAG.done + AUTOTAG.pending, pending: 0, lastOK: Date.now() }; sendLibrary(); }, 1500);
  },
  savedSearch({ op, name, q, chip }) {
    if (op === "add" && name) { SAVED = SAVED.filter(s => !(s.q === (q || "") && (s.chip || null) === (chip || null))); SAVED.push({ name: String(name).slice(0, 40), q: q || "", chip: chip || null }); SAVED = SAVED.slice(-24); }
    if (op === "remove") SAVED = SAVED.filter(s => !(s.name === name && s.q === (q || "") && (s.chip || null) === (chip || null)));
    sendLibrary();
  },
  loadBank({ bank, device, paths }) {
    const d = device || state.device, B = DEVS[d] && DEVS[d].banks[bank - 1]; if (!B) return;
    const list = (paths || []).slice(0, 16);
    bankSnap = { d, bank, pads: clone(B.pads) };
    list.forEach((p, i) => handlers.loadToPad({ device: d, bank, pad: i, path: p }));
    (window.__devBridge.sent = window.__devBridge.sent || []).push({ cmd: "loadBank", bank, paths: list.slice() });
    if (!list.length) { ev({ kind: "toast", text: "None of those sounds could be read" }); return; }
    ev({ kind: "bankLoaded", bank, count: list.length, device: d });
    ev({ kind: "toast", text: `Loaded ${list.length} on bank ${bank}` });   // like native
  },
  undoLoadBank() {
    if (!bankSnap) { ev({ kind: "toast", text: "Nothing to undo" }); return; }
    const b = bankSnap.bank; DEVS[bankSnap.d].banks[b - 1].pads = bankSnap.pads; bankSnap = null;
    rebuildMedia(); send(); sendLive(); ev({ kind: "toast", text: `Bank ${b} put back` });
  },
};
let volCount = 0;

// ─── v0.5 loop editor fakes ───
let SLICE = null, holdT = 0;
const KEYS = {};   // file → { n, from } (fake key analysis; setKey = "user")
const EDEF = { key: 0, formant: false, screw: 100, chop: false, chopPattern: "stutter", reverse: false, trimStart: 0, trimEnd: 1, fadeIn: 0, fadeOut: 0, gain: 0 };
const sliceSet = p => p && p.type === "sound" && p.edit && p.edit.slices && p.edit.slices.count > 0 ? p.edit.slices : null;
const DECK = Q.has("nodeck") ? null : { deck: 1, n: 19, name: "F#m", camelot: "11A" };
const KN = n => (n % 2 ? ["Cm","C#m","Dm","Ebm","Em","Fm","F#m","Gm","G#m","Am","Bbm","Bm"][((n - 1) / 2 + 9) % 12] : ["C","Db","D","Eb","E","F","F#","G","Ab","A","Bb","B"][n / 2]);
const KC = n => `${(Math.floor(n / 2) * 7 + 7) % 12 + 1}${n % 2 ? "A" : "B"}`;
const fromN = n => n % 2 ? { root: ((n - 1) / 2 + 9) % 12, minor: true } : { root: n / 2, minor: false };
const toN = k => k.minor ? 2 * ((k.root + 3) % 12) + 1 : 2 * k.root;
function matchSemis(fn, tn) { const f = fromN(fn), t = fromN(tn); const tgt = f.minor === t.minor ? t.root : f.minor ? (t.root + 9) % 12 : (t.root + 3) % 12;
  let d = ((tgt - f.root) % 12 + 12) % 12; if (d >= 6) d -= 12; return d; }
function keyOfFile(file, i) { if (KEYS[file]) return KEYS[file]; return KEYS[file] = { n: [1, 11, 14, 1][i % 4], from: "audio" }; }   // Am, Dm, G, Am
function fakeWave(seed, beats) {   // 400 peaks + hits (file fractions), the design's generator
  const n = 400, out = []; let x = seed; const rnd = () => (x = (x * 9301 + 49297) % 233280) / 233280;
  const hits = []; for (let b = 0; b < beats * 2; b++) if (rnd() > .32 || b % 4 === 0) hits.push({ at: b / (beats * 2), v: .55 + rnd() * .45, len: .015 + rnd() * .03 });
  for (let i = 0; i < n; i++) { const f = i / n; let v = .06 + rnd() * .05;
    for (const h of hits) { const d = f - h.at; if (d >= 0 && d < h.len * 3) v = Math.max(v, h.v * Math.exp(-d / h.len) * (.85 + rnd() * .15)); }
    out.push(+v.toFixed(3)); }
  return { peaks: out, hits };
}
function normEdit(raw) {   // like PadEdit.json: only non-defaults; slices only when count > 0
  const out = {};
  for (const k in raw) { if (k === "slices") continue; if (raw[k] != null && raw[k] !== EDEF[k]) out[k] = raw[k]; }
  if (raw.slices && raw.slices.count > 0) out.slices = raw.slices;
  return Object.keys(out).length ? out : null;
}
function setEdit(b, i, patch) {
  const p = pad(b, i), raw = clone(p.edit || {});
  for (const k in patch) { if (k === "slices") continue; if (patch[k] === null) delete raw[k]; else raw[k] = patch[k]; }
  if ("slices" in patch) { if (patch.slices === null) delete raw.slices; else { raw.slices = raw.slices || {}; for (const k in patch.slices) { if (patch.slices[k] === null) delete raw.slices[k]; else raw.slices[k] = patch.slices[k]; } } }
  const e = normEdit(raw); if (e) p.edit = e; else delete p.edit;
  send(); editInfo(b, i);
}
function editInfo(b, i) {
  const p = pad(b, i); if (!p || p.type !== "sound" || !p.file) return;
  const bars = +p.loopBars || 0, beats = bars ? bars * 4 : 8, w = fakeWave(7 + i * 13 + b * 3, beats), e = Object.assign({}, EDEF, p.edit || {});
  const s = e.reverse ? 1 - e.trimEnd : e.trimStart, t = e.reverse ? 1 - e.trimStart : e.trimEnd;
  const hk = w.hits.map(h => ({ at: ((e.reverse ? 1 - h.at : h.at) - s) / (t - s), v: h.v })).filter(o => o.at > 0 && o.at < 1);
  const onsets = hk.map(o => +o.at.toFixed(4)).sort((a, c) => a - c);
  const S = e.slices && e.slices.count > 0 ? e.slices : null, n = S ? S.count : 0, grid = Array.from({ length: n }, (_, k) => k / (n === 15 ? 16 : n));
  let marks = [];
  // like Slicer.hitMarks: strongest hits first, at least 1/(2·count) apart (and from 0), gaps filled from the grid
  function hitMarks() {
    const gap = 1 / (2 * n), m = [0];
    for (const o of [...hk].sort((a, c) => c.v - a.v)) { if (m.length >= n) break; if (m.every(x => Math.abs(x - o.at) >= gap)) m.push(+o.at.toFixed(4)); }
    for (const g of grid) { if (m.length >= n) break; if (m.every(x => Math.abs(x - g) >= gap / 2)) m.push(g); }
    return m.sort((a, c) => a - c);
  }
  if (S) marks = S.marks && S.marks.length === n ? S.marks : S.by === "hits" && hk.length ? hitMarks() : grid;
  const k = keyOfFile(p.file, i), to = ((k.n + 2 * (((e.key % 12) + 12) % 12)) % 24);
  setTimeout(() => ev({ kind: "editInfo", device: state.device, bank: b, pad: i, peaks: w.peaks, dur: +(bars ? bars * 4 * 60 / 124 : durOf(b, i)).toFixed(3), bars, beats: bars ? beats : null,
    bpm: bars ? 124 : null, edit: clone(p.edit || {}), onsets, marks, semitones: e.key + (e.screw < 100 ? 12 * Math.log2(e.screw / 100) : 0), timeFactor: e.screw < 100 ? 2 : 1, keptBeats: bars ? Math.max(1, Math.round((e.trimEnd - e.trimStart) * beats)) : null, playsBeats: bars ? Math.max(1, Math.round((e.trimEnd - e.trimStart) * beats)) * (e.screw < 100 ? 2 : 1) : null,
    key: { n: k.n, name: KN(k.n), camelot: KC(k.n), from: k.from, result: { n: to, name: KN(to), camelot: KC(to) } },
    deckKey: DECK ? Object.assign({ match: matchSemis(k.n, DECK.n) }, DECK) : null }), 40);   // async + a little late, like the render thread
}
function sliceLive() {
  if (!SLICE) return null;
  const S = sliceSet(pad(SLICE.bank, SLICE.pad, SLICE.device)); if (!S) { SLICE = null; return null; }
  const slots = Array.from({ length: 16 }, (_, j) => { const x = j < SLICE.pad ? j : j - 1; return j === SLICE.pad || x >= S.count ? null : x; });
  return { device: SLICE.device, bank: SLICE.bank, pad: SLICE.pad, count: S.count, slots, playing: SLICE.playing.slice() };
}
function slicePress(slot) {   // a slice pad pressed while slice mode is on
  const L = sliceLive(); if (!L) return; const idx = L.slots[slot]; if (idx == null) return;
  SLICE.playing = [idx]; clearTimeout(slicePress.h); slicePress.h = setTimeout(() => { if (SLICE) { SLICE.playing = []; sendLive(); } }, 500); sendLive();
}
Object.assign(handlers, {
  editInfo({ bank, pad: i }) { editInfo(bank, i); },
  editSet({ bank, pad: i, patch }) { if (pad(bank, i).type !== "sound") { ev({ kind: "toast", text: "Edit works on sound pads" }); return; } setEdit(bank, i, patch || {}); },
  editReset({ bank, pad: i }) { delete pad(bank, i).edit; send(); editInfo(bank, i); ev({ kind: "toast", text: "Back to the original" }); },
  screwIt({ bank, pad: i }) { setEdit(bank, i, { screw: 75, chop: true, chopPattern: "stutter" }); ev({ kind: "toast", text: "Screwed: 75 % + chop" }); },
  matchKey({ bank, pad: i }) {
    if (!DECK) { ev({ kind: "toast", text: "Match key needs djay playing a track (OSC on)" }); return; }
    const p = pad(bank, i), k = keyOfFile(p.file, i), s = matchSemis(k.n, DECK.n);
    setEdit(bank, i, { key: s || null });
    ev({ kind: "toast", text: `Key ${KN(k.n)} · ${KC(k.n)} → ${KN((k.n + 2 * ((s + 12) % 12)) % 24)} (deck ${DECK.deck}: ${DECK.name} · ${DECK.camelot})` });
  },
  setKey({ path, key, bank, pad: i }) { if (key == null) delete KEYS[path]; else KEYS[path] = { n: key, from: "user" }; if (bank != null && i != null) editInfo(bank, i); },
  slicePlay(m) { log("slicePlay", m.bank, m.pad, "slice", m.slice); },
  sliceStop() { log("sliceStop"); },
});

window.webkit = { messageHandlers: { openpad: { postMessage(msg) {
  console.log("[dev-bridge] →", JSON.stringify(msg));
  const h = handlers[msg.cmd];
  if (!h) { console.warn("[dev-bridge] unknown cmd", msg.cmd); return; }
  if (!state) { boot.then(() => h(msg), () => {}); return; }
  setTimeout(() => h(msg), 0);   // async like the real bridge
} } } };
window.__devBridge = { V, handlers, liveFrame, DEVS, send, sendLibrary, ev, stats: () => ({ setVolume: volCount }),
  // v0.5 test hooks: slice(bank, pad, playing[]) freezes slice mode (null = off); slicePress(slot) = a slice pad pressed
  slice(b, i, playing = []) { SLICE = b == null ? null : { device: state.device, bank: b, pad: i, playing, frozen: true }; sendLive(); }, slicePress };

// Same demo pads as the design (bank 2 loops/hooks, bank 1 last pad empty for the drag shot) + Part B fields.
function demoBanks(banks) {
  const b1 = banks[0].pads, b2 = banks[1].pads;
  b1[0].choke = "Horns"; b1[0].volume = 92; b1[3].choke = "Horns"; b1[2].volume = 70; b1[6].volume = 100; b1[7].volume = 60; b1[9].volume = 65; b1[13].volume = 75; b1[14].volume = 85;
  b1[15] = EMPTY();
  const L = (name, file, color, bars, extra = {}) => ({ type: "sound", name, color, file: `samples/${file}`, play: "Toggle", startOn: "Bar", stopOn: "Bar", loopBars: bars, volume: 80, anim: "Pulse to beat", idle: 35, choke: "None", ...extra });
  b2[0] = L("Loop drums", "loop-drums.wav", "purple", 4, { choke: "Drums" });
  b2[1] = L("Loop bass", "loop-bass.wav", "purple", 4, { choke: "Bass", volume: 72 });
  b2[1].phraseBars = 16;   // v0.6: per-pad phrase override (pill "N/16")
  b2[2] = L("Loop keys", "loop-keys.wav", "purple", 4, { startOn: "Phrase", stopOn: "Phrase" });   // v0.6: waits for the phrase
  b2[3] = L("Loop vox", "loop-vox.wav", "pink", 4, { volume: 66 });
  if (!Q.has("noedit")) b2[3].edit = Object.assign({ key: 2, formant: true, fadeIn: 60, fadeOut: 180, trimEnd: .75,   // v0.5: demo edit
    slices: { count: 8, by: "grid", mode: "oneshot", reverse: [3], startOn: "Beat", marks: [0, .125, .25, .4, .5, .625, .75, .875] } },
    Q.has("screw") ? { screw: 75, chop: true, chopPattern: "stutter" } : {});
  b2[4] = { type: "sound", name: "Hook A", color: "pink", file: "samples/hook-a.wav", play: "One-shot", startOn: "Bar", loopBars: 0, volume: 80, anim: "Flash on hit", idle: 35, choke: "Hooks" };
  b2[5] = { ...b2[4], name: "Hook B", file: "samples/hook-b.wav" };
  banks[2].pads.forEach((p, i) => { if (p.type === "lights") p.choke = i === 3 ? "None" : "Looks"; });
  return banks;
}
const emptyBanks = n => Array.from({ length: n }, (_, k) => ({ name: `Bank ${k + 1}`, color: ["gold", "purple", "cyan", "white"][k % 4], pads: Array.from({ length: 16 }, EMPTY) }));
function tempoBanks() {
  const B = emptyBanks(4);
  B[0].name = "Drum kit"; B[0].color = "green"; B[1].name = "Vocal hits"; B[1].color = "pink";
  const S = (name, file, color, extra = {}) => ({ type: "sound", name, color, file: `samples/${file}`, play: "One-shot", startOn: "Now", loopBars: 0, volume: 80, anim: "Flash on hit", idle: 35, choke: "None", ...extra });
  const P = B[0].pads;
  P[0] = S("Kick", "kick.wav", "red"); P[1] = S("Clap", "clap.wav", "orange"); P[2] = S("Snare roll", "riser.wav", "amber"); P[3] = S("Sub drop", "sub.wav", "red");
  P[4] = S("Shaker loop", "loop-drums.wav", "green", { play: "Toggle", startOn: "Bar", loopBars: 2, anim: "Pulse to beat" });
  P[5] = S("Conga loop", "loop-drums.wav", "green", { play: "Toggle", startOn: "Bar", loopBars: 4, anim: "Pulse to beat" });
  P[8] = S("Whoosh", "whoosh.wav", "cyan"); P[9] = S("Bell", "bell.wav", "gold");
  B[1].pads[0] = S("Hey!", "count.wav", "pink"); B[1].pads[1] = S("Ho!", "count.wav", "pink");
  return B;
}
function makeMf3d(id, banks, controller, sides) {
  return { banks, sides: sides || {}, controller, bank: 1, meta: { id, name: id === "mf3d" ? "Midi Fighter 3D" : "Midi Fighter 3D (2)", profile: "mf3d",
    connected: !Q.has("disc"), port: Q.has("disc") ? "" : "USB MIDI Device", grid: { rows: 4, cols: 4 }, view: "mf3d", led: "mf3d", ring: true, banks: banks.length,
    bankMode: "noteOffset", sides: Object.keys(sides || {}).map(key => ({ key, label: (sides[key] || {}).name || key })), learned: true, hwBank: 1,
    barOrder: [1, 2, 3, 4], palette: { off: 0, red: 15, orange: 27, amber: 27, gold: 39, lime: 51, green: 63, cyan: 75, blue: 87, purple: 99, pink: 111, white: 124 } } };
}
function makeTempo(id, banks, connected = true) {
  return { banks, sides: {}, controller: null, bank: 1, meta: { id, name: "TempoPAD", profile: "synido-tempopad", connected, port: connected ? "Synido TempoPad P16" : "",
    grid: { rows: 4, cols: 4 }, view: "grid", led: "none", ring: false, banks: banks.length, bankMode: "app", sides: [], learned: false, hwBank: null, barOrder: [1, 2, 3, 4], palette: {} } };
}

const boot = fetch("../Resources/default-config.json").then(r => r.json()).then(config => {
  // Schema 2 carries devices[]; schema 1 has banks/sides/controller at the top. Take the MF3D from either.
  const d0 = Array.isArray(config.devices) && config.devices[0] || null;
  const mBanks = demoBanks(clone(d0 ? d0.banks : config.banks)), mSides = clone(d0 ? d0.sides : config.sides);
  const ctl = clone(config.controller || { notes: [39,38,37,36, 43,42,41,40, 47,46,45,44, 51,50,49,48], sideNotes: { "left-0": 23, "left-1": 24, "left-2": 25, "right-0": 20, "right-1": 21, "right-2": 22 } });
  delete config.devices;
  DEVS.mf3d = makeMf3d("mf3d", mBanks, ctl, mSides);
  ORDER = ["mf3d"];
  if (!Q.has("onedev")) { DEVS.tempopad = makeTempo("tempopad", tempoBanks()); ORDER.push("tempopad"); }
  config.ui = { mode: ["perform", "lights"].includes(Q.get("mode")) ? Q.get("mode") : "load" };
  config.clock = Object.assign({ source: "auto", oscPort: 10000, oscOffsetMs: 0, dropFx: false, dropFxSections: ["Drop"], sectionActions: {} }, config.clock || {},
    Q.has("dropfx") ? { dropFx: true } : {}, ["link", "djay", "auto"].includes(Q.get("source")) ? { source: Q.get("source") } : {});
  config.phrase = Object.assign({ bars: 8, rings: false }, config.phrase || {},
    PLENS.includes(+Q.get("phrasebars")) ? { bars: +Q.get("phrasebars") } : {}, Q.has("phrings") ? { rings: true } : {});
  const startDev = DEVS[Q.get("device")] ? Q.get("device") : "mf3d";
  DEVS[startDev].bank = Math.max(1, Math.min(4, +(Q.get("bank") || 1) || 1));
  state = {
    version: Q.has("neutral") ? "v0.7.0 · build 10" : "v0.7.0 · build 10 · dev",
    device: startDev, devices: [], learn: null, ledShow: null,
    bank: 1,
    libFolder: "/Volumes/DJ/Music/OpenPad Sounds",
    config,
    status: {
      controller: { connected: false, name: "" },
      link: { enabled: !Q.has("nolink"), bpm: 124.0, peers: Q.has("nolink") ? 0 : 2, bar: 17, beat: 3, playing: true },
      audio: { deviceUID: "usb-4out", deviceName: "USB Audio 4-out", channels: [3, 4], devices: [
        { uid: "builtin", name: "MacBook Pro Speakers", outs: 2 },
        { uid: "usb-4out", name: "USB Audio 4-out", outs: 4 },
        { uid: "blackhole", name: "BlackHole 16ch", outs: 16 },
      ] },
      midiOut: "OpenPad Out",
      playing: [], queued: [], waves: {}, durations: {}, teach: null,
      deckKey: DECK,   // v0.5
    },
  };
  project();
  rebuildMedia();
  seedDemo();
  if (Q.has("teach")) {
    const b = state.bank, i = Math.max(0, Math.min(15, +(Q.get("pad") || 0) || 0)), p = pad(b, i), mo = config.midiOut;
    state.status.teach = { bank: b, pad: i, side: null, ch: p.type === "dj" ? mo.djChannel : mo.lightsChannel, note: outNote(state.device, b, i),
      port: mo.portName, app: p.type === "lights" ? "SoundSwitch" : "Serato", at: Date.now() };
  }
  if (Q.has("phpeak")) document.body.classList.add("ph-peak");   // v0.6 shots: downbeat tick frozen at its peak (.ph-peak)
  if (Q.has("slice")) SLICE = { device: "mf3d", bank: 2, pad: 3, playing: [2], frozen: true };
  if (!STILL) setInterval(sendLive, 1000 / 15);   // ~15 Hz like the engine
  return state;
}).catch(e => {
  console.error("[dev-bridge] could not load ../Resources/default-config.json (serve the app folder over http, not file://)", e);
  const t = document.querySelector(".toast"); if (t) { t.textContent = "Dev bridge: could not load default-config.json (serve over http)"; t.classList.add("show"); }
  throw e;
});
})();
