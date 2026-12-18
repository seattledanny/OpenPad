// OpenPad v0.5 LOOP EDITOR. Port of the design's edit.js onto real data.
// Bridge: pad.edit, (editSet / editReset / screwIt / matchKey / editInfo / setKey, slicePlay / sliceStop,
// status.deckKey, live.slice). Render functions, class names, drag maths and the Keys helpers come from the design; the data layer is real:
//   pad.edit (config) = the truth, with a local copy so a click shows at once (the engine's echo replaces it).
//   editInfo (event) = waveform 400 peaks, beats, key, onsets, marks; cached per device/bank-pad + file.
//   live.slice = slice mode on the controller picture (Perform + Load).
// Hooks in app.js: renderPanel() inserts Edit.render(p, bank, sel); update → Edit.onUpdate(); event editInfo → Edit.onInfo(ev);
// applyLive() → Edit.applyLive(). pad.edit is NOT in the panel key: Edit.refresh() redraws only this section.
(() => {
const Q = new URLSearchParams(location.search);
const DEV_LOG = Q.has("dev");
const E$ = (s, r = document) => r.querySelector(s);
const E$$ = (s, r = document) => [...r.querySelectorAll(s)];
const cl = (v, a, b) => Math.max(a, Math.min(b, v));
const minus = s => String(s).replace("-", "−");
const A = () => window.OpenPadApp;   // app.js helpers
const esc = s => A().esc(s), led = c => A().led(c), padOf = (b, i) => A().padOf(b, i);
const send = m => { A().post(Object.assign({ device: A().dev }, m)); if (DEV_LOG) console.log("[edit] →", JSON.stringify(m)); };
const clone = o => o == null ? o : JSON.parse(JSON.stringify(o));

// ─── Keys (UI copy of Keys.swift: root 0-11 from C, minor flag). Engine numbering = djay 0...23 (even = major root n/2, odd = its relative minor). ───
const MAJ = ["C","Db","D","Eb","E","F","F#","G","Ab","A","Bb","B"];
const MIN = ["Cm","C#m","Dm","Ebm","Em","Fm","F#m","Gm","G#m","Am","Bbm","Bm"];
const keyName = k => (k.minor ? MIN : MAJ)[((k.root % 12) + 12) % 12];
const camelot = k => { const maj = k.minor ? (k.root + 3) % 12 : k.root; return ((maj * 7 % 12 + 7) % 12 + 1) + (k.minor ? "A" : "B"); };
const label = k => `${keyName(k)} · ${camelot(k)}`;
const transpose = (k, s) => ({ root: ((k.root + s) % 12 + 12) % 12, minor: k.minor });
const fromN = n => n == null || !Number.isInteger(+n) || !(n >= 0 && n <= 23) ? null : n % 2 === 0 ? { root: n / 2, minor: false } : { root: ((n - 1) / 2 + 9) % 12, minor: true };
const toN = k => k.minor ? 2 * ((k.root + 3) % 12) + 1 : 2 * k.root;
function parseKey(s) {
  s = String(s || "").trim(); let m = s.match(/^(\d{1,2})\s*([AB])$/i);
  if (m) { const n = +m[1]; if (n < 1 || n > 12) return null; const maj = ((n - 8) * 7 % 12 + 12) % 12; const minor = m[2].toUpperCase() === "A"; return { root: minor ? (maj + 9) % 12 : maj, minor }; }
  m = s.match(/^([A-Ga-g])([#b]?)\s*(m|min|minor|maj|major)?$/); if (!m) return null;
  const r = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 }[m[1].toUpperCase()] + (m[2] === "#" ? 1 : m[2] === "b" ? -1 : 0);
  return { root: (r + 12) % 12, minor: !!m[3] && !m[3].startsWith("maj") };
}
function matchSemis(from, to) {   // same Camelot number, keep the loop's mode; tie → −6
  const tgt = from.minor === to.minor ? to.root : from.minor ? (to.root + 9) % 12 : (to.root + 3) % 12;
  let d = ((tgt - from.root) % 12 + 12) % 12; if (d >= 6) d -= 12; return d;
}
const screwSemis = s => s < 100 ? 12 * Math.log2(s / 100) : 0;
const st = v => `${v > 0 ? "+" : v < 0 ? "−" : "±"}${Math.abs(v) % 1 ? Math.abs(v).toFixed(1) : Math.abs(v)} st`;

const CHOP = [["stutter", "Stutter", "01224566"], ["skip", "Skip", "01-34-67"], ["quarter", "Repeat 1/4", "01014545"]];
const DEF = { key: 0, formant: false, screw: 100, chop: false, chopPattern: "stutter", reverse: false, trimStart: 0, trimEnd: 1, fadeIn: 0, fadeOut: 0, gain: 0 };
const val = (e, k) => { const v = e[k] ?? DEF[k]; return typeof DEF[k] === "number" ? (isFinite(+v) ? +v : DEF[k]) : typeof DEF[k] === "boolean" ? !!v : v; };
const slc = e => e.slices && e.slices.count ? e.slices : null;
const isOrig = e => Object.keys(DEF).every(k => val(e, k) === DEF[k]) && !slc(e);

// ─── Data: pad.edit (config, local copy) + editInfo cache ───
const kOf = (b, i) => `${A().dev}/${b}-${i}`;
const LOC = {}, SEEN = {}, INFO = {}, REQ = {}, TO = {};
let drag = null;
function ed(b, i) {   // local copy of pad.edit; replaced whenever the config's copy changes (engine echo = truth). Never mid-drag.
  const k = kOf(b, i), cs = JSON.stringify(padOf(b, i).edit || {});
  if (!LOC[k] || (SEEN[k] !== cs && !drag)) { SEEN[k] = cs; LOC[k] = clone(padOf(b, i).edit || {}); }
  return LOC[k];
}
function upsample(pk) { const n = pk.length; return Array.from({ length: 400 }, (_, j) => +pk[Math.min(n - 1, Math.floor(j * n / 400))] || 0); }
function info(b, i, p) {
  const k = kOf(b, i), I = INFO[k];
  if (I && I.file === p.file) return I;
  if (REQ[k] !== p.file) { REQ[k] = p.file; askInfo(k, b, i, p.file, 0); }
  return info0(b, i, p);
}
function askInfo(k, b, i, file, n) {   // no answer in 4 s → ask once more, then show it (never "Reading…" forever)
  send({ cmd: "editInfo", bank: b, pad: i });
  clearTimeout(TO[k]); TO[k] = setTimeout(() => {
    if (INFO[k] && INFO[k].file === file || REQ[k] !== file) return;
    if (n < 1) { askInfo(k, b, i, file, n + 1); return; }
    INFO[k] = Object.assign(info0(b, i, padOf(b, i)), { pending: false, file, error: "no answer from the app (pick the pad again to retry)" });
    delete REQ[k]; if (curOk() && CUR.b === b && CUR.i === i) { if (drag || keyTyping()) pending = true; else refresh(); }
  }, 4000);
}
function info0(b, i, p) {   // until editInfo comes: the 64-peak strip from status.waves, no ticks, no key
  const s = A().st(), pk = (s.waves || {})[`${b}-${i}`], bars = +p.loopBars || 0;
  return { pending: true, file: p.file, peaks: pk && pk.length ? upsample(pk) : Array(400).fill(.04), onsets: [], marks: [], bars, beats: bars ? bars * 4 : null,
    dur: +(s.durations || {})[`${b}-${i}`] || 0, bpm: null, own: null, keyFrom: null, deckKey: null };
}
function fromEvent(ev, b, i) {
  if (ev.error) { const f = info0(b, i, padOf(b, i)); f.pending = false; f.error = String(ev.error); return f; }   // file can't be read: show the engine's words
  const own = ev.key && typeof ev.key === "object" ? fromN(+ev.key.n) : fromN(ev.keyN);
  const dk = ev.deckKey && typeof ev.deckKey === "object" && ev.deckKey.n != null ? { deck: ev.deckKey.deck, key: fromN(+ev.deckKey.n) } : null;
  const pk = Array.isArray(ev.peaks) && ev.peaks.length ? (ev.peaks.length === 400 ? ev.peaks.map(Number) : upsample(ev.peaks)) : Array(400).fill(.04);
  return { peaks: pk, onsets: (ev.onsets || []).map(Number), marks: (ev.marks || []).map(Number), bars: +ev.bars || 0, beats: +ev.beats || null,
    dur: +ev.dur || 0, bpm: +ev.bpm || null, own, keyFrom: ev.key && ev.key.from || ev.keyFrom || null, deckKey: dk && dk.key ? dk : null,
    keptBeats: +ev.keptBeats || null, playsBeats: +ev.playsBeats || null };   // engine's numbers (the readout uses the live local copy: same formula, no lag)
}
// Deck key: live status.deckKey first (it moves with djay), else what editInfo carried.
function deckKey(I) {
  const d = A().st().deckKey;
  if (d && d.n != null && fromN(+d.n)) return { deck: d.deck, key: fromN(+d.n) };
  return d === null ? null : I.deckKey;
}
const qOf = I => I.bars && I.beats ? I.beats / I.bars : 4;   // beats per bar

let TAB = ["key", "screw", "slices", "extras"].includes(Q.get("tab")) ? Q.get("tab") : "key", playing = null, holdPrev = false, lastSig = "", pending = false;

// ─── Geometry: everything on the waveform is drawn in PLAY ORDER (Reverse mirrors the picture and the trims) ───
function view(e, I) {
  const rev = val(e, "reverse"), ts = val(e, "trimStart"), te = val(e, "trimEnd");
  const s = rev ? 1 - te : ts, t = rev ? 1 - ts : te;
  const pk = rev ? I.peaks.slice().reverse() : I.peaks.slice();
  const S = slc(e), marks = S ? marksOf(S, I) : [];
  const sl = marks.map((m, k) => ({ k, a: s + m * (t - s), b: s + (k + 1 < marks.length ? marks[k + 1] : 1) * (t - s), rev: S && (S.reverse || []).includes(k) }));
  for (const x of sl) if (x.rev) { const a = Math.round(x.a * 400), b = Math.round(x.b * 400); pk.splice(a, b - a, ...pk.slice(a, b).reverse()); }
  return { rev, s, t, pk, sl, S };
}
const okMarks = (m, n) => Array.isArray(m) && m.length === n && m[0] === 0 && m.every((x, k) => x >= 0 && x < 1 && (k === 0 || x > m[k - 1]));
// Marks in use: the user's dragged marks > the engine's (by hits) > the grid.
const marksOf = (S, I) => okMarks(S.marks, S.count) ? S.marks : okMarks(I.marks, S.count) ? I.marks : gridMarks(S.count);
function gridMarks(n) { const parts = n === 15 ? 16 : n; return Array.from({ length: n }, (_, k) => k / parts); }
const path = (pk, a = 0, b = 400) => { let top = "", bot = ""; for (let i = a; i < b; i++) { const h = cl(pk[i], 0, 1) * 46; top += `${i},${(50 - h).toFixed(1)} ${i + 1},${(50 - h).toFixed(1)} `; bot = `${i + 1},${(50 + h).toFixed(1)} ${i},${(50 + h).toFixed(1)} ` + bot; } return `M${top}${bot}Z`; };
const pc = f => `${(f * 100).toFixed(3)}%`;
const keptOf = (e, I) => Math.max(1, Math.round((val(e, "trimEnd") - val(e, "trimStart")) * (I.beats || 8)));

function livePlaying(b, i) {   // slice indexes playing for this pad (live.slice, slice mode on the controller)
  const L = A().live, ls = L && L.slice;
  return ls && ls.device === A().dev && +ls.bank === b && +ls.pad === i && Array.isArray(ls.playing) ? ls.playing.map(Number) : [];
}
function waveHTML(p, e, I, b, i) {
  const V = view(e, I), beats = I.beats || 8, bars = I.bars || 0, q = qOf(I);
  const ms2f = ms => I.dur ? ms / 1000 / I.dur : 0;
  const fi = Math.min(ms2f(val(e, "fadeIn")), V.t - V.s), fo = Math.min(ms2f(val(e, "fadeOut")), V.t - V.s);
  let grid = "", ruler = "";
  if (!I.pending) for (let k = 0; k <= beats; k++) { const f = k / beats, bar = k % q === 0;
    grid += `<i class="${bar ? "b4" : ""}" style="left:${pc(f)}"></i>`;
    if (bar && k < beats && bars) ruler += `<span style="left:${pc(f)}">${V.rev ? bars - k / q : k / q + 1}</span>`; }
  const keptBeats = keptOf(e, I);
  const pl = new Set(livePlaying(b, i)); if (playing != null) pl.add(playing);
  const x = A().stateOf(b, i), on = x.s === "play" || x.s === "loop" || x.s === "stopping";
  return `
  <div class="ed-wave ${V.rev ? "rev" : ""} ${V.S ? "sliced" : ""} ${on ? "playing" : ""}" style="--c:${led(p.color)};--ps:${V.s.toFixed(4)};--pw:${(V.t - V.s).toFixed(4)};--p:${on ? cl(+x.p || 0, 0, 1) : 0}" data-ed-wave>
    <div class="ed-ruler">${ruler}${V.rev ? `<em class="ed-revtag">◀ Reversed</em>` : ""}</div>
    <div class="ed-area" data-ed-area>
      <div class="ed-grid">${grid}</div>
      <svg class="ed-svg" viewBox="0 0 400 100" preserveAspectRatio="none">
        <path class="dim" d="${path(V.pk)}"/>
        <path class="kept" d="${path(V.pk, Math.round(V.s * 400), Math.round(V.t * 400))}"/>
        ${V.sl.filter(x => x.rev).map(x => `<rect class="revsl" x="${x.a * 400}" y="0" width="${(x.b - x.a) * 400}" height="100"/>`).join("")}
        ${V.sl.filter(x => pl.has(x.k)).map(x => `<rect class="playsl" x="${x.a * 400}" y="0" width="${(x.b - x.a) * 400}" height="100"/>`).join("")}
        ${fi > 0 ? `<polygon class="fade" points="${V.s * 400},0 ${(V.s + fi) * 400},0 ${V.s * 400},100"/><line class="ramp" x1="${V.s * 400}" y1="100" x2="${(V.s + fi) * 400}" y2="0"/>` : ""}
        ${fo > 0 ? `<polygon class="fade" points="${V.t * 400},0 ${(V.t - fo) * 400},0 ${V.t * 400},100"/><line class="ramp" x1="${(V.t - fo) * 400}" y1="0" x2="${V.t * 400}" y2="100"/>` : ""}
      </svg>
      <div class="ed-out l" style="width:${pc(V.s)}"></div><div class="ed-out r" style="width:${pc(1 - V.t)}"></div>
      ${V.sl.map(x => x.k === 0 ? "" : `<div class="ed-mk ${(x.b - x.a) < 0.05 ? "tight" : ""}" data-ed-mk="${x.k}" style="left:${pc(x.a)}" title="Drag to move slice ${x.k + 1} · snaps to hits and 1/16 · ⌥ = free"><b>${x.k + 1}</b></div>`).join("")}
      <div class="ed-fh" data-ed-fade="fadeIn" style="left:${pc(V.s + fi)}" title="Fade in · drag"></div>
      <div class="ed-fh" data-ed-fade="fadeOut" style="left:${pc(V.t - fo)}" title="Fade out · drag"></div>
      <div class="ed-trim s" data-ed-trim="${V.rev ? "trimEnd" : "trimStart"}" style="left:${pc(V.s)}" title="Trim start · snaps to beats${bars ? " · ⌥ = free" : ""}"><i></i></div>
      <div class="ed-trim e" data-ed-trim="${V.rev ? "trimStart" : "trimEnd"}" style="left:${pc(V.t)}" title="Trim end · snaps to beats${bars ? " · ⌥ = free" : ""}"><i></i></div>
      <b class="ed-head"></b>
    </div>
    ${V.S ? `<div class="ed-lane">${V.sl.map(x => `<div class="ed-sl ${x.rev ? "rv" : ""} ${pl.has(x.k) ? "pl" : ""} ${(x.b - x.a) < 0.05 ? "tight" : ""}" style="left:${pc(x.a)};width:${pc(x.b - x.a)}">
      <button class="ed-slp" data-ed-slplay="${x.k}" title="Play slice ${x.k + 1}">${pl.has(x.k) ? "■" : "▶"}<span>${x.k + 1}</span></button>
      <button class="ed-slr ${x.rev ? "on" : ""}" data-ed-slrev="${x.k}" title="Reverse slice ${x.k + 1}">⇄</button></div>`).join("")}</div>` : ""}
    ${I.error ? `<div class="hint-s ed-err">Can't read this file: ${esc(I.error)}</div>` : ""}
    <div class="ed-read"><span>${bars ? `Kept <b>${keptBeats % q ? keptBeats + " beats" : keptBeats / q + (keptBeats === q ? " bar" : " bars")}</b> of ${bars}` : `Kept <b>${((V.t - V.s) * (I.dur || 0)).toFixed(2)} s</b>`}</span>
      ${val(e, "screw") < 100 && bars ? `<span>→ plays as <b>${+(keptBeats * 2 / q).toFixed(2)} bars</b></span>` : ""}
      ${V.S ? `<span><b>${V.S.count}</b> slices</span>` : ""}<span class="grow"></span><span class="ed-legend"><i class="lg-t"></i>trim <i class="lg-f"></i>fade${V.S ? ` <i class="lg-m"></i>slice` : ""}</span></div>
  </div>`;
}

// ─── Small controls (own attribute names: the app's .seg[data-k] / .slider handlers must not catch them) ───
const eseg = (k, opts, on, cls = "") => `<div class="seg full ed-seg ${cls}" data-ek="${k}">${opts.map(([v, t]) => `<button data-v="${v}" class="${String(v) === String(on) ? "on" : ""}">${t}</button>`).join("")}</div>`;
const sw = (k, on, t = "") => `<button class="ed-sw ${on ? "on" : ""}" data-ed-tog="${k}" role="switch" aria-checked="${on}"><i></i></button>${t ? `<span class="ed-swt">${t}</span>` : ""}`;
const rng = (k, v, min, max, txt, cls = "") => { const f = (v - min) / (max - min);
  return `<div class="ed-rng ${cls}" data-ed-rng="${k}" data-min="${min}" data-max="${max}" style="--f:${f}"><div class="fill"></div><div class="thumb"></div></div><span class="val ed-val">${txt}</span>`; };

function keyTab(e, I) {
  const k = val(e, "key"), own = I.own, to = own ? transpose(own, k) : null;
  const dk = deckKey(I), ms = dk && own ? matchSemis(own, dk.key) : null;
  const src = I.keyFrom === "user" ? "you" : I.keyFrom || "";
  return `
    <div class="ed-keyline"><span class="from">${own ? label(own) : "—"}</span><span class="arr">→</span><span class="to ${k ? "moved" : ""}">${to ? label(to) : k ? st(k) : "—"}</span>
      ${val(e, "screw") < 100 ? `<span class="ed-also">+ screw ${st(+screwSemis(val(e, "screw")).toFixed(1))}</span>` : ""}</div>
    <div class="row"><label>Transpose</label>
      <div class="ed-step"><button data-ed-step="-1" title="Down a semitone">−</button><span class="v">${st(k)}</span><button data-ed-step="1" title="Up a semitone">+</button></div>
      <span class="hint-s ed-tempo">tempo stays</span></div>
    <div class="ed-semi" data-ed-semi title="−12 … +12 semitones · click or drag">${Array.from({ length: 25 }, (_, j) => { const s = j - 12;
      return `<i class="${s === 0 ? "zero" : ""} ${s % 12 === 0 && s ? "oct" : ""} ${(k > 0 && s > 0 && s <= k) || (k < 0 && s < 0 && s >= k) ? "in" : ""} ${s === k ? "cur" : ""}" data-s="${s}"></i>`; }).join("")}
      <span class="ed-semi-lbl"><em>−12</em><em>0</em><em>+12</em></span></div>
    <div class="row"><label>Formant</label>${sw("formant", val(e, "formant"), "Keep vocals natural")}</div>
    ${val(e, "screw") < 100 && val(e, "formant") ? `<div class="hint-s">Screw is on: the whole sound is tape-style, so formant has no effect until Screw is off.</div>` : ""}
    <div class="ed-match ${dk ? "" : "none"}">
      ${dk ? `<span class="dot live"></span><span class="dk">${dk.deck != null ? `Deck ${esc(dk.deck)}` : "djay"}: <b>${label(dk.key)}</b></span>
        ${own ? `<button class="btn sm primary" data-ed-act="matchKey" ${ms === k ? "disabled" : ""}>${ms === k ? "Matched" : "Match key"}</button>
        <span class="ed-ms">${ms === k ? "in key with the deck" : `sets ${st(ms)}`}</span>`
        : `<button class="btn sm primary" disabled>Match key</button><span class="ed-ms">no loop key yet: type it below</span>`}`
      : `<span class="dot"></span><span class="dk">No deck key from djay</span><span class="ed-ms">Turn on djay sync to match</span>`}
    </div>
    <div class="row ed-own"><label>Loop key</label>
      <label class="ed-keyfix"><input data-ed-key value="${own ? esc(keyName(own)) : ""}" placeholder="—" spellcheck="false" title="Type a key: Am, F#m, Bb or 8A. Enter = save. Empty + Enter = back to auto">
        <span class="mono">${own ? camelot(own) : ""}</span>${own && src ? `<i class="src src-${esc(I.keyFrom)}">${esc(src)}</i>` : ""}</label></div>
    <div class="hint-s">${I.pending ? "Reading the loop…" : own ? "Wrong key? Type it (Am, F#m, 8A) and press Enter. Same as the BPM fix in the Inbox." : "No key found yet. Type it (Am, F#m, 8A) and press Enter."}</div>`;
}
function screwTab(e, I) {
  const on = val(e, "screw") < 100, s = on ? val(e, "screw") : 75, chop = val(e, "chop"), pat = CHOP.find(c => c[0] === val(e, "chopPattern")) || CHOP[0];
  const bars = I.bars || 0, q = qOf(I), kept = keptOf(e, I);
  return `
    <div class="row"><label>Screw</label>${sw("screw", on)}${rng("screw", s, 60, 100, `${s}%`, on ? "" : "off")}</div>
    <div class="ed-screwnote ${on ? "" : "off"}"><b>${st(+screwSemis(s).toFixed(1))}</b> pitch drop, tape style
      <span>half-time: ${bars ? `this ${+(kept / q).toFixed(2)} bar loop covers <b>${+(kept * 2 / q).toFixed(2)} bars</b>` : "loop covers 2× bars"}</span></div>
    <div class="row"><label>Chop</label>${sw("chop", chop)}${eseg("chopPattern", CHOP.map(c => [c[0], c[1]]), pat[0], "chips" + (chop ? "" : " off"))}</div>
    <div class="ed-steps ${chop ? "" : "off"}" title="One bar in 1/8 notes: number = which 1/8 of the bar plays, – = silence">${[...pat[2]].map((c, j) =>
      `<i class="${c === "-" ? "rest" : c !== String(j) ? "moved" : ""}">${c === "-" ? "–" : +c + 1}</i>`).join("")}</div>
    <button class="btn ed-screwit ${on && chop ? "on" : ""}" data-ed-act="screwIt"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M4 7c4 0 4 10 8 10s4-10 8-10"/></svg>Screw it<em>75% + chop</em></button>`;
}
function slicesTab(e, I) {
  const S = e.slices || {}, n = S.count || 0, on = n > 0;
  const moved = on && okMarks(S.marks, n);
  return `
    <div class="row"><label>Slices</label>${eseg("slices.count", [[0, "Off"], [4, "4"], [8, "8"], [15, "15"]], n)}</div>
    <div class="ed-dis ${on ? "" : "off"}">
      <div class="row"><label>Cut by</label>${eseg("slices.by", [["grid", "Beat grid"], ["hits", "Hits"]], S.by || "grid")}</div>
      <div class="row"><label>Each slice</label>${eseg("slices.mode", [["oneshot", "One-shot"], ["gate", "Gate"]], S.mode || "oneshot")}</div>
      <div class="row"><label>Start on</label>${eseg("slices.startOn", [["Now", "Now"], ["Beat", "Beat"], ["1/8", "1/8"]], S.startOn || "Now")}</div>
      <div class="hint-s">${(S.mode || "oneshot") === "gate" ? "Gate: a slice plays while you hold its pad." : "One-shot: a slice plays to its end. A new slice cuts the last one."}
        Reverse one slice with <b>⇄</b> under it on the waveform.${moved ? ` <button class="link-btn" data-ed-act="resetMarks">Reset marks</button>` : ""}</div>
    </div>
    <div class="ed-hold ${on ? "" : "off"}">
      <div class="mini">${Array.from({ length: 16 }, (_, j) => { const held = j === 5, idx = j < 5 ? j : j - 1;
        return `<i class="${held ? "held" : idx < n ? "s" : ""}" style="--lv:${n > 1 ? 1 - .65 * idx / (n - 1) : 1}"></i>`; }).join("")}</div>
      <div class="tx"><b>Hold to slice</b>Hold the pad on the controller: the other pads become its slices. Tap still plays it.</div>
      <button class="btn sm" data-ed-act="holdPreview" ${on ? "" : "disabled"} title="Shows slice mode on the controller picture while you hold">Hold to see</button>
    </div>`;
}
function extrasTab(e) {
  const g = val(e, "gain");
  return `
    <div class="row"><label>Reverse</label>${sw("reverse", val(e, "reverse"), "Whole loop backwards")}</div>
    <div class="row"><label>Fade in</label>${rng("fadeIn", val(e, "fadeIn"), 0, 2000, `${val(e, "fadeIn")} ms`)}</div>
    <div class="row"><label>Fade out</label>${rng("fadeOut", val(e, "fadeOut"), 0, 2000, `${val(e, "fadeOut")} ms`)}</div>
    <div class="row"><label>Gain</label>${rng("gain", g, -24, 12, `${g > 0 ? "+" : ""}${minus(g.toFixed(1))} dB`, "ctr")}</div>
    <div class="hint-s">Trim, fades and slice marks are also on the waveform: drag the lime handles.</div>
    <button class="btn ed-reset-big" data-ed-act="reset" ${isOrig(e) ? "disabled" : ""}>Reset to original</button>`;
}
const TABS = [["key", "Key"], ["screw", "Screw · Chop"], ["slices", "Slices"], ["extras", "Extras"]];
const tabOn = (t, e) => t === "key" ? val(e, "key") !== 0 || val(e, "formant") : t === "screw" ? val(e, "screw") < 100 || val(e, "chop")
  : t === "slices" ? !!slc(e) : val(e, "reverse") || val(e, "fadeIn") || val(e, "fadeOut") || val(e, "gain") || val(e, "trimStart") > 0 || val(e, "trimEnd") < 1;

function chips(e) {
  const c = [];
  if (val(e, "key")) c.push(["key", `Key ${st(val(e, "key"))}`]);
  if (val(e, "formant")) c.push(["key", "Formant"]);
  if (val(e, "screw") < 100) c.push(["screw", `Screw ${val(e, "screw")}%`]);
  if (val(e, "chop")) c.push(["screw", "Chop"]);
  if (slc(e)) c.push(["slices", `${e.slices.count} slices`]);
  if (val(e, "reverse")) c.push(["extras", "Rev"]);
  if (val(e, "trimStart") > 0 || val(e, "trimEnd") < 1) c.push(["extras", "Trim"]);
  if (val(e, "fadeIn") || val(e, "fadeOut")) c.push(["extras", "Fades"]);
  if (val(e, "gain")) c.push(["extras", `${val(e, "gain") > 0 ? "+" : ""}${minus(val(e, "gain").toFixed(1))} dB`]);
  return c;
}

let CUR = null;   // { b, i, p, dev } the pad the panel shows
const sigOf = (b, i) => JSON.stringify([padOf(b, i).edit || null, A().st().deckKey || null]);
function render(p, b, i) {
  p = padOf(b, i);   // always the freshest pad (the panel key leaves pad.edit out)
  if (!CUR || CUR.b !== b || CUR.i !== i || CUR.dev !== A().dev) { if (playing != null) send({ cmd: "sliceStop" }); playing = null; holdPrev = false; }
  CUR = { b, i, p, dev: A().dev };
  lastSig = sigOf(b, i); pending = false;
  const e = ed(b, i), I = info(b, i, p), orig = isOrig(e), ch = chips(e);
  const body = { key: keyTab, screw: screwTab, slices: slicesTab, extras: extrasTab }[TAB](e, I);
  return `
  <div class="p-sec ed" data-ed="${b}-${i}">
    <div class="ed-top"><div class="eyebrow">Edit</div>
      ${orig ? `<span class="ed-safe">original file · untouched</span>` : `<span class="ed-badge">Edited</span><span class="ed-safe">file untouched</span>
      <button class="link-btn ed-reset" data-ed-act="reset" title="Back to the original sound (removes every edit on this pad)">Reset to original</button>`}</div>
    ${waveHTML(p, e, I, b, i)}
    <div class="ed-sum">${ch.length ? ch.map(([t, x]) => `<button class="ed-chip" data-ed-tab="${t}">${x}</button>`).join("") : `<span class="ed-none">No edits yet</span>`}</div>
    <div class="ed-tabs" role="tablist">${TABS.map(([t, x]) => `<button data-ed-tab="${t}" class="${TAB === t ? "on" : ""}">${x}${tabOn(t, e) ? "<i></i>" : ""}</button>`).join("")}</div>
    <div class="ed-body" data-tab="${TAB}">${body}</div>
  </div>`;
}
const curOk = () => !!CUR && CUR.dev === A().dev && A().bank === CUR.b && A().sel === CUR.i && A().mode === "load";
const keyTyping = () => { const a = document.activeElement; return !!(a && a.matches && a.matches(".panel [data-ed-key]")); };
function refresh() {   // redraw only the Edit section (never the whole panel: keeps the scroll and other fields)
  const box = E$(".panel .ed"); if (!box || !curOk()) return;
  const P = E$(".panel .scroll"), y = P ? P.scrollTop : 0;
  box.outerHTML = render(CUR.p, CUR.b, CUR.i); if (P) P.scrollTop = y;
  applySliceView();
}
// Every change: local first (instant), then ONE editSet with only the changed keys (null = back to default).
function set(patch) {
  const e = ed(CUR.b, CUR.i);
  for (const [k, v] of Object.entries(patch)) {
    if (k === "slices") {
      if (v === null) delete e.slices;
      else { e.slices = Object.assign(e.slices || {}, v); for (const sk in v) if (v[sk] === null) delete e.slices[sk]; }
      continue;
    }
    if (v === null || v === DEF[k]) delete e[k]; else e[k] = v;
  }
  sendEdit(patch);
  refresh();
}
// One editSet. If the config's copy hasn't changed 1.5 s later and the local copy still differs, the engine didn't take it: show the truth again.
function sendEdit(patch) {
  const b = CUR.b, i = CUR.i, k = kOf(b, i), before = SEEN[k];
  send({ cmd: "editSet", bank: b, pad: i, patch });
  clearTimeout(sendEdit[k]); sendEdit[k] = setTimeout(() => {
    if (drag || SEEN[k] !== before || JSON.stringify(padOf(b, i).edit || {}) !== before) return;
    if (JSON.stringify(LOC[k] || {}) === before) return;
    delete LOC[k]; A().toast("Edit not applied · showing what the app has"); refresh();
  }, 1500);
}
// How long a slice rings (for the ▶ → ■ state when it was started from the editor; slice mode itself comes from live.slice).
function sliceMs(k) {
  const e = ed(CUR.b, CUR.i), I = info(CUR.b, CUR.i, CUR.p), V = view(e, I), x = V.sl[k]; if (!x) return 900;
  const frac = (x.b - x.a) / ((V.t - V.s) || 1), scr = val(e, "screw");
  let sec;
  if (I.bars) { const bpm = A().bpm() || I.bpm; if (!bpm) return 900; sec = keptOf(e, I) * (scr < 100 ? 2 : 1) * 60 / bpm; }
  else sec = (V.t - V.s) * (I.dur || 0) * (scr < 100 ? 100 / scr : 1);
  return cl(frac * sec * 1000, 150, 20000);
}

// ─── Events ───
document.addEventListener("click", ev => {
  const t = ev.target; if (!t.closest || !t.closest(".panel .ed") || !curOk()) return;
  const e = ed(CUR.b, CUR.i), I = info(CUR.b, CUR.i, CUR.p);
  const tab = t.closest("[data-ed-tab]"); if (tab) { TAB = tab.dataset.edTab; refresh(); return; }
  const sb = t.closest(".ed-seg button");
  if (sb) { const k = sb.parentElement.dataset.ek; let v = sb.dataset.v; if (k === "slices.count") v = +v;
    if (sb.classList.contains("on")) return;   // same value: nothing to send
    if (k.startsWith("slices.")) { const f = k.slice(7);
      if (f === "count") { if (!v) { holdPrev = false; set({ slices: null }); return; } const rv = (e.slices && e.slices.reverse || []).filter(x => x < v);
        set({ slices: Object.assign({ count: v, marks: null }, e.slices && e.slices.reverse && rv.length !== e.slices.reverse.length ? { reverse: rv } : {}) }); return; }
      set({ slices: { [f]: v, ...(f === "by" ? { marks: null } : {}) } }); return; }
    set({ [k]: v }); return; }
  const tg = t.closest("[data-ed-tog]");
  if (tg) { const k = tg.dataset.edTog;
    if (k === "screw") set({ screw: val(e, "screw") < 100 ? null : 75 }); else set({ [k]: !val(e, k) || null }); return; }
  const stp = t.closest("[data-ed-step]"); if (stp) { const v = cl(val(e, "key") + +stp.dataset.edStep, -12, 12); if (v !== val(e, "key")) set({ key: v || null }); return; }
  const pl = t.closest("[data-ed-slplay]");
  if (pl) { const k = +pl.dataset.edSlplay;
    clearTimeout(sliceMs.h);
    if (playing === k || livePlaying(CUR.b, CUR.i).includes(k)) { playing = null; send({ cmd: "sliceStop" }); }
    else { playing = k; send({ cmd: "slicePlay", bank: CUR.b, pad: CUR.i, slice: k }); sliceMs.h = setTimeout(() => { if (playing === k) { playing = null; refresh(); } }, sliceMs(k)); }
    refresh(); return; }
  const rv = t.closest("[data-ed-slrev]");
  if (rv && e.slices) { const k = +rv.dataset.edSlrev, r = new Set(e.slices.reverse || []); r.has(k) ? r.delete(k) : r.add(k);
    set({ slices: { reverse: [...r].sort((a, b) => a - b) } }); return; }
  const act = t.closest("[data-ed-act]"); if (!act || act.disabled) return;
  switch (act.dataset.edAct) {   // the engine toasts for reset / screwIt / matchKey (one toast, its words)
    case "reset": for (const k in e) delete e[k]; holdPrev = false; send({ cmd: "editReset", bank: CUR.b, pad: CUR.i }); refresh(); break;
    case "screwIt": send({ cmd: "screwIt", bank: CUR.b, pad: CUR.i }); Object.assign(e, { screw: 75, chop: true, chopPattern: "stutter" }); TAB = "screw"; refresh(); break;
    case "matchKey": { send({ cmd: "matchKey", bank: CUR.b, pad: CUR.i }); const dk = deckKey(I);
      if (I.own && dk) { const s = matchSemis(I.own, dk.key); if (s) e.key = s; else delete e.key; refresh(); } } break;
    case "resetMarks": set({ slices: { marks: null } }); break;
  }
});
// Hold-to-see: slice mode on the controller picture while the button is held (purely visual, no command)
document.addEventListener("pointerdown", ev => { const h = ev.target.closest && ev.target.closest(".panel [data-ed-act=holdPreview]"); if (!h || h.disabled) return; holdPrev = true; applySliceView(); });
const holdEnd = () => { if (holdPrev) { holdPrev = false; applySliceView(); } };
document.addEventListener("pointerup", holdEnd); document.addEventListener("pointercancel", holdEnd); window.addEventListener("blur", holdEnd);
// Loop key fix (Enter = setKey; empty + Enter = back to auto; Esc = back)
document.addEventListener("keydown", ev => {
  const inp = ev.target.closest && ev.target.closest(".panel [data-ed-key]"); if (!inp || !curOk()) return;
  const I = info(CUR.b, CUR.i, CUR.p);
  if (ev.key === "Enter") { ev.preventDefault();
    const txt = inp.value.trim(), k = txt ? parseKey(txt) : null;
    if (txt && !k) { inp.classList.add("bad"); A().toast("Not a key · try Am, F#m, Bb or 8A"); return; }
    if (k) { I.own = k; I.keyFrom = "user"; }
    send({ cmd: "setKey", bank: CUR.b, pad: CUR.i, path: CUR.p.file, key: k ? toN(k) : null }); inp.blur(); refresh(); }
  if (ev.key === "Escape") { ev.preventDefault(); ev.stopPropagation(); inp.value = I.own ? keyName(I.own) : ""; inp.classList.remove("bad"); inp.blur(); }
});
document.addEventListener("input", ev => { if (ev.target.matches && ev.target.matches(".panel [data-ed-key]")) ev.target.classList.remove("bad"); });
document.addEventListener("focusout", ev => { if (ev.target.matches && ev.target.matches(".panel [data-ed-key]") && pending) setTimeout(() => { if (!keyTyping()) refresh(); }, 0); });

// Drags: trims (snap to beats), fades (ms), slice marks (snap to hits ±8 px, else 1/16; ⌥ = free), semitone strip, ranges.
// Local redraw while dragging; ONE editSet on release.
document.addEventListener("pointerdown", ev => {
  const t = ev.target; if (!t.closest || !t.closest(".panel .ed") || !curOk() || ev.button !== 0) return;
  const h = t.closest("[data-ed-trim],[data-ed-fade],[data-ed-mk],[data-ed-rng],[data-ed-semi]"); if (!h) return;
  if (h.dataset.edRng === "screw" && val(ed(CUR.b, CUR.i), "screw") >= 100) return;   // the screw range is dimmed while Screw is off
  ev.preventDefault(); try { h.setPointerCapture(ev.pointerId); } catch (_) {}
  drag = { h, id: ev.pointerId, area: (h.closest("[data-ed-area]") || h).getBoundingClientRect() };
  h.classList.add("drag"); move(ev);
});
function move(ev) {
  if (!drag || ev.pointerId !== drag.id) return;
  const { h, area } = drag, e = ed(CUR.b, CUR.i), I = info(CUR.b, CUR.i, CUR.p), V = view(e, I);
  let f = cl((ev.clientX - area.left) / area.width, 0, 1);
  if (h.dataset.edTrim) {
    const beats = I.beats || 8; if (I.bars && !ev.altKey) f = Math.round(f * beats) / beats;
    const isS = h.classList.contains("s"), min = 1 / beats;
    f = isS ? Math.min(f, V.t - min) : Math.max(f, V.s + min);
    const k = h.dataset.edTrim, v = +(V.rev ? 1 - f : f).toFixed(5);
    if (v === val(e, k)) return;
    drag.patch = Object.assign(drag.patch || {}, { [k]: v === DEF[k] ? null : v }); if (v === DEF[k]) delete e[k]; else e[k] = v;
  } else if (h.dataset.edFade) {
    const k = h.dataset.edFade, span = k === "fadeIn" ? f - V.s : V.t - f;
    const max = Math.min(2000, Math.floor((V.t - V.s) * (I.dur || 0) * 100) * 10);   // never longer than the kept region
    const ms = cl(Math.round(span * (I.dur || 0) * 1000 / 10) * 10, 0, max); if (ms === val(e, k)) return;
    drag.patch = Object.assign(drag.patch || {}, { [k]: ms || null }); if (ms) e[k] = ms; else delete e[k];
  } else if (h.dataset.edMk) {
    const k = +h.dataset.edMk, S = e.slices, n = S.count;
    let m = (f - V.s) / ((V.t - V.s) || 1);
    const px = 8 / area.width / ((V.t - V.s) || 1), steps = I.bars ? keptOf(e, I) * 4 : 16;   // 1/16 grid of the KEPT region
    if (!ev.altKey) { const hit = I.onsets.filter(o => o > 0 && o < 1).sort((a, b) => Math.abs(a - m) - Math.abs(b - m))[0];   // onsets = kept-region fractions
      m = hit != null && Math.abs(hit - m) < px ? hit : Math.round(m * steps) / steps; }
    const marks = marksOf(S, I).slice();
    const gap = 1 / (4 * n); m = cl(m, marks[k - 1] + gap, (k + 1 < n ? marks[k + 1] : 1) - gap);
    m = +m.toFixed(5); if (m === marks[k]) return;
    marks[k] = m; S.marks = marks; drag.patch = { slices: { marks } };
  } else if (h.dataset.edSemi != null) {
    const s = cl(Math.round(f * 24) - 12, -12, 12); if (s === val(e, "key")) return; drag.patch = { key: s || null }; if (s) e.key = s; else delete e.key;
  } else if (h.dataset.edRng) {
    const k = h.dataset.edRng, min = +h.dataset.min, max = +h.dataset.max, step = k === "gain" ? .5 : k === "screw" ? 1 : 10;
    const v = +(Math.round((min + f * (max - min)) / step) * step).toFixed(1); if (v === val(e, k)) return;
    drag.patch = { [k]: v === DEF[k] ? null : v }; if (v === DEF[k]) delete e[k]; else e[k] = v;
  }
  refreshKeepDrag();
}
// During a drag we redraw, then re-find the handle so pointer capture follows (same data attrs).
function refreshKeepDrag() {
  const sel = ["edTrim", "edFade", "edMk", "edRng", "edSemi"].map(k => drag.h.dataset[k] != null ? `[data-${k.replace(/[A-Z]/g, c => "-" + c.toLowerCase())}="${drag.h.dataset[k]}"]` : "").find(Boolean);
  const id = drag.id; try { drag.h.releasePointerCapture(id); } catch (_) {}
  refresh();
  const nh = E$(".panel .ed " + sel); if (nh) { drag.h = nh; nh.classList.add("drag"); try { nh.setPointerCapture(id); } catch (_) {} }
}
document.addEventListener("pointermove", move);   // capture on a re-rendered node can miss: track moves on the document too
document.addEventListener("pointerup", ev => { if (!drag || ev.pointerId !== drag.id) return;
  const d = drag; drag = null; d.h.classList.remove("drag");
  if (d.patch && curOk()) sendEdit(d.patch);   // ONE send on release
  refresh(); });
document.addEventListener("pointercancel", ev => { if (!drag || ev.pointerId !== drag.id) return;
  drag = null; if (CUR) delete LOC[kOf(CUR.b, CUR.i)]; refresh(); });   // cancelled: nothing sent, back to the config's copy

// ─── Slice mode on the controller picture (Perform + Load): live.slice, or "Hold to see" in the editor ───
function sliceDesc() {
  const L = A().live, ls = L && L.slice, pads = E$$(".rig .pad");
  if (ls && typeof ls === "object" && ls.device === A().dev && +ls.bank === A().bank && ls.pad != null) {
    const b = +ls.bank, i = +ls.pad, p = padOf(b, i), e = CUR && CUR.b === b && CUR.i === i && CUR.dev === A().dev ? ed(b, i) : (p.edit || {});
    const sl = ls.slots, slots = Array.isArray(sl) ? sl : pads.map((_, j) => sl && sl[j] != null ? sl[j] : null);   // array [slot → idx|null] or {slot: idx}
    return { i, p, S: Object.assign({}, e.slices || {}, { count: +ls.count || 0 }), slots: pads.map((_, j) => slots[j] == null ? null : +slots[j]),
      playing: new Set((ls.playing || []).map(Number)) };
  }
  if (holdPrev && curOk()) {
    const e = ed(CUR.b, CUR.i), S = slc(e); if (!S) return null;
    return { i: CUR.i, p: padOf(CUR.b, CUR.i), S, slots: pads.map((_, j) => { const x = j < CUR.i ? j : j - 1; return j === CUR.i || x >= S.count ? null : x; }),
      playing: new Set(playing != null ? [playing] : []) };
  }
  return null;
}
const setT = (el, v) => { if (el && el.textContent !== String(v)) el.textContent = v; };
const setP = (el, k, v) => { if (el.style.getPropertyValue(k) !== v) el.style.setProperty(k, v); };
function applySliceView() {
  const rig = E$(".rig"), pads = E$$(".rig .pad"); if (!rig || !pads.length || !A()) return;
  const D = sliceDesc(), on = !!(D && D.S.count);
  rig.classList.toggle("slicemode", on);
  if (on) setP(rig, "--sl-bpm", String(Math.round(A().bpm() || 124)));
  const b = A().bank;
  pads.forEach((el, j) => {
    const nm = el.querySelector(".name");
    if (!on) {   // put the real name + colour back (from the config, not a cached copy)
      if (!el.dataset.slm) return;
      delete el.dataset.slm; delete el.dataset.sl;
      el.classList.remove("sl", "sl-held", "sl-play", "sl-off"); el.style.removeProperty("--lv");
      const q = padOf(b, j); setP(el, "--c", led(q.color)); setT(nm, q.type === "empty" ? "" : q.name || "");
      const num = el.querySelector(".num"); if (num) num.textContent = "";
      return;
    }
    el.dataset.slm = "1";
    let num = el.querySelector(".num"); if (!num) { num = document.createElement("span"); num.className = "num"; el.appendChild(num); }
    const idx = D.slots[j], held = j === D.i, used = !held && idx != null && idx < D.S.count;
    el.classList.toggle("sl-held", held);
    el.classList.toggle("sl", used);
    el.classList.toggle("sl-off", !held && !used);
    el.classList.toggle("sl-play", used && D.playing.has(idx));
    setP(el, "--c", led(D.p.color));
    if (held) { setT(num, "HOLD"); setT(nm, `${D.p.name || ""} · slicing`); el.style.removeProperty("--lv"); return; }
    if (!used) { setT(num, ""); setT(nm, "—"); el.style.removeProperty("--lv"); delete el.dataset.sl; return; }
    el.dataset.sl = idx + 1; setT(num, idx + 1); setT(nm, `Slice ${idx + 1}${(D.S.reverse || []).includes(idx) ? " ⇄" : ""}`);
    setP(el, "--lv", (D.S.count > 1 ? 1 - .65 * idx / (D.S.count - 1) : 1).toFixed(3));
  });
  let ban = E$(".sl-banner");
  if (on && !ban) { const fl = E$(".floor"); if (fl) { ban = document.createElement("div"); ban.className = "sl-banner"; fl.appendChild(ban); } }
  if (ban) { ban.hidden = !on;
    if (on) { const h = `<span class="dot"></span><b>Slice mode</b> · ${esc(D.p.name)} · ${D.S.count} slices · ${D.S.mode === "gate" ? "gate" : "one-shot"} · start ${esc(D.S.startOn || "Now")}<em>let go of the pad to exit</em>`;
      if (ban._h !== h) { ban._h = h; ban.innerHTML = h; } } }
}

// ─── Hooks from app.js ───
let lastPl = "";
function applyLive() {   // every live frame (and after every structure render)
  applySliceView();
  if (curOk() && !drag) {   // slice playing state for the editor's lane (from live.slice)
    const s = livePlaying(CUR.b, CUR.i).join(",");
    if (s !== lastPl) { lastPl = s; if (E$(".panel .ed")) { if (keyTyping()) pending = true; else refresh(); } }
  }
}
function onUpdate() {   // after every state update: pad.edit or the deck key changed for the shown pad → redraw the section
  if (!curOk() || !E$(".panel .ed")) return;
  if (sigOf(CUR.b, CUR.i) === lastSig) return;
  if (drag || keyTyping()) { pending = true; return; }
  refresh();
}
function onInfo(ev) {
  if (!ev || ev.bank == null || ev.pad == null) return;
  const dev = ev.device || A().dev, k = `${dev}/${ev.bank}-${ev.pad}`;
  const file = REQ[k] != null ? REQ[k] : dev === A().dev ? padOf(+ev.bank, +ev.pad).file : null;
  clearTimeout(TO[k]);
  INFO[k] = Object.assign(fromEvent(ev, +ev.bank, +ev.pad), { file });
  if (curOk() && dev === A().dev && +ev.bank === CUR.b && +ev.pad === CUR.i && E$(".panel .ed")) {
    if (padOf(CUR.b, CUR.i).file !== file) { delete INFO[k]; delete REQ[k]; }   // an answer for an older file: ask again on redraw
    if (drag || keyTyping()) pending = true; else refresh();
  }
}

window.Edit = { render, refresh, applySliceView, applyLive, onUpdate, onInfo };
})();
