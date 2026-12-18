// wizards.js + wizards.css + dev-wizards.js (v0.3): Learn controller, Color check.
// app.js calls the 5 functions below; nothing else is shared.
// Test in a browser (no Swift): ui/index.html?dev&wizard=learn  or  ?dev&wizard=color[&device=mf3d]
//   dev-wizards.js (auto-loaded with ?dev) fakes learn sources/presses (keys 1-9 0 q-y = pads, b = bank button, s = side).
(() => {
const Q = new URLSearchParams(location.search);
const DEV = Q.has("dev");

// ─── constants ───────────────────────────────────────────────────────────
const NAMES = ["red", "orange", "amber", "gold", "lime", "green", "cyan", "blue", "purple", "pink", "white"];
const HEX = { off: "#3a3f4b", red: "#ff4d5e", orange: "#ff8a3d", amber: "#ffb347", gold: "#f5c542", lime: "#b6f24a", green: "#3ddc84",
  cyan: "#3fd6f0", blue: "#4d8dff", purple: "#a66bff", pink: "#ff6fb5", white: "#f4f6fa" };
const OPENPAD_PALETTE = { off: 0, red: 15, orange: 27, amber: 27, gold: 39, lime: 51, green: 63, cyan: 75, blue: 87, purple: 99, pink: 111, white: 124 };
const LEVEL_MIN = 18, LEVEL_MAX = 33;                 // mf3d ch4 brightness velocities
const KEEPALIVE_MS = 45000;                           // ledShow auto-ends after 60 s native side
const SWEEP_MS = 650;

// ─── tiny helpers ────────────────────────────────────────────────────────
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const pct = level => Math.round((clamp(level, LEVEL_MIN, LEVEL_MAX) - LEVEL_MIN) / (LEVEL_MAX - LEVEL_MIN) * 100);
const slug = s => String(s || "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 40) || "controller";
function post(msg) {
  try { window.webkit.messageHandlers.openpad.postMessage(msg); }
  catch (e) { console.warn("[wizards] no native bridge for", msg); }
}
function hexRgb(h) { const n = parseInt(h.slice(1), 16); return [n >> 16 & 255, n >> 8 & 255, n & 255]; }
function mix(a, b, t) { const A = hexRgb(a), B = hexRgb(b); return "#" + A.map((x, i) => Math.round(x + (B[i] - x) * t).toString(16).padStart(2, "0")).join(""); }

// Palette guess: velocity → { name (nearest anchor), css colour (blended between anchors) }.
function anchorsOf(palette) {
  const seen = new Set(), out = [];
  for (const n of NAMES) { const v = palette && palette[n]; if (v == null || v <= 0 || seen.has(v)) continue; seen.add(v); out.push([v, n]); }
  return out.sort((a, b) => a[0] - b[0]);
}
function guess(v, palette) {
  if (!v) return { name: "off", css: HEX.off };
  const A = anchorsOf(palette || OPENPAD_PALETTE);
  if (!A.length) return { name: "?", css: HEX.white };
  if (v <= A[0][0]) return { name: A[0][1], css: HEX[A[0][1]] };
  if (v >= A[A.length - 1][0]) return { name: A[A.length - 1][1], css: HEX[A[A.length - 1][1]] };
  for (let i = 0; i < A.length - 1; i++) {
    const [v0, n0] = A[i], [v1, n1] = A[i + 1];
    if (v >= v0 && v <= v1) { const t = (v - v0) / (v1 - v0); return { name: t < .5 ? n0 : n1, css: mix(HEX[n0], HEX[n1], t) }; }
  }
  return { name: "?", css: HEX.white };
}

// ─── shared state ────────────────────────────────────────────────────────
let S = null;            // last full state from native
let W = null;            // open wizard: { kind: "color"|"learn", ... }
let root = null, flashT = 0;

function ensureRoot() {
  if (root && document.body.contains(root)) return root;
  root = document.createElement("div");
  root.id = "wizard";
  root.className = "wz";
  root.setAttribute("role", "dialog");
  root.setAttribute("aria-modal", "true");
  root.addEventListener("click", onClick);
  root.addEventListener("input", onInput);
  root.addEventListener("change", onInput);
  document.body.appendChild(root);
  return root;
}
function deviceById(id) {
  const list = (S && S.devices) || [];
  return list.find(d => d.id === id) || list.find(d => d.id === (S && S.device)) || null;
}
function cfgDevice(id) { const L = S && S.config && S.config.devices; return Array.isArray(L) ? L.find(d => d.id === id) : null; }

// ═══ COLOR CHECK ═════════════════════════════════════════════════════════
function openColorCheck(deviceId) {
  close();
  const d = deviceById(deviceId || (S && S.device) || "mf3d") ||
    { id: deviceId || "mf3d", name: "Midi Fighter 3D", led: "mf3d", ring: true, grid: { rows: 4, cols: 4 }, palette: OPENPAD_PALETTE };
  const cd = cfgDevice(d.id) || {};
  const lv = cd.ledLevels || {};
  const palette = { ...OPENPAD_PALETTE, ...(d.palette || {}) };
  W = { kind: "color", step: 1, dev: d, palette, base: 1, per: Math.max(1, (d.grid?.rows || 4) * (d.grid?.cols || 4)),
        active: NAMES[0], picks: {}, view: "bright", levels: { dim: lv.dim ?? 22, bright: lv.bright ?? 33 }, sentAt: 0, msg: "" };
  ensureRoot();
  render();
  if (d.led === "none") return;
  showPage();
  W.keep = setInterval(() => resendShow(), KEEPALIVE_MS);
}
function pageVels() { const out = []; for (let i = 0; i < W.per; i++) { const v = W.base + i; out.push(v <= 127 ? v : 0); } return out; }
function chosenVel(n) { return W.picks[n] ?? W.palette[n] ?? 0; }
function step2Vels() { const out = new Array(W.per).fill(0); NAMES.forEach((n, i) => { if (i < W.per) out[i] = chosenVel(n); }); return out; }
function sendShow(velocities, bright) {
  W.lastShow = { velocities, bright };
  W.sentAt = Date.now();
  const m = { cmd: "ledShow", device: W.dev.id, velocities };
  if (bright != null) m.bright = bright;
  post(m);
}
function resendShow() { if (W && W.kind === "color" && W.lastShow) sendShow(W.lastShow.velocities, W.lastShow.bright); }
function showPage() { sendShow(pageVels(), 100); }
function showStep2() {
  const mf = W.dev.led === "mf3d";
  sendShow(step2Vels(), mf ? pct(W.levels[W.view]) : 100);
}

function colorScreen() {
  const d = W.dev, mf = d.led === "mf3d";
  const head = { eyebrow: `Color check · ${d.name}`, title: W.step === 1 ? "Match the colours" : "Check the brightness",
                 steps: mf ? ["Colours", "Brightness"] : ["Colours", "Review"], at: W.step - 1 };
  if (d.led === "none") return { ...head, title: "No lights to check",
    body: `<p class="wz-lead">The computer can't light this controller. The screen still shows each pad's state.</p>`,
    foot: `<span class="grow"></span><button class="wz-btn primary" data-act="close">Close</button>` };
  if (W.step === 1) {
    const vels = pageVels(), last = Math.min(127, W.base + W.per - 1);
    const pages = Math.ceil(127 / W.per), page = Math.floor((W.base - 1) / W.per);
    const byVel = {}; for (const n of NAMES) { const v = W.picks[n]; if (v) (byVel[v] = byVel[v] || []).push(n); }
    const pads = vels.map(v => {
      const g = guess(v, W.palette), tags = (byVel[v] || []).map(n => `<b style="--c:${HEX[n]}">${n}</b>`).join("");
      return `<button class="wz-pad${v ? "" : " off"}${byVel[v] ? " picked" : ""}" style="--c:${g.css}" data-act="slot" data-v="${v}" ${v ? "" : "disabled"} aria-label="velocity ${v}">
        <span class="ring"></span><span class="cap"></span>${tags ? `<span class="tags">${tags}</span>` : ""}
        <span class="num">${v || "–"}</span><span class="gs">${v ? "≈ " + g.name : "off"}</span></button>`;
    }).join("");
    const chips = NAMES.map(n => {
      const picked = W.picks[n] != null;
      return `<button class="wz-chip${W.active === n ? " on" : ""}${picked ? " done" : ""}" data-act="name" data-n="${n}" style="--c:${HEX[n]}">
        <i></i><span>${n}</span><em>${picked ? W.picks[n] + " ✓" : (W.palette[n] ?? "–")}</em></button>`;
    }).join("");
    return { ...head,
      body: `<div class="wz-two">
        <div class="wz-col">
          <p class="wz-lead">Your ${esc(d.name)} now shows <b>velocities ${W.base}–${last}</b>, one per pad, same places as here.
            The screen colours are only a guess.</p>
          <div class="wz-plate" style="--cols:${d.grid?.cols || 4}">${pads}</div>
          <div class="wz-pager">
            <button class="wz-btn" data-act="prev" ${W.base <= 1 ? "disabled" : ""}>◀ Back ${W.per}</button>
            <span class="wz-dots">${Array.from({ length: pages }, (_, k) => `<button data-act="page" data-p="${k}" class="${k === page ? "on" : ""}" aria-label="page ${k + 1}"></button>`).join("")}</span>
            <button class="wz-btn" data-act="next" ${last >= 127 ? "disabled" : ""}>Next ${W.per} ▶</button>
          </div>
        </div>
        <div class="wz-side">
          <div class="wz-howto"><b>1</b> Pick a colour name. <b>2</b> Click the pad that looks most like it on the real controller.</div>
          <div class="wz-chips">${chips}</div>
          <p class="wz-small">Number = the velocity in use now. Names you skip keep it.</p>
          ${W.msg ? `<p class="wz-msg">${esc(W.msg)}</p>` : ""}
        </div></div>`,
      foot: `<button class="wz-btn ghost" data-act="close">Cancel</button><span class="grow"></span>
        <span class="wz-count">${Object.keys(W.picks).length} of ${NAMES.length} picked</span>
        <button class="wz-btn primary" data-act="toStep2">${mf ? "Next: brightness" : "Next: review"} ▶</button>` };
  }
  // step 2
  const vels = step2Vels(), lvl = mf ? W.levels[W.view] : LEVEL_MAX, a = mf ? .25 + .75 * pct(lvl) / 100 : 1;
  const pads = vels.map((v, i) => {
    const n = NAMES[i];
    return `<div class="wz-pad${v ? "" : " off"}" style="--c:${n && v ? HEX[n] : HEX.off};--a:${v ? a : 1}">
      <span class="ring"></span><span class="cap"></span><span class="num">${n ? n : ""}</span><span class="gs">${v ? "vel " + v : ""}</span></div>`;
  }).join("");
  const nudge = k => `<div class="wz-level${W.view === k ? " on" : ""}">
      <button class="wz-btn view" data-act="view" data-k="${k}">${W.view === k ? "● " : ""}Show ${k}</button>
      <button class="wz-btn sq" data-act="lvl" data-k="${k}" data-d="-1" aria-label="${k} down">−</button>
      <span class="v"><b>${W.levels[k]}</b><em>${pct(W.levels[k])}%</em></span>
      <button class="wz-btn sq" data-act="lvl" data-k="${k}" data-d="1" aria-label="${k} up">+</button></div>`;
  const nPicked = Object.keys(W.picks).length;
  return { ...head,
    body: `<div class="wz-two">
      <div class="wz-col">
        <p class="wz-lead">${mf ? `Your colours at <b>${W.view}</b> (level ${lvl}). Loaded pads use dim, playing pads use bright.`
          : "Your colours on the real controller. Go back to change one."}</p>
        <div class="wz-plate" style="--cols:${W.dev.grid?.cols || 4}">${pads}</div>
      </div>
      <div class="wz-side">
        ${mf ? `<div class="wz-howto">Dim should be easy to see but clearly softer than bright. Use − and + until it looks right.</div>
          ${nudge("dim")}${nudge("bright")}` : ""}
        <p class="wz-small">${nPicked} colour${nPicked === 1 ? "" : "s"} changed. Save writes them to this controller only.</p>
      </div></div>`,
    foot: `<button class="wz-btn" data-act="toStep1">◀ Back</button><span class="grow"></span>
      <button class="wz-btn ghost" data-act="close">Cancel</button>
      <button class="wz-btn primary" data-act="saveColors">Save</button>` };
}
function colorClick(act, el) {
  const mf = W.dev.led === "mf3d";
  if (act === "name") { W.active = el.dataset.n; W.msg = ""; render(); }
  else if (act === "slot") {
    const v = +el.dataset.v; if (!v) return;
    W.picks[W.active] = v;
    W.msg = `${W.active} = velocity ${v}`;
    const i = NAMES.indexOf(W.active), next = [...NAMES.slice(i + 1), ...NAMES.slice(0, i)].find(n => W.picks[n] == null);
    if (next) W.active = next;
    render();
  }
  else if (act === "prev") { W.base = Math.max(1, W.base - W.per); showPage(); render(); }
  else if (act === "next") { if (W.base + W.per <= 127) { W.base += W.per; showPage(); render(); } }
  else if (act === "page") { W.base = 1 + (+el.dataset.p) * W.per; showPage(); render(); }
  else if (act === "toStep2") { W.step = 2; W.view = "bright"; showStep2(); render(); }
  else if (act === "toStep1") { W.step = 1; showPage(); render(); }
  else if (act === "view") { W.view = el.dataset.k; showStep2(); render(); }
  else if (act === "lvl" && mf) {
    const k = el.dataset.k, L = W.levels;
    L[k] = clamp(L[k] + (+el.dataset.d), LEVEL_MIN, LEVEL_MAX);
    if (k === "dim" && L.dim > L.bright) L.bright = L.dim;
    if (k === "bright" && L.bright < L.dim) L.dim = L.bright;
    W.view = k; showStep2(); render();
  }
  else if (act === "saveColors") {
    const id = W.dev.id, name = W.dev.name;
    for (const n of NAMES) if (W.picks[n] != null) post({ cmd: "setLedColor", device: id, color: n, velocity: W.picks[n] });
    if (mf) post({ cmd: "setLedLevels", device: id, dim: W.levels.dim, bright: W.levels.bright });
    close();
    toast(`Colours saved for ${name}`);
  }
}

// ═══ LEARN CONTROLLER ════════════════════════════════════════════════════
function openLearn() {
  close();
  W = { kind: "learn", step: "source", sources: [...((S && S.learn && S.learn.sources) || [])], source: null, heard: {},
        rows: 4, cols: 4, pads: [], skipped: new Set(), idx: 0, msg: "", flash: -1,
        banks: { sub: "ask", count: 4, mode: "none", offset: 0, select: [], btn: null },
        sides: [], led: { sub: "probe", v: 1, playing: false, palette: {}, active: NAMES[0], type: null },
        name: "", id: "", maker: "", addDevice: true, saved: null, profile: null };
  ensureRoot();
  post({ cmd: "learnStart" });
  render();
}
const N = () => W.rows * W.cols;
const keyOf = m => `${m.type === "cc" ? "cc" : "n"}:${m.ch}:${m.d1}`;
const msgOf = m => m.type === "cc" ? { ch: m.ch, cc: m.d1 } : { ch: m.ch, note: m.d1 };
const keyOfMsg = p => p ? (p.cc != null ? `cc:${p.ch}:${p.cc}` : `n:${p.ch}:${p.note}`) : "";
const fmt = p => p ? (p.cc != null ? `ch${p.ch} cc ${p.cc}` : `ch${p.ch} note ${p.note}`) : "skipped";
const isPress = m => (m.type === "on" || m.type === "cc") && (m.d2 ?? 127) > 0;   // note-on vel 0 = off
const padIndexOf = k => W.pads.findIndex(p => keyOfMsg(p) === k);
const firstPad = () => W.pads.find(Boolean) || null;
const firstPadName = () => `pad ${Math.max(0, W.pads.findIndex(Boolean)) + 1}`;

function learnEvent(m) {
  if (m.source) W.heard[m.source] = (W.heard[m.source] || 0) + 1;
  if (m.source && !W.sources.includes(m.source)) W.sources.push(m.source);
  if (W.step === "source") {                                    // any press = "that's the one"
    if (isPress(m)) { W.source = m.source; W.msg = `Heard ${m.source}`; }
    render(); return;
  }
  if (m.source !== W.source || !isPress(m)) return;            // ignore note-offs, releases, other gear
  const k = keyOf(m);
  if (W.step === "pads") {
    if (W.idx >= N()) return;
    const used = padIndexOf(k);
    if (used >= 0) { W.msg = `That's pad ${used + 1} again. Press pad ${W.idx + 1}.`; flash(used); render(); return; }
    W.pads[W.idx] = msgOf(m); W.skipped.delete(W.idx); flash(W.idx);
    W.msg = `Pad ${W.idx + 1} = ${fmt(W.pads[W.idx])}`;
    advancePad(); render();
  } else if (W.step === "banks") {
    const B = W.banks;
    if (B.sub === "btn") {
      if (padIndexOf(k) >= 0) { W.msg = "That's a pad. Press the bank button (or Skip)."; render(); return; }
      B.btn = msgOf(m); B.select = [{ ...B.btn, bank: 2 }]; B.sub = "pad1"; W.msg = `Bank 2 button = ${fmt(B.btn)}`; render();
    } else if (B.sub === "pad1") {
      const p0 = W.pads[0];
      if (B.btn && k === keyOfMsg(B.btn)) return;
      if (!p0) { B.mode = "app"; B.offset = 0; W.msg = "Pad 1 was skipped, so the app will switch banks."; }
      else if (k === keyOfMsg(p0)) { B.mode = "app"; B.offset = 0; W.msg = "Same message as bank 1: the app will switch banks."; }
      else if (p0.note != null && m.type !== "cc" && m.ch === p0.ch) { B.mode = "noteOffset"; B.offset = m.d1 - p0.note; W.msg = `Bank 2 moves every note by ${B.offset > 0 ? "+" : ""}${B.offset}.`; }
      else { B.mode = "app"; B.offset = 0; W.msg = `Bank 2 sent ${fmt(msgOf(m))} (a different channel or kind). Saved as app banks.`; }
      B.sub = "more"; render();
    } else if (B.sub === "more") {
      if (padIndexOf(k) >= 0 || B.select.some(s => keyOfMsg(s) === k)) return;
      if (B.mode === "noteOffset" && m.type !== "cc" && W.pads.some(p => p && p.note != null && p.ch === m.ch &&
          Array.from({ length: B.count - 1 }, (_, j) => p.note + B.offset * (j + 1)).includes(m.d1))) return;   // a pad on another bank
      const want = nextBankWithoutButton(); if (!want) return;
      B.select.push({ ...msgOf(m), bank: want }); B.select.sort((a, b) => a.bank - b.bank);
      W.msg = `Bank ${want} button = ${fmt(msgOf(m))}`; render();
    }
  } else if (W.step === "sides") {
    if (padIndexOf(k) >= 0) { W.msg = `That's pad ${padIndexOf(k) + 1}. Press a side button.`; render(); return; }
    if (W.banks.select.some(s => keyOfMsg(s) === k)) { W.msg = "That's a bank button."; render(); return; }
    if (W.sides.some(s => keyOfMsg(s) === k)) { W.msg = "Already have that one."; render(); return; }
    const n = W.sides.length + 1;
    W.sides.push({ key: `side-${n}`, ...msgOf(m), label: `Side ${n}` });
    W.msg = `Side ${n} = ${fmt(msgOf(m))}`; render();
  }
}
function nextBankWithoutButton() {
  const B = W.banks;
  for (let b = 1; b <= B.count; b++) if (!B.select.some(s => s.bank === b)) return b;
  return 0;
}
function advancePad() { let i = W.idx + 1; while (i < N() && (W.pads[i] || W.skipped.has(i))) i++; W.idx = i; }
function flash(i) { W.flash = i; clearTimeout(flashT); flashT = setTimeout(() => { if (W && W.kind === "learn" && W.flash === i) { W.flash = -1; render(); } }, 420); }

function probe(vel) {
  const p = firstPad(); if (!p || !W.source) return;
  W.led.lit = vel > 0;
  const m = { cmd: "learnProbe", source: W.source, ch: p.ch };
  if (p.cc != null) { m.cc = p.cc; m.value = vel; } else { m.note = p.note; m.velocity = vel; }
  post(m);
}
function sweepTick() {
  const L = W && W.led; if (!L || !L.playing) return;
  if (L.v >= 127) { L.playing = false; stopSweepTimer(); render(); return; }
  L.v++; probe(L.v); patchSweep();
}
function startSweep() { const L = W.led; stopSweepTimer(); L.playing = true; probe(L.v); L.timer = setInterval(sweepTick, SWEEP_MS); }
function stopSweepTimer() { if (W && W.led && W.led.timer) { clearInterval(W.led.timer); W.led.timer = null; } }
function patchSweep() {             // light update while sweeping (keeps clicks responsive)
  const el = root && root.querySelector("[data-sweepv]"); if (!el) return render();
  el.textContent = W.led.v;
  const bar = root.querySelector("[data-sweepbar]"); if (bar) bar.style.width = (W.led.v / 127 * 100) + "%";
}

function buildProfile() {
  const B = W.banks, hasBanks = B.mode !== "none";
  const led = W.led.type === "noteVelocity"
    ? { type: "noteVelocity", ring: false, ch: "same", palette: { off: 0, ...W.led.palette }, offVelocity: 0 }
    : { type: "none", ring: false };
  return {
    schema: 1, id: W.id || slug(W.name), name: W.name || W.source, maker: W.maker || "", learned: true,
    match: [W.source],
    grid: { rows: W.rows, cols: W.cols },
    pads: Array.from({ length: N() }, (_, i) => W.pads[i] || null),
    banks: hasBanks ? { count: B.count, mode: B.mode, offset: B.offset, select: B.select } : { count: 1, mode: "none", offset: 0, select: [] },
    sides: W.sides.map((s, i) => { const { key, ch, note, cc } = s, label = (s.label || "").trim() || `Side ${i + 1}`; return cc != null ? { key, ch, cc, label } : { key, ch, note, label }; }),
    led,
    view: { kind: "grid", glb: null, image: null },
  };
}
const LSTEPS = ["Source", "Size", "Pads", "Banks", "Side buttons", "Lights", "Name"];
const LSTEP_OF = { source: 0, size: 1, pads: 2, banks: 3, sides: 4, led: 5, name: 6, saving: 6, result: 7 };

function miniGrid(cls = "") {
  let h = "";
  for (let i = 0; i < N(); i++) {
    const p = W.pads[i], cur = W.step === "pads" && i === W.idx;
    const st = p ? "done" : W.skipped.has(i) ? "skip" : cur ? "cur" : "";
    h += `<div class="wz-mini ${st}${W.flash === i ? " flash" : ""}"><span class="ring"></span><span class="cap"><span class="n">${i + 1}</span></span>
      <span class="m">${p ? (p.cc != null ? "cc " + p.cc : "n " + p.note) : W.skipped.has(i) ? "skip" : ""}</span></div>`;
  }
  return `<div class="wz-plate mini ${cls}" style="--cols:${W.cols}">${h}</div>`;
}
const stepper = (key, val, min, max, label) => `<div class="wz-stepper"><span class="lb">${label}</span>
  <button class="wz-btn sq" data-act="dec" data-k="${key}" ${val <= min ? "disabled" : ""} aria-label="fewer ${label}">−</button>
  <b>${val}</b><button class="wz-btn sq" data-act="inc" data-k="${key}" ${val >= max ? "disabled" : ""} aria-label="more ${label}">+</button></div>`;

function learnScreen() {
  const head = { eyebrow: "Learn controller", steps: LSTEPS, at: LSTEP_OF[W.step] };
  const msg = W.msg ? `<p class="wz-msg">${esc(W.msg)}</p>` : "";
  const cancel = `<button class="wz-btn ghost" data-act="close">Cancel</button>`;
  switch (W.step) {
  case "source": {
    const list = W.sources.length ? W.sources.map(s => `<button class="wz-src${W.source === s ? " on" : ""}" data-act="src" data-s="${esc(s)}">
        <i class="${W.heard[s] ? "live" : ""}"></i><span>${esc(s)}</span><em>${W.heard[s] ? `heard ${W.heard[s]}` : "quiet"}</em></button>`).join("")
      : `<p class="wz-small">Looking for MIDI gear… plug the controller in.</p>`;
    return { ...head, title: "Which controller?",
      body: `<p class="wz-lead">Pick it from the list, or just press any pad on it and we'll find it.</p>
        <div class="wz-srcs">${list}</div>${msg}`,
      foot: `${cancel}<span class="grow"></span><button class="wz-btn primary" data-act="toSize" ${W.source ? "" : "disabled"}>Next ▶</button>` };
  }
  case "size":
    return { ...head, title: "How many pads?",
      body: `<div class="wz-two"><div class="wz-col">
        <p class="wz-lead">Count the pads as you hold it: rows top to bottom, columns left to right.</p>
        <div class="wz-steppers">${stepper("rows", W.rows, 1, 8, "Rows")}${stepper("cols", W.cols, 1, 8, "Columns")}</div>
        <p class="wz-small">${N()} pads. Bank and side buttons come later.</p></div>
        <div class="wz-side">${miniGrid()}</div></div>`,
      foot: `<button class="wz-btn" data-act="toSource">◀ Back</button><span class="grow"></span>${cancel}
        <button class="wz-btn primary" data-act="toPads">Start ▶</button>` };
  case "pads": {
    const done = W.idx >= N(), r = Math.floor(W.idx / W.cols) + 1, c = W.idx % W.cols + 1;
    const where = W.idx === 0 ? "top-left" : W.idx === N() - 1 ? "bottom-right" : `row ${r}, column ${c}`;
    return { ...head, title: done ? "All pads done" : `Press pad ${W.idx + 1}`,
      body: `<div class="wz-two"><div class="wz-col">
        <p class="wz-big">${done ? `${N() - W.skipped.size} of ${N()} pads learned.` : `Press pad <b>${W.idx + 1}</b> <span>(${where})</span>`}</p>
        <p class="wz-lead">${done ? "Next: bank buttons, side buttons and lights. All optional." : "Press each pad once, row by row. Repeats and releases are ignored."}</p>
        ${msg}
        <div class="wz-row"><button class="wz-btn" data-act="undo" ${W.pads.some(Boolean) || W.skipped.size ? "" : "disabled"}>↶ Undo</button>
          <button class="wz-btn" data-act="skip" ${done ? "disabled" : ""}>Skip this pad</button></div>
        </div><div class="wz-side">${miniGrid("live")}</div></div>`,
      foot: `<button class="wz-btn" data-act="toSize">◀ Back</button><span class="grow"></span>${cancel}
        <button class="wz-btn primary" data-act="toBanks" ${done && W.pads.some(Boolean) ? "" : "disabled"}>Next ▶</button>` };
  }
  case "banks": {
    const B = W.banks;
    let body;
    if (B.sub === "ask") body = `<p class="wz-lead">Does it have banks (a button that swaps all the pads to a new set)?</p>
      <div class="wz-row"><button class="wz-btn big" data-act="banksNo">No banks</button><button class="wz-btn big primary" data-act="banksYes">Yes, it has banks</button></div>`;
    else if (B.sub === "btn") body = `${stepper("bankCount", B.count, 2, 8, "Banks")}
      <p class="wz-big">Press the button that picks <b>bank 2</b>.</p>
      <p class="wz-lead">If it has no bank button message, switch to bank 2 on the controller and press Skip.</p>${msg}
      <div class="wz-row"><button class="wz-btn" data-act="bankBtnSkip">Skip</button></div>`;
    else if (B.sub === "pad1") body = `${msg}<p class="wz-big">Now press <b>pad 1</b> (top-left) again, on bank 2.</p>`;
    else {
      const nb = nextBankWithoutButton();
      const rows = Array.from({ length: B.count }, (_, k) => { const s = B.select.find(x => x.bank === k + 1);
        return `<li class="${s ? "ok" : k + 1 === nb ? "cur" : ""}"><b>Bank ${k + 1}</b><span>${s ? fmt(s) : k + 1 === nb ? "press its button now…" : "not set"}</span></li>`; }).join("");
      body = `${msg}<p class="wz-lead">${B.mode === "noteOffset" ? `Banks shift notes by ${B.offset}.` : "The app switches banks (same notes every bank)."}
        Press the buttons for the other banks too (optional).</p><ul class="wz-list">${rows}</ul>`;
    }
    return { ...head, title: "Bank buttons", body,
      foot: `<button class="wz-btn" data-act="toPadsBack">◀ Back</button><span class="grow"></span>${cancel}
        <button class="wz-btn primary" data-act="toSides" ${B.sub === "btn" || B.sub === "pad1" ? "disabled" : ""}>${B.sub === "ask" ? "Skip ▶" : "Next ▶"}</button>` };
  }
  case "sides": {
    const rows = W.sides.map((s, i) => `<li><input class="wz-in" data-side="${i}" value="${esc(s.label)}" aria-label="label for side button ${i + 1}">
      <span>${fmt(s)}</span><button class="wz-btn sq ghost" data-act="sideDel" data-i="${i}" aria-label="remove">✕</button></li>`).join("");
    return { ...head, title: "Side buttons",
      body: `<p class="wz-lead">Press each extra button (not pads, not banks) once. Rename them if you like. None? Press Next.</p>${msg}
        <ul class="wz-list edit">${rows || `<li class="empty">No side buttons yet.</li>`}</ul>`,
      foot: `<button class="wz-btn" data-act="toBanks">◀ Back</button><span class="grow"></span>${cancel}
        <button class="wz-btn primary" data-act="toLed">Next ▶</button>` };
  }
  case "led": {
    const L = W.led;
    if (L.sub === "probe") return { ...head, title: "Can the computer light it?",
      body: `<p class="wz-big">Did <b>${firstPadName()}</b> light up?</p>
        <p class="wz-lead">We just sent ${firstPad() ? fmt(firstPad()) : "pad 1"} with velocity 127 back to ${esc(W.source)}.</p>${msg}
        <div class="wz-row"><button class="wz-btn big" data-act="ledNo">No</button><button class="wz-btn big primary" data-act="ledYes">Yes, it lit</button>
          <button class="wz-btn" data-act="ledAgain">Send again</button></div>`,
      foot: `<button class="wz-btn" data-act="toSides">◀ Back</button><span class="grow"></span>${cancel}` };
    const chips = NAMES.map(n => `<button class="wz-chip${L.palette[n] != null ? " done" : ""}" data-act="lname" data-n="${n}" style="--c:${HEX[n]}">
      <i></i><span>${n}</span><em>${L.palette[n] != null ? L.palette[n] + " ✓" : "–"}</em></button>`).join("");
    return { ...head, title: "Name its colours",
      body: `<div class="wz-two"><div class="wz-col">
        <p class="wz-lead">${firstPadName().replace("p", "P")} steps through every velocity, slowly. When it shows a colour you know, click that name.</p>
        <div class="wz-sweep"><span class="lb">Velocity on ${firstPadName()}</span><b data-sweepv>${L.v}</b>
          <div class="trk"><i data-sweepbar style="width:${L.v / 127 * 100}%"></i></div></div>
        <div class="wz-row"><button class="wz-btn sq" data-act="sv" data-d="-1" aria-label="back one">◀</button>
          <button class="wz-btn primary" data-act="sweep">${L.playing ? "Pause" : L.v >= 127 ? "Start over" : L.v > 1 ? "Resume" : "Start sweep"}</button>
          <button class="wz-btn sq" data-act="sv" data-d="1" aria-label="forward one">▶</button></div>${msg}
        </div><div class="wz-side"><div class="wz-howto">Click a name to save the velocity showing right now. Pause first if it moves too fast.</div>
        <div class="wz-chips">${chips}</div></div></div>`,
      foot: `<button class="wz-btn" data-act="ledBack">◀ Back</button><span class="grow"></span>${cancel}
        <button class="wz-btn primary" data-act="toName">Next ▶</button>` };
  }
  case "name": case "saving":
    return { ...head, title: "Name it",
      body: `<div class="wz-form">
        <label>Name<input class="wz-in" data-f="name" value="${esc(W.name)}"></label>
        <label><span>Maker <em>(optional)</em></span><input class="wz-in" data-f="maker" value="${esc(W.maker)}"></label>
        <label>File id<input class="wz-in mono" data-f="id" value="${esc(W.id)}"></label>
        <label class="ck"><input type="checkbox" data-f="addDevice" ${W.addDevice ? "checked" : ""}> Add it to the app now</label></div>
        <p class="wz-small">${N()} pads · ${W.banks.mode === "none" ? "1 bank" : `${W.banks.count} banks (${W.banks.mode})`} · ${W.sides.length} side buttons · lights: ${W.led.type === "noteVelocity" ? Object.keys(W.led.palette).length + (Object.keys(W.led.palette).length === 1 ? " colour" : " colours") : "none"}</p>
        ${(S && S.devices || []).some(d => d.id === slug(W.id || W.name) || d.profile === slug(W.id || W.name)) ? `<p class="wz-msg">A controller with the id "${esc(slug(W.id || W.name))}" already exists. Saving replaces your copy of it.</p>` : ""}
        ${W.error ? `<p class="wz-msg bad">${esc(W.error)}</p>` : ""}`,
      foot: `<button class="wz-btn" data-act="toLed">◀ Back</button><span class="grow"></span>${cancel}
        <button class="wz-btn primary" data-act="save" ${W.step === "saving" ? "disabled" : ""}>${W.step === "saving" ? "Saving…" : "Save"}</button>` };
  case "result": {
    const path = W.saved && W.saved.path || `~/Library/Application Support/OpenPad/profiles/${W.profile.id}.json`;
    return { ...head, title: "Saved", at: 7,
      body: `<p class="wz-lead">Saved to <code class="wz-path">${esc(path)}</code></p>
        <div class="wz-send"><b>Share it:</b> open a pull request on github.com/seattledanny/OpenPad so everyone with a ${esc(W.profile.name)} gets it built in.</div>
        <pre class="wz-json">${esc(pretty(W.profile))}</pre>`,
      foot: `<button class="wz-btn" data-act="copy">Copy JSON</button><span class="grow"></span>
        <button class="wz-btn primary" data-act="close">Done</button>` };
  }
  }
}
function learnClick(act, el) {
  const B = W.banks, L = W.led;
  const go = step => { stopSweepTimer(); L.playing = false; if (L.lit) probe(0); W.step = step; W.msg = ""; render(); };
  switch (act) {
  case "src": W.source = el.dataset.s; W.msg = ""; render(); break;
  case "toSource": go("source"); break;
  case "toSize": go("size"); break;
  case "dec": case "inc": {
    const d = act === "inc" ? 1 : -1, k = el.dataset.k;
    if (k === "bankCount") B.count = clamp(B.count + d, 2, 8);
    else { W[k] = clamp(W[k] + d, 1, 8); W.pads = []; W.skipped.clear(); W.idx = 0; }
    render(); break;
  }
  case "toPads": W.idx = 0; while (W.idx < N() && (W.pads[W.idx] || W.skipped.has(W.idx))) W.idx++; go("pads"); break;
  case "toPadsBack": go("pads"); break;
  case "undo": {
    let i = Math.min(W.idx, N()) - 1;
    while (i >= 0 && !W.pads[i] && !W.skipped.has(i)) i--;
    if (i < 0) return;
    W.pads[i] = null; W.skipped.delete(i); W.idx = i; W.msg = `Press pad ${i + 1} again.`; render(); break;
  }
  case "skip": W.pads[W.idx] = null; W.skipped.add(W.idx); W.msg = `Pad ${W.idx + 1} skipped.`; advancePad(); render(); break;
  case "toBanks": go("banks"); break;
  case "banksNo": B.mode = "none"; B.select = []; B.sub = "ask"; go("sides"); break;
  case "banksYes": B.sub = "btn"; B.select = []; B.btn = null; render(); break;
  case "bankBtnSkip": B.btn = null; B.select = []; B.sub = "pad1"; W.msg = ""; render(); break;
  case "toSides": go("sides"); break;
  case "sideDel": W.sides.splice(+el.dataset.i, 1); W.sides.forEach((s, i) => { s.key = `side-${i + 1}`; }); render(); break;
  case "toLed": L.sub = "probe"; go("led"); probe(127); render(); break;
  case "ledAgain": probe(127); W.msg = "Sent again."; render(); break;
  case "ledNo": L.type = "none"; L.palette = {}; probe(0); prefillName(); go("name"); break;
  case "ledYes": L.type = "noteVelocity"; L.sub = "sweep"; L.v = 1; W.msg = ""; startSweep(); render(); break;
  case "sweep":
    if (L.playing) { L.playing = false; stopSweepTimer(); }
    else { if (L.v >= 127) L.v = 1; startSweep(); }
    render(); break;
  case "sv": L.playing = false; stopSweepTimer(); L.v = clamp(L.v + (+el.dataset.d), 1, 127); probe(L.v); render(); break;
  case "lname": { const n = el.dataset.n; L.palette[n] = L.v; W.msg = `${n} = velocity ${L.v}`; render(); break; }
  case "ledBack": stopSweepTimer(); L.playing = false; probe(0); L.sub = "probe"; W.msg = ""; render(); break;
  case "toName": stopSweepTimer(); L.playing = false; if (L.type === "noteVelocity") probe(0); if (!L.type) L.type = "none"; prefillName(); go("name"); break;
  case "save": {
    W.name = W.name.trim(); W.id = slug(W.id || W.name);
    if (!W.name) { W.error = "Give it a name."; render(); return; }
    W.error = ""; W.profile = buildProfile(); W.step = "saving"; render();
    post({ cmd: "learnSave", profile: W.profile, addDevice: !!W.addDevice });
    clearTimeout(W.saveT);
    W.saveT = setTimeout(() => { if (W && W.step === "saving") { W.step = "name"; W.error = "No answer from the app, so it may not be saved. Try Save again."; render(); } }, 6000);
    break;
  }
  case "copy": copyText(pretty(W.profile)); break;
  }
}
// Pretty JSON with small objects (pads, grid, palette) on one line each.
const pretty = o => JSON.stringify(o, null, 2).replace(/\{[^{}\[\]]*\}/g, m => m.replace(/\s*\n\s*/g, " "));
function prefillName() {
  if (!W.name) W.name = String(W.source || "Controller").replace(/\s+(MIDI|USB|Port|In|Out)\b.*$/i, "").trim() || W.source || "Controller";
  if (!W.id) W.id = slug(W.name);
}
function copyText(t) {
  const done = () => toast("JSON copied");
  const fallback = () => {
    const ta = document.createElement("textarea"); ta.value = t; ta.style.cssText = "position:fixed;left:-9999px"; document.body.appendChild(ta);
    ta.select(); try { document.execCommand("copy"); done(); } catch (e) { toast("Copy failed: select the text instead"); } ta.remove();
  };
  if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(t).then(done, fallback);
  else fallback();
}

// ═══ ADD CONTROLLER (v0.8, mockup 5b): built-in profiles with Verified / Untested badges ════════
// OpenPadWizards.openAdd(). Lists S.profiles: "Plugged in now" (a live MIDI port matches) and "Built in · not plugged in",
// plus "Something else" (= Learn). Next: addDevice; an untested one then gets deviceCheck (the 2-minute check).
const ASTEPS = ["Source", "Check", "Name"];
const SVGI = p => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${p}</svg>`;
const BADGE = {
  verified: sm => `<span class="bdg verified${sm ? " sm" : ""}">${SVGI('<path d="M20 6 9 17l-5-5"/>')}Verified</span>`,
  untested: sm => `<span class="bdg untested${sm ? " sm" : ""}">${sm ? "" : SVGI('<circle cx="12" cy="12" r="10"/><path d="M9.09 9a3 3 0 0 1 5.83 1c0 2-3 3-3 3"/><path d="M12 17h.01"/>')}Untested</span>`,
};
const normName = s => String(s || "").toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
const addProfiles = () => (Array.isArray(S && S.profiles) ? S.profiles : []).filter(p => p && p.id);
function livePorts() {
  const out = new Set();
  for (const s of (S && S.learn && S.learn.sources) || []) out.add(String(s));
  for (const s of (W && W.sources) || []) out.add(String(s));
  return [...out];
}
function profileLive(p, ports) {
  if (((S && S.devices) || []).some(d => d.profile === p.id && d.connected)) return true;
  const n = normName(p.name || p.id);
  const models = n.split(" ").filter(w => w.length >= 4 && /\d/.test(w) && /[a-z]/.test(w));   // model numbers: mpd218, nanopad2
  return ports.some(src => { const s = normName(src); return (n && s.includes(n)) || models.some(m => s.split(" ").includes(m)); });
}
function openAdd() {
  close();
  W = { kind: "add", step: "pick", sources: [...((S && S.learn && S.learn.sources) || [])], pick: null, msg: "", learning: true };
  ensureRoot();
  post({ cmd: "learnStart" });     // lists the MIDI ports (and lets "press any pad" find it)
  render();
}
function addScreen() {
  const head = { eyebrow: "Add controller", steps: ASTEPS, at: 0, title: "Which controller?" };
  const ports = livePorts(), list = addProfiles();
  const live = list.filter(p => profileLive(p, ports)), quiet = list.filter(p => !live.includes(p));
  const badge = p => p.verified === true ? BADGE.verified(true) : p.verified === false ? BADGE.untested(true) : "";
  const row = (p, on) => {
    const sub = on ? "Built-in file found" + (p.verified === false ? " · from the maker’s MIDI chart" : "")
      : (p.note || [p.pads ? `${p.pads} pads` : "", p.knobs ? `${p.knobs} knobs` : "", p.banks > 1 ? `${p.banks} banks` : ""].filter(Boolean).join(" · ") || "Built-in file");
    return `<button class="wz-src${W.pick === p.id ? " on" : ""}" data-act="pick" data-p="${esc(p.id)}" aria-pressed="${W.pick === p.id}"><i class="${on ? "live" : ""}"></i>
      <span class="n">${esc(p.name || p.id)}<span class="sub">${esc(sub)}</span></span>${badge(p)}<em>${on ? "live" : "quiet"}</em></button>`;
  };
  const sec = (title, rows) => rows ? `<div class="pick-sec"><span class="eyebrow">${title}</span><div class="wz-srcs">${rows}</div></div>` : "";
  const learnRow = `<button class="wz-src" data-act="learnNew"><i></i><span class="n">Something else<span class="sub">Teach OpenPad a new controller, pad by pad</span></span><em>learn</em></button>`;
  const full = ((S && S.devices) || []).length >= 2;
  const picked = list.find(p => p.id === W.pick);
  const msg = full ? `<p class="wz-msg bad">Up to 2 controllers at once. Remove one first (Controller menu).</p>` : W.msg ? `<p class="wz-msg">${esc(W.msg)}</p>` : "";
  const next = picked && picked.verified === false ? "Next ▸ Check it" : "Add controller";
  return { ...head,
    body: `<div class="wz-two wz-add-two"><div class="wz-col">
        <p class="wz-lead">Pick it from the list, or just press any pad on it and we’ll find it.</p>
        ${sec("Plugged in now", live.map(p => row(p, true)).join(""))}
        ${sec(live.length ? "Built in · not plugged in" : "Built in", quiet.map(p => row(p, false)).join("") + learnRow)}
        ${msg}</div>
      <div class="badge-key">
        <h3>What the badges mean</h3>
        <div class="k">${BADGE.verified(false)}<p>Someone pressed every pad and knob on a real one and it all lined up.</p></div>
        <div class="k">${BADGE.untested(false)}<p>Built from the maker’s MIDI chart. It should work, but nobody has checked it on real hardware yet. OpenPad runs a 2-minute check the first time you use it.</p></div>
        <p class="wz-small">After your check, tap <b>Works on my device</b> to help turn it Verified for everyone.</p>
      </div></div>`,
    foot: `<button class="wz-btn ghost" data-act="close">Cancel</button><span class="grow"></span><button class="wz-btn primary" data-act="addGo" ${picked && !full && W.step === "pick" ? "" : "disabled"}>${W.step === "adding" ? "Adding…" : next}</button>` };
}
function addHeard(m) {
  if (m.source && !W.sources.includes(m.source)) W.sources.push(m.source);
  if (W.step !== "pick" || !isPress(m)) return;
  const p = addProfiles().find(x => profileLive(x, [m.source]));
  const msg = p ? `Heard ${m.source}` : `Heard ${m.source} · not in the built-in list. Pick Something else to teach it.`;
  const pick = W.pick || (p ? p.id : null);
  if (msg === W.msg && pick === W.pick) return;   // a fast drum roll doesn't redraw the card each hit
  W.msg = msg; W.pick = pick;
  render();
}
function addClick(act, el) {
  if (act === "pick") { W.pick = el.dataset.p; W.msg = ""; render(); return; }
  if (act === "learnNew") { openLearn(); return; }
  if (act === "addGo") {
    if (W.step !== "pick") return;
    const p = addProfiles().find(x => x.id === W.pick); if (!p) return;
    W.learning = false; post({ cmd: "learnStop" });
    W.before = new Set(((S && S.devices) || []).map(d => d.id));
    W.check = p.verified === false; W.step = "adding"; render();
    post({ cmd: "addDevice", profile: p.id });
    W.addT = setTimeout(() => {      // no new controller showed up: say so, stay here
      if (!W || W.kind !== "add" || W.step !== "adding") return;
      W.step = "pick"; W.key = null; W.msg = `Couldn't add ${p.name || p.id}. Try again.`;
      W.learning = true; post({ cmd: "learnStart" }); render();
    }, 8000);
  }
}
function addUpdate() {                     // the new device showed up: untested → start its check
  if (W.step !== "adding") {
    const key = JSON.stringify([livePorts(), addProfiles().map(p => [p.id, p.verified, p.name]), ((S && S.devices) || []).map(d => [d.id, d.connected])]);
    if (key !== W.key) { W.key = key; render(); }
    return;
  }
  const d = ((S && S.devices) || []).find(x => !W.before.has(x.id) && x.profile === W.pick);
  if (!d) return;
  if (W.check) post({ cmd: "deviceCheck", device: d.id });
  close();
}

