// OpenPad Lights tab (v0.9). Runs ONE light show (ui/lights/shows/*.js) about 30 times a second.
// Its 4x4 colour picture is drawn on the on-screen controller (Lights tab) and, when "On the controller" is on
// (or the startup show plays), sent to the app (lightsFrame), which lights the real pads through the device's
// own LED driver. Bigger grids scale the 4x4 picture. Pads keep playing while a show runs.
// Page → native: {cmd:"lightsFrame", rgb:[48 x 0-255]} (empty = stop), {cmd:"lightsSet", patch:{...}}.
// Native → page: config.lights (settings), events "hit" (pad presses) and "tilt" (devices with a tilt block).
// URL: ?lx=<show id> picks a show, ?lxt=<seconds> freezes the show clock (screenshots).
(() => {
"use strict";
const OL = window.OpenPadLights;
if (!OL) { console.error("openpad lights: ui/lights/lib.js did not load; the Lights tab is off"); return; }
const A = () => window.OpenPadApp || null;
const Q = new URLSearchParams(location.search);
const FREEZE = Q.has("lxt") ? Math.max(0, +Q.get("lxt") || 0) : null;
const FPS = 30, STEP = 1000 / FPS;
const DEF = { on: false, show: "ripple", speed: 1, brightness: 80, palette: "show", hue: 200, startup: true, startupShow: "spiral",
  follow: false, keepPlaying: true };
const PALETTES = [["show", "As made"], ["fire", "Fire"], ["ice", "Ice"], ["neon", "Neon"], ["bank", "Bank"], ["mono", "One"]];
const PAL_HUES = { fire: [0, 0.05, 0.1, 0.14], ice: [0.49, 0.54, 0.6, 0.66], neon: [0.83, 0.53, 0.24, 0.75] };
const SPEEDS = [[0.5, "½×"], [0.75, "¾×"], [1, "1×"], [1.5, "1½×"], [2, "2×"]];
const GROUP_WORD = { Startup: "Intros", Press: "Hit the pads", Tilt: "Tilt", Beat: "Beat" };

let set = { ...DEF };
if (Q.get("lx")) set.show = Q.get("lx");
let ready = false;          // show files loaded
let run = null;             // { show, clock, st, presses, shakes, startup, len }
let startupDone = false, gotConfig = false;
let last = 0, timer = null, levelS = 0, beatAt = null, tilt = { x: 0, y: 0 }, tiltFrom = "none", tiltPrev = null;
let sentDevice = false, panelKey = "", ledHex = null, lastPic = null;
let dragging = null;        // slider key being dragged: settings echoes don't move it back
const broken = new Set();   // shows that threw: not run again this session

const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const byId = id => OL.shows.find(s => s.id === id) || null;
const mode = () => (A() && A().mode) || "load";
const dev = () => (A() && A().device) || null;

// ─── load the show files (classic scripts: the app reads ui/ over file://) ───
function loadShows() {
  const files = Array.isArray(OL.files) ? OL.files : [];
  let left = files.length;
  const done = () => { if (--left <= 0) { ready = true; panelKey = ""; renderPanel(); maybeStartup(); kick(); } };
  if (!left) { ready = true; return; }
  for (const f of files) {
    if (!/^[a-z0-9-]+\.js$/.test(f)) { console.warn("openpad lights: skipped file name", f); done(); continue; }
    const s = document.createElement("script");
    s.src = "lights/shows/" + f;
    s.onload = done;
    s.onerror = () => { console.warn("openpad lights: could not load", f); done(); };
    document.body.appendChild(s);
  }
}

// ─── settings ───
function save(patch) {
  Object.assign(set, patch);
  if (A()) A().post({ cmd: "lightsSet", patch });
  if ("show" in patch || "palette" in patch) lastPic = null;
  if ("show" in patch) startShow(set.show, false);   // also ends a startup show that is still playing
  panelKey = ""; renderPanel(); kick();
}

function onUpdate(S) {
  const l = S && S.config && S.config.lights;
  if (l && typeof l === "object") for (const k of Object.keys(DEF)) if (k !== dragging && l[k] !== undefined && typeof l[k] === typeof DEF[k]) set[k] = l[k];
  if (Q.get("lx") && byId(Q.get("lx"))) set.show = Q.get("lx");
  renderPanel();   // redraws only if something it shows changed (a redraw mid-drag would drop the tilt pad)
  gotConfig = true; maybeStartup();
  kick();
}
/** Once per launch, after both the settings and the show files are in. */
function maybeStartup() {
  if (startupDone || !ready || !gotConfig) return;
  startupDone = true;
  if (set.startup && byId(set.startupShow) && FREEZE == null) startShow(set.startupShow, true);
}

// ─── the show clock ───
function startShow(id, startup) {
  const show = broken.has(id) ? null : byId(id);
  if (!show) { run = null; return; }
  run = { show, clock: 0, st: {}, presses: [], shakes: [], startup, len: show.len || 0 };
}
const wantPicture = () => set.on || (run && run.startup) || (mode() === "lights" && !document.hidden);   // hidden + screen only = rest
const wantDevice = () => set.on || (run && run.startup);

function kick() {
  if (!ready || timer || !wantPicture()) return;
  if (!run || (!run.startup && run.show.id !== set.show)) startShow(set.show, false);
  last = performance.now();
  timer = setTimeout(tick, 0);
}

function stop() {
  clearTimeout(timer); timer = null;
  if (sentDevice && A()) { A().post({ cmd: "lightsFrame", rgb: [] }); sentDevice = false; }
  clearScreen();
}

function tick() {
  timer = null;
  try { step(); } catch (e) { console.error("openpad lights: tick", e); }
  if (!timer && wantPicture() && run) timer = setTimeout(tick, STEP);   // a throw never stops the loop for good
}
function step() {
  if (!wantPicture()) { stop(); return; }
  const now = performance.now(), dt = Math.min(0.1, (now - last) / 1000); last = now;
  if (!run || (!run.startup && run.show.id !== set.show)) startShow(set.show, false);   // the chosen show changed (settings came in)
  if (!run) { stop(); return; }
  run.clock = FREEZE != null ? FREEZE : run.clock + dt * set.speed;
  const pic = frame(dt);
  if (pic) { lastPic = pic; draw(pic); send(pic); }
  // startup show: once, then the chosen show (or nothing). Startup shows picked in the tab loop.
  if (run.len && run.clock > run.len + (run.startup ? 0.3 : 1.2) && FREEZE == null) {
    if (run.startup) { run = null; if (!set.on && mode() !== "lights") { stop(); return; } }
    else startShow(run.show.id, false);
  }
  timer = setTimeout(tick, Math.max(4, STEP - (performance.now() - now)));
}
document.addEventListener("visibilitychange", () => { if (!document.hidden) kick(); });

// ─── input for the show ───
function hexRGB(h) {
  const m = /^#?([0-9a-f]{6})$/i.exec(String(h).trim()); if (!m) return null;
  const n = parseInt(m[1], 16); return [(n >> 16 & 255) / 255, (n >> 8 & 255) / 255, (n & 255) / 255];
}
function ledRGB(name) {
  if (!ledHex) { ledHex = {}; const cs = getComputedStyle(document.documentElement);
    for (const c of ["red", "orange", "amber", "gold", "lime", "green", "cyan", "blue", "purple", "pink", "white"]) ledHex[c] = hexRGB(cs.getPropertyValue("--led-" + c)); }
  return ledHex[name] || null;
}
function gridRC() { const d = dev(), g = (d && d.grid) || {}; return { rows: Math.max(1, +g.rows || 4), cols: Math.max(1, +g.cols || 4) }; }
/** Device slot → 4x4 cell, and the device slot that stands for a 4x4 cell. */
function toCell(i) { const { rows, cols } = gridRC(); const r = Math.floor(i / cols), c = i % cols; return Math.min(3, Math.floor(r * 4 / rows)) * 4 + Math.min(3, Math.floor(c * 4 / cols)); }
function fromCell(k) { const { rows, cols } = gridRC(); return Math.min(rows - 1, Math.floor((k >> 2) * rows / 4)) * cols + Math.min(cols - 1, Math.floor((k & 3) * cols / 4)); }

function bankInput() {
  const a = A(); const pads = [];
  for (let k = 0; k < 16; k++) {
    let p = null; try { p = a && a.padOf(a.bank, fromCell(k)); } catch (_) {}
    pads.push(p && p.type !== "empty" && p.color && p.color !== "off" ? ledRGB(p.color) : null);
  }
  return { pads, active: Math.min(4, Math.max(1, (a && a.bank) || 1)) };
}
function beats() {
  const l = A() && A().live && A().live.link; if (!l) return null;
  const bpm = +l.bpm > 20 ? +l.bpm : 120;
  const pos = ((+l.bar || 1) - 1) * 4 + ((+l.beat || 1) - 1) + (+l.frac || 0);
  if (!beatAt || beatAt.pos !== pos) beatAt = { pos, at: performance.now() };
  return { bpm, now: beatAt.pos + (performance.now() - beatAt.at) / 1000 * bpm / 60 };
}
function musicLevel() {
  const lv = (A() && A().live && A().live.levels) || {}; let m = 0;
  for (const k in lv) m = Math.max(m, +lv[k] || 0);
  levelS += (clamp(m) - levelS) * (m > levelS ? 0.5 : 0.08);
  return levelS;
}

function frame(dt) {
  const r = run, t = r.clock;
  r.presses = r.presses.filter(p => p.up == null || t - p.up < 6).slice(-24);
  r.shakes = r.shakes.filter(s => t - s.t < 3).slice(-8);
  const b = beats() || { bpm: 120, now: t * 2 };
  const inp = { presses: r.presses, tilt: { x: tilt.x, y: tilt.y }, shakes: r.shakes, bpm: b.bpm, beatT0: t - b.now * 60 / b.bpm,
    bank: bankInput(), dt: dt * set.speed, level: musicLevel() };
  let o;
  try { o = r.show.frame(t, inp, r.st); }
  catch (e) {   // a broken show: say so once, stop it, never run it again this session
    console.error("openpad lights: show", r.show.id, e);
    broken.add(r.show.id); const nm = r.show.name; run = null; panelKey = ""; renderPanel();
    if (A()) A().toast(`Light show "${nm}" hit an error and was stopped`, 4000);
    return null;
  }
  if (!o || !Array.isArray(o.rings) || o.rings.length < 16) return null;
  return { rings: o.rings.slice(0, 16).map(c => post(c, inp)), bars: Array.isArray(o.bars) ? o.bars.slice(0, 4).map(v => clamp(+v || 0) * set.brightness / 100) : [0, 0, 0, 0], bank: inp.bank };
}

// colour palette, brightness, follow the music
function hsvOf([r, g, b]) {
  const M = Math.max(r, g, b), m = Math.min(r, g, b), d = M - m;
  let h = 0; if (d > 1e-6) h = M === r ? ((g - b) / d) % 6 : M === g ? (b - r) / d + 2 : (r - g) / d + 4;
  return [((h / 6) % 1 + 1) % 1, M ? d / M : 0, M];
}
function rgbOf(h, s, v) {
  h = (((h % 1) + 1) % 1) * 6; const i = Math.floor(h), f = h - i, p = v * (1 - s), q = v * (1 - s * f), u = v * (1 - s * (1 - f));
  return [[v, u, p], [q, v, p], [p, v, u], [p, q, v], [u, p, v], [v, p, q]][i % 6];
}
function post(c, inp, k) {
  c = Array.isArray(c) ? c.map(v => clamp(+v || 0)) : [0, 0, 0];
  let [h, s, v] = hsvOf(c);
  if (set.palette === "mono") h = set.hue / 360;
  else if (PAL_HUES[set.palette]) h = PAL_HUES[set.palette][Math.min(3, Math.floor(h * 4))];
  let out = set.palette === "show" ? c : rgbOf(h, s, v);
  const g = set.brightness / 100 * (set.follow ? 0.25 + 0.75 * inp.level : 1);
  return out.map(x => clamp(x * g));
}
function bankTint(pic) {   // "Bank" palette: each pad takes its own bank colour, the show sets how bright
  if (set.palette !== "bank") return pic;
  pic.rings = pic.rings.map((c, k) => { const base = pic.bank.pads[k]; if (!base) return c; const v = Math.max(...c); const m = Math.max(...base) || 1; return base.map(x => x / m * v); });
  return pic;
}

// ─── screen + controller ───
const css = c => `rgb(${Math.round(c[0] * 255)},${Math.round(c[1] * 255)},${Math.round(c[2] * 255)})`;
function draw(pic) {
  bankTint(pic);
  if (mode() !== "lights") return;
  const pads = document.querySelectorAll(".rig .pad");
  pads.forEach((el, i) => {
    const c = pic.rings[toCell(i)] || [0, 0, 0], v = Math.max(...c);
    el.style.setProperty("--lx", css(v > 0.001 ? c.map(x => x / v) : [0, 0, 0]));
    el.style.setProperty("--lv", v.toFixed(3));
  });
  document.querySelectorAll(".rig .bars .bar span").forEach((el, j) => el.style.setProperty("--lv", (pic.bars[j] || 0).toFixed(3)));
}
function clearScreen() {
  document.querySelectorAll(".rig .pad").forEach(el => { el.style.removeProperty("--lx"); el.style.removeProperty("--lv"); });
  document.querySelectorAll(".rig .bars .bar span").forEach(el => el.style.removeProperty("--lv"));
}
function send(pic) {
  const a = A(); if (!a) return;
  if (!wantDevice()) { if (sentDevice) { a.post({ cmd: "lightsFrame", rgb: [] }); sentDevice = false; } return; }
  const rgb = []; for (const c of pic.rings) for (const x of c) rgb.push(Math.round(clamp(x) * 255));
  a.post({ cmd: "lightsFrame", rgb }); sentDevice = true;
}

// ─── events: pad hits → presses, tilt → tilt + shakes ───
function onEvent(ev) {
  if (!ev || !run) return;
  if (ev.kind === "hit") {
    const a = A(); if (a && ev.device != null && a.device && ev.device !== a.device.id) return;   // only the shown controller (same grid)
    const pad = toCell(+ev.pad || 0), t = run.clock;
    if (ev.down !== false) run.presses.push({ pad, t, up: null });
    else { const p = [...run.presses].reverse().find(x => x.pad === pad && x.up == null); if (p) p.up = Math.max(t, p.t + 0.02); }
  } else if (ev.kind === "tilt") {
    const a = A(); if (a && a.device && ev.device !== a.device.id) return;
    tiltFrom = "device"; setTilt(clamp(+ev.x || 0, -1, 1), clamp(+ev.y || 0, -1, 1));
  }
}
function setTilt(x, y) {
  const now = performance.now();
  if (tiltPrev && run) {   // a fast swing = a shake
    const dt = Math.max(0.016, (now - tiltPrev.at) / 1000), sp = Math.hypot(x - tiltPrev.x, y - tiltPrev.y) / dt;
    const lastShake = run.shakes.length ? run.shakes[run.shakes.length - 1].t : -9;
    if (sp > 7 && run.clock - lastShake > 0.35) run.shakes.push({ t: run.clock, power: clamp((sp - 5) / 12, 0.3, 1) });
  }
  tiltPrev = { x, y, at: now }; tilt = { x, y };
  const dot = document.querySelector(".lx-tilt i");
  if (dot) { dot.style.left = `${50 + x * 42}%`; dot.style.top = `${50 + y * 42}%`; }
}

// ─── panel ───
const seg = (opts, on, key) => `<div class="seg full lx-seg" data-lx="${key}">${opts.map(([v, t]) =>
  `<button type="button" data-v="${esc(v)}" class="${String(v) === String(on) ? "on" : ""}">${t}</button>`).join("")}</div>`;
const sw = (on, key, label) => `<button type="button" class="lx-sw ${on ? "on" : ""}" data-lxsw="${key}" role="switch" aria-checked="${on}"><i></i><span>${label}</span></button>`;

function renderPanel() {
  const box = document.querySelector(".lx-panel .lx-scroll"); if (!box) return;
  const d = dev() || {}, show = byId(set.show);
  const canLed = d.led && d.led !== "none", conn = !!d.connected;
  const key = JSON.stringify([ready, set, d.id, d.led, conn, d.tilt, d.name, tiltFrom, [...broken]]);
  if (key === panelKey || dragging) return; panelKey = key;
  if (!ready) { box.innerHTML = `<div class="lx-note">Loading light shows…</div>`; return; }
  if (!OL.shows.length) { box.innerHTML = `<div class="lx-note">No light shows could be loaded. Check ui/lights/shows/.</div>`; return; }
  const groups = ["Startup", "Press", "Tilt", "Beat"].map(g => [g, OL.shows.filter(s => s.group === g)]).filter(([, l]) => l.length);
  const note = !canLed ? `This controller's lights can't be set from the computer. The show plays on screen only.`
    : !conn ? `${esc(d.name || "The controller")} is not connected. The show plays on screen until it is.` : "";
  const tiltWord = d.tilt ? (tiltFrom === "device" ? "From the controller. You can also drag here." : "Tilt the controller, or drag here.")
    : "This controller has no tilt. Drag here to tilt. Swing fast to shake.";
  const startups = OL.shows.filter(s => s.group === "Startup");
  box.innerHTML = `
    <div class="p-sec lx-top">
      <div class="eyebrow">Lights${d.name ? " · " + esc(d.name) : ""}</div>
      ${sw(set.on, "on", "On the controller")}
      <div class="lx-status ${set.on && canLed ? "on" : ""}">${!canLed ? "Screen only: this controller's lights can't be set" : set.on ? `On: live on the ${esc(d.name || "controller")}` : "Off: preview on screen only"}</div>
      <div class="hint-s">Pads still play while a show runs.</div>
      ${note ? `<div class="lx-note">${note}</div>` : ""}
    </div>
    <div class="p-sec">
      <div class="eyebrow">Show</div>
      ${show ? `<div class="lx-about"><b>${esc(show.name)}</b> ${esc(show.about || "")}</div>` : ""}
      ${groups.map(([g, l]) => `<div class="lx-group"><span class="lx-gname">${esc(GROUP_WORD[g] || g)}</span><div class="lx-shows">${l.map(s =>
        `<button type="button" class="lx-show ${s.id === set.show ? "on" : ""}" data-lxshow="${esc(s.id)}" title="${esc(s.about || "")}" ${broken.has(s.id) ? "disabled" : ""}>${esc(s.name)}</button>`).join("")}</div></div>`).join("")}
    </div>
    <div class="p-sec">
      <div class="eyebrow">React</div>
      ${sw(set.follow, "follow", "Follow the music")}
      <div class="hint-s">Brighter when OpenPad's sounds are louder.</div>
      <div class="lx-tiltrow"><div class="lx-tilt" data-lxtilt title="Drag to tilt"><i></i></div><div class="hint-s">${tiltWord}</div></div>
      ${sw(set.keepPlaying, "keepPlaying", "Playing pads keep their light")}
    </div>
    <div class="p-sec">
      <div class="eyebrow">When OpenPad starts</div>
      ${sw(set.startup, "startup", "Play an intro when OpenPad starts")}
      ${set.startup ? seg(startups.map(s => [s.id, esc(s.name)]), set.startupShow, "startupShow") : ""}
    </div>
    <div class="p-sec lx-tune">
      <div class="row"><label>Speed</label>${seg(SPEEDS, set.speed, "speed")}</div>
      <div class="row"><label>Brightness</label><input type="range" class="lx-range" data-lxr="brightness" min="5" max="100" step="1" value="${Math.round(set.brightness)}"><span class="val">${Math.round(set.brightness)}%</span></div>
      <div class="row"><label>Colours</label>${seg(PALETTES, set.palette, "palette")}</div>
      ${set.palette === "mono" ? `<div class="row"><label>Colour</label><input type="range" class="lx-range lx-hue" data-lxr="hue" min="0" max="359" step="1" value="${Math.round(set.hue)}"><span class="lx-chip" style="background:hsl(${Math.round(set.hue)} 95% 55%)"></span></div>` : ""}
    </div>`;
  setTilt(tilt.x, tilt.y);
}

document.addEventListener("click", e => {
  const t = e.target; if (!t.closest || !t.closest(".lx-panel")) return;
  const sh = t.closest("[data-lxshow]"); if (sh) { save({ show: sh.dataset.lxshow }); return; }
  const sb = t.closest(".lx-seg button");
  if (sb) { const k = sb.parentElement.dataset.lx, v = sb.dataset.v; save({ [k]: k === "speed" ? +v : v }); return; }
  const s = t.closest("[data-lxsw]"); if (s) { const k = s.dataset.lxsw; save({ [k]: !set[k] }); }
});
document.addEventListener("input", e => {
  const r = e.target.closest && e.target.closest("[data-lxr]"); if (!r) return;
  const k = r.dataset.lxr, v = +r.value;
  set[k] = v; dragging = k;   // live while dragging; saved on change
  const val = r.parentElement.querySelector(".val"); if (val) val.textContent = `${v}%`;
  const chip = r.parentElement.querySelector(".lx-chip"); if (chip) chip.style.background = `hsl(${v} 95% 55%)`;
});
document.addEventListener("change", e => {
  const r = e.target.closest && e.target.closest("[data-lxr]"); if (r) { dragging = null; save({ [r.dataset.lxr]: +r.value }); }
});
// tilt pad: drag = tilt, let go = level again
document.addEventListener("pointerdown", e => {
  const pad = e.target.closest && e.target.closest("[data-lxtilt]"); if (!pad || e.button !== 0) return;
  e.preventDefault(); pad.setPointerCapture(e.pointerId); pad.classList.add("held");
  const move = ev => { const r = pad.getBoundingClientRect();
    setTilt(clamp(((ev.clientX - r.left) / r.width) * 2 - 1, -1, 1), clamp(((ev.clientY - r.top) / r.height) * 2 - 1, -1, 1)); };
  const up = () => { pad.removeEventListener("pointermove", move); pad.classList.remove("held"); setTilt(0, 0); tiltPrev = null; };
  pad.addEventListener("pointermove", move);
  for (const k of ["pointerup", "pointercancel", "lostpointercapture"]) pad.addEventListener(k, up, { once: true });
  move(e);
});

function onMode(m) {
  document.body.classList.toggle("lx-on", m === "lights");
  if (m === "lights") { panelKey = ""; renderPanel(); kick(); if (lastPic) draw(lastPic); }
  else { clearScreen(); if (!wantPicture()) stop(); }
}

Object.assign(OL, { onUpdate, onEvent, onMode });
Object.defineProperties(OL, {   // live getters (Object.assign would copy today's values)
  settings: { get: () => ({ ...set }), configurable: true },
  running: { get: () => (run ? run.show.id : null), configurable: true },
});
loadShows();
})();