// ═══ rendering + input ═══════════════════════════════════════════════════
function render() {
  if (!W) return;
  ensureRoot();
  const s = W.kind === "color" ? colorScreen() : W.kind === "add" ? addScreen() : learnScreen();
  const steps = (s.steps || []).map((t, i) => `<li class="${i < s.at ? "done" : i === s.at ? "on" : ""}"><b>${i < s.at ? "✓" : i + 1}</b>${esc(t)}</li>`).join("");
  root.className = `wz wz-${W.kind}`;
  root.innerHTML = `<div class="wz-card">
    <header class="wz-head"><div class="wz-tt"><span class="wz-eyebrow">${esc(s.eyebrow)}</span><h2>${esc(s.title)}</h2></div>
      <ol class="wz-steps">${steps}</ol>
      <button class="wz-x" data-act="close" aria-label="Close" title="Close (Esc)">✕</button></header>
    <div class="wz-body">${s.body}</div>
    <footer class="wz-foot">${s.foot}</footer></div>`;
}
function onClick(e) {
  const el = e.target.closest("[data-act]");
  if (!el || !W || el.disabled) return;
  const act = el.dataset.act;
  if (act === "close") { close(); return; }
  if (W.kind === "color") colorClick(act, el); else if (W.kind === "add") addClick(act, el); else learnClick(act, el);
}
function onInput(e) {
  if (!W || W.kind !== "learn") return;
  const t = e.target;
  if (t.dataset.side != null) { const s = W.sides[+t.dataset.side]; if (s) s.label = t.value; return; }
  const f = t.dataset.f; if (!f) return;
  if (f === "addDevice") { W.addDevice = t.checked; return; }
  W[f] = t.value;
  if (f === "id") W.idTouched = true;
  if (f === "name" && !W.idTouched) { W.id = slug(t.value); const idIn = root.querySelector('[data-f="id"]'); if (idIn) idIn.value = W.id; }
}
document.addEventListener("keydown", e => {
  if (W && e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(); }
}, true);

function toast(text) {
  const t = document.querySelector(".toast");
  if (!t) return;
  t.textContent = text; t.classList.add("show");
  clearTimeout(toast.t); toast.t = setTimeout(() => t.classList.remove("show"), 2200);
}

function close() {
  if (!W) return;
  const w = W;
  if (w.kind === "color") { clearInterval(w.keep); if (w.dev.led !== "none") post({ cmd: "ledShowEnd" }); }
  if (w.kind === "learn") { stopSweepTimer(); clearTimeout(w.saveT); if (w.led.lit) probe(0); post({ cmd: "learnStop" }); }
  if (w.kind === "add") { clearTimeout(w.addT); if (w.learning) post({ cmd: "learnStop" }); }
  W = null;
  if (root) { root.remove(); root = null; }
}

// ═══ public API ═══════════════════════════════════════════
window.OpenPadWizards = {
  openLearn,
  openColorCheck,
  openAdd,
  isOpen() { return !!W; },
  onUpdate(state) {
    if (window.__devWizards) state = window.__devWizards.merge(state);
    S = state;
    if (!W || !S) return;
    if (W.kind === "add") { addUpdate(); return; }
    if (W.kind === "learn" && S.learn && Array.isArray(S.learn.sources)) {
      const before = W.sources.length;
      for (const s of S.learn.sources) if (!W.sources.includes(s)) W.sources.push(s);
      if (W.step === "source" && W.sources.length !== before) render();
    }
    if (W.kind === "learn" && W.step === "saving" && W.addDevice && W.profile && (S.devices || []).some(d => d.id === W.profile.id)) {
      W.saved = W.saved || { path: null }; clearTimeout(W.saveT); W.step = "result"; render();
    }
    if (W.kind === "color" && W.lastShow && "ledShow" in S && !S.ledShow && Date.now() - W.sentAt > 3000 && (W.resends = (W.resends || 0) + 1) <= 5) resendShow();   // native timed out: hold again (max 5)
  },
  onEvent(ev) {
    if (!ev) return false;
    if (ev.kind === "learnSources") {
      if (W && W.kind === "learn") { for (const s of ev.sources || []) if (!W.sources.includes(s)) W.sources.push(s); if (W.step === "source") render(); }
      if (W && W.kind === "add") { for (const s of ev.sources || []) if (!W.sources.includes(s)) W.sources.push(s); if (W.step === "pick") render(); }
      return true;
    }
    if (ev.kind === "learn") { if (W && W.kind === "learn") learnEvent(ev); else if (W && W.kind === "add") addHeard(ev); return true; }
    if (ev.kind === "learnSaved" || ev.kind === "learnError") {      // native reply to learnSave
      if (W && W.kind === "learn") {
        if (ev.kind === "learnError") { W.step = "name"; W.error = ev.text || "Could not save."; }
        else { W.saved = { path: ev.path || null, id: ev.id }; W.step = "result"; }
        clearTimeout(W.saveT); render();
      }
      return true;
    }
    if (W && (W.kind === "learn" || W.kind === "add") && (ev.kind === "hit" || ev.kind === "side" || ev.kind === "select")) return true;   // don't fire pads while learning
    return false;
  },
};

// ─── dev helpers: ?dev loads the fake, ?dev&wizard=learn|color opens one ───
if (DEV && !(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.openpad && !window.__devBridge)) {
  const s = document.createElement("script");
  s.src = "dev-wizards.js";
  document.head.appendChild(s);
  const which = Q.get("wizard");
  if (which) s.addEventListener("load", () => setTimeout(() => {
    if (which === "learn") openLearn(); else if (which === "add") openAdd(); else if (which === "color") openColorCheck(Q.get("device") || "mf3d");
  }, 300));
}
})();
