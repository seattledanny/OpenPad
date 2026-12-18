// OpenPad v0.4 · Sync (clock source, djay Pro OSC, drop countdown, section actions) · page side.
// Bridge: config.clock, live.djay (top bar text), cmds, ring effect + screen mirror.
// app.js calls: OpenPadSync.chip() (top bar clock chip), .toggle() (chip click), .onUpdate(S), .onLive(L).
// Everything here is OFF until the user turns it on (dropFx false, sectionActions empty).
// v0.6: "Phrases" section after Drop countdown → phraseSet {bars} / {rings}.
// URL options (screenshots): &syncmenu = open the Sync popover on load.
(() => {
"use strict";
const Q = new URLSearchParams(location.search);
const STILL = Q.has("still");
const SECTIONS = ["Intro", "Verse", "Chorus", "Drop", "Groove", "Outro"];
const DEF = { source: "auto", oscPort: 10000, oscOffsetMs: 0, dropFx: false, dropFxSections: ["Drop"], sectionActions: {} };
const SRC = [["link", "Link"], ["djay", "djay OSC"], ["auto", "Auto"]];

const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const $ = s => document.querySelector(s);
const num = n => Math.round(+n || 0).toLocaleString("en-US");
const rate = n => num(Math.round((+n || 0) / 10) * 10);   // msgs/s to the nearest 10 so the chip doesn't flicker
const plural = (n, w) => `${n} ${w}${+n === 1 ? "" : "s"}`;
function setText(el, v) { if (el && el.textContent !== v) el.textContent = v; }
function setHTML(el, v) { if (el && el._h !== v) { el._h = v; el.innerHTML = v; } }
function setVar(el, k, v) { if (el && el["_" + k] !== v) { el["_" + k] = v; el.style.setProperty(k, v); } }
function cls(el, c, on) { if (el && el.classList.contains(c) !== !!on) el.classList.toggle(c, !!on); }
function post(msg) {
  try { window.webkit.messageHandlers.openpad.postMessage(msg); }
  catch (e) { console.error("openpad sync: could not send", msg && msg.cmd, e); }
}

let S = null, L = null, open = Q.has("syncmenu"), menuKey = "", pending = false, portErr = "";
let local = {};   // what we just asked native for (clockSet patches), until the next update says what it really saved
let localPh = {}; // v0.6: same for phraseSet patches
// v0.6 config.phrase: bars 4|8|16 (else 8), rings off by default.
const PHC = () => { const c = Object.assign({ bars: 8, rings: false }, (S && S.config && S.config.phrase) || {}, localPh);
  if (![4, 8, 16].includes(+c.bars)) c.bars = 8; c.bars = +c.bars; c.rings = !!c.rings; return c; };

const CK = () => { const c = Object.assign({}, DEF, (S && S.config && S.config.clock) || {}, local);
  if (!Array.isArray(c.dropFxSections)) c.dropFxSections = DEF.dropFxSections.slice();
  if (!c.sectionActions || typeof c.sectionActions !== "object") c.sectionActions = {};
  return c; };
const DJ = () => (L && L.djay && typeof L.djay === "object") ? L.djay : null;
const LK = () => Object.assign({}, S && S.status && S.status.link, L && L.link);
const modeOf = () => { const d = DJ(); return (d && d.mode) || CK().source || "auto"; };
const peersTxt = k => plural(+k.peers || 0, "peer");

// Which clock drives the engine right now. Native says it in live.link.source; older frames: guess like §4 Auto.
function srcNow() {
  const k = LK(), d = DJ(), m = modeOf();
  if (k.source === "link" || k.source === "djay") return k.source;
  if (m === "link") return "link";
  if (m === "djay") return "djay";
  return d && d.active && d.live ? "djay" : "link";
}

// ─── Top bar chip (§6 text). null = no djay info at all (pre-v0.4 native) → app.js keeps the old Link text. ───
function chip() {
  const d = DJ(); if (!d) return null;
  const k = LK(), m = modeOf(), src = srcNow();
  const bpm = +k.bpm || 0;
  const link = () => !k.enabled
    ? { dot: "off", label: "Link", text: "off", sub: "BPM · Link off", title: "Sync: Link is off. Click to pick the clock" }
    : { dot: +k.peers > 0 ? "" : "amber", label: "Link", text: `${peersTxt(k)}${bpm ? ` · ${bpm.toFixed(1)} BPM` : ""}`,
        sub: `BPM · Link · ${peersTxt(k)}`, title: "Sync: following Ableton Link. Click to pick the clock" };
  if (m === "link") return link();
  if (src === "djay" && d.active) {
    const deck = d.live != null ? `live deck ${d.live}` : "no deck playing";
    return { dot: "", label: "djay OSC", text: `${deck} · ${rate(d.rate)} msg/s`, sub: `BPM · djay${d.live != null ? " deck " + d.live : ""}`,
      title: "Sync: locked to djay Pro. Click for settings" };
  }
  if (d.error) {
    const l = m === "auto" ? link() : {};
    return { dot: "err", label: "djay OSC", text: String(d.error), html: `<span class="st-err">${esc(String(d.error))}</span>`, sub: l.sub || "BPM · djay", title: `Sync: ${d.error}. Click to change the port` };
  }
  if (m === "auto" && src === "link") {
    const l = link();
    return { dot: "amber", label: "djay OSC", text: `waiting · port ${d.port || CK().oscPort}`, html: `<span class="st-wait">waiting</span> · port ${esc(d.port || CK().oscPort)}`, sub: l.sub,
      title: "Sync: Auto. Using Link until djay's OSC arrives. Click for settings" };
  }
  return { dot: "amber", label: "djay OSC", text: `waiting · port ${d.port || CK().oscPort}`, html: `<span class="st-wait">waiting</span> · port ${esc(d.port || CK().oscPort)}`, sub: "BPM · djay · waiting",
    title: "Sync: waiting for djay's OSC. Click for settings" };
}

// ─── Popover ───
const wrap = () => $(".sync-wrap");
const menu = () => $(".syncmenu");
function toggle(v) {
  open = typeof v === "boolean" ? v : !open;
  if (!open) { pending = false; portErr = ""; }
  menuKey = ""; renderMenu();
}

function sectionList() {
  const c = CK(), d = DJ(), out = SECTIONS.slice();
  const add = n => { n = String(n || "").trim(); if (n && !out.some(x => x.toLowerCase() === n.toLowerCase())) out.push(n); };
  ((d && d.seen) || []).forEach(add);
  c.dropFxSections.forEach(add);
  Object.keys(c.sectionActions).forEach(add);
  return out;
}
// Pads that send MIDI (DJ app / Lights) on every device and bank. Native ships config.devices[].banks; older/dev = viewed device only.
function midiPads() {
  const c = (S && S.config) || {}, meta = (S && S.devices) || [];
  const list = Array.isArray(c.devices) && c.devices.length && c.devices.some(d => Array.isArray(d.banks))
    ? c.devices : [{ id: (S && S.device) || "mf3d", banks: c.banks || [] }];
  const name = d => { const m = meta.find(x => x.id === d.id); return String((m && m.name) || d.name || d.id).replace(/^Synido\s+/i, ""); };
  return list.map(d => ({ id: d.id, name: name(d), pads: (d.banks || []).flatMap((b, bi) => ((b && b.pads) || []).map((p, i) =>
    p && (p.type === "lights" || p.type === "dj") ? { key: `${d.id}/${bi + 1}-${i}`, label: `B${bi + 1} · ${p.name || "Pad " + (i + 1)}`, type: p.type } : null).filter(Boolean)) }))
    .filter(g => g.pads.length);
}
const sw = (on, key, label) => `<button class="sy-sw ${on ? "on" : ""}" data-sy="${key}" role="switch" aria-checked="${on}" title="${esc(label)}"><i></i></button>`;

function renderMenu() {
  const M = menu(), btn = $("[data-link]");
  if (!M) return;
  cls(btn, "open", open);
  M.hidden = !open;
  if (!open) return;
  const c = CK(), d = DJ() || {}, k = LK(), m = modeOf(), secs = sectionList(), groups = midiPads();
  const ph = PHC();
  const key = JSON.stringify([c, ph, m, !!k.enabled, secs, groups, portErr]);
  if (key === menuKey) { liveMenu(); return; }
  if (M.contains(document.activeElement) && document.activeElement.matches("input, select")) { pending = true; liveMenu(); return; }
  menuKey = key; pending = false;
  const many = groups.length > 1;
  const opts = cur => {
    const all = groups.flatMap(g => g.pads);
    let h = `<option value="" ${!cur ? "selected" : ""}>none</option>`;
    h += groups.map(g => { const o = g.pads.map(p => `<option value="${esc(p.key)}" ${p.key === cur ? "selected" : ""}>${esc(p.label)}${p.type === "lights" ? " · lights" : " · DJ app"}</option>`).join("");
      return many ? `<optgroup label="${esc(g.name)}">${o}</optgroup>` : o; }).join("");
    if (cur && !all.some(p => p.key === cur)) h += `<option value="${esc(cur)}" selected>${esc(cur)} · pad gone</option>`;
    return h;
  };
  const curLabel = cur => { if (!cur) return "none"; for (const g of groups) { const p = g.pads.find(x => x.key === cur); if (p) return (many ? g.name + " · " : "") + p.label; } return cur + " · pad gone"; };
  const port = d.port || c.oscPort;
  setHTML(M, `
    <div class="sy-head"><span class="eyebrow">Sync</span><span class="sy-now" data-sy-now></span></div>
    <div class="sy-sec">
      <div class="sy-lbl">Clock source</div>
      <div class="seg full sy-src">${SRC.map(([v, t]) => `<button data-sy-src="${v}" class="${m === v ? "on" : ""}">${t}</button>`).join("")}</div>
      <div class="sy-hint">Auto = djay when its OSC is arriving, else Link</div>
    </div>
    <div class="sy-sec">
      <div class="sy-row"><span class="sy-lbl">Ableton Link</span><span class="sy-val" data-sy-link></span>${sw(!!k.enabled, "link", "Ableton Link on or off")}</div>
    </div>
    <div class="sy-sec">
      <div class="sy-lbl">djay Pro OSC</div>
      <div class="sy-row">
        <label class="sy-f"><span>Port</span><span class="field sm"><input data-sy-port inputmode="numeric" value="${esc(c.oscPort)}" spellcheck="false" autocomplete="off"></span></label>
        <label class="sy-f"><span>Offset</span><span class="field sm"><input data-sy-off type="number" min="-100" max="100" step="5" value="${esc(c.oscOffsetMs)}"><em>ms</em></span></label>
      </div>
      ${portErr ? `<div class="sy-err">${esc(portErr)}</div>` : ""}
      <div class="sy-stat" data-sy-stat></div>
      <div class="sy-hint">In djay Pro: Settings → Advanced → Enable OSC, IP 127.0.0.1, port ${esc(port)}</div>
      <div class="sy-hint">If our beat lands before djay's sound, add ms.</div>
    </div>
    <div class="sy-sec">
      <div class="sy-row"><span class="sy-lbl">Drop countdown</span>${sw(!!c.dropFx, "dropFx", "Pad rings count down to the drop")}</div>
      <div class="sy-txt">Pad rings count down to the drop</div>
      <div class="sy-cd-lbl">Count down to:</div>
      <div class="sy-chips ${c.dropFx ? "" : "off"}">${secs.map(s => `<button data-sy-fxsec="${esc(s)}" class="${c.dropFxSections.includes(s) ? "on" : ""}">${esc(s)}</button>`).join("")}</div>
      <div class="sy-hint">${c.dropFx ? "Idle rings pulse faster in the last 4 bars, then flash white." : "Off. Turn it on to use it."}</div>
    </div>
    <div class="sy-sec">
      <div class="sy-row"><span class="sy-lbl">Phrases</span><div class="seg sy-bars">${[4, 8, 16].map(n => `<button data-sy-bars="${n}" class="${ph.bars === n ? "on" : ""}">${n}</button>`).join("")}</div></div>
      <div class="sy-txt">Bars in a phrase. Pads can pick their own.</div>
      <div class="sy-row"><span class="sy-lbl">Phrase rings</span>${sw(ph.rings, "phRings", "Idle pad rings fill up through the phrase")}</div>
      <div class="sy-txt">Idle pad rings fill up through the phrase</div>
      <div class="sy-hint">${ph.rings ? "Rings fill white bar by bar, then flash on the phrase downbeat." : "Off. The drop countdown wins when both are on."}</div>
    </div>
    <div class="sy-sec">
      <div class="sy-lbl">Section actions</div>
      <div class="sy-hint">Play a pad when djay hits a section. Off until you pick one.</div>
      ${groups.length ? `<div class="sy-acts">${secs.map(s => `<div class="sy-act"><span>${esc(s)}</span>
        <div class="field select sm ${c.sectionActions[s] ? "set" : ""}"><span class="txt">${esc(curLabel(c.sectionActions[s]))}</span><select data-sy-act="${esc(s)}">${opts(c.sectionActions[s] || "")}</select></div></div>`).join("")}</div>`
        : `<div class="sy-txt">No pads send MIDI yet. Make a pad DJ app or Lights first.</div>`}
    </div>`);
  liveMenu();
}
// Live bits inside the popover (15 Hz): text only, no rebuild.
function liveMenu() {
  const M = menu(); if (!M || M.hidden) return;
  const d = DJ() || {}, k = LK(), m = modeOf(), c = CK(), port = d.port || c.oscPort, ch = chip();
  setText(M.querySelector("[data-sy-link]"), !k.enabled ? "off" : `${peersTxt(k)}${+k.bpm ? ` · ${(+k.bpm).toFixed(1)} BPM` : ""}`);
  const st = M.querySelector("[data-sy-stat]");
  let t, c2 = "";
  if (!DJ()) t = "No djay info from the app yet";
  else if (d.error) { t = `${String(d.error).replace(/^./, x => x.toUpperCase())} · pick another port`; c2 = "err"; }
  else if (m === "link" || d.listening === false) t = "Not listening (clock source is Link)";
  else if (d.active) { t = `Listening on 127.0.0.1:${port} · ${rate(d.rate)} msg/s`; c2 = "ok"; }
  else t = `Listening on 127.0.0.1:${port} · nothing yet`;
  setText(st, t); if (st && st.dataset.c !== c2) { st.dataset.c = c2; }
  const now = M.querySelector("[data-sy-now]");
  const sd = srcNow() === "djay" ? (d.active ? "" : "amber") : !k.enabled ? "off" : +k.peers > 0 ? "" : "amber";   // dot = the clock in use now
  setHTML(now, DJ() ? `<span class="dot ${sd}"></span>${srcNow() === "djay" ? "djay" : "Link"} now` : "");
}

// ─── Now strip: track block + countdown pill (§6). Hidden when there's no djay track. ───
function renderNow() {
  const box = $("[data-np]"); if (!box) return;
  const d = DJ(), t = d && d.track;
  if (!t) { if (!box.hidden) { box.hidden = true; box.closest(".nowbar") && cls(box.closest(".nowbar"), "has-np", false); } return; }
  const key = JSON.stringify([t.deck, t.title, t.artist]);
  if (box._k !== key) {
    box._k = key;
    box.innerHTML = `<span class="np-deck">Deck ${esc(t.deck)}</span><span class="np-tx" title="${esc(t.title)} · ${esc(t.artist)}"><b>${esc(t.title || "Untitled")}</b>${t.artist ? `<span>${esc(t.artist)}</span>` : ""}</span>
      <span class="np-meta"></span><span class="np-sec"></span><span class="np-pill"><b></b><em></em></span>`;
    box._m = box.querySelector(".np-meta"); box._s = box.querySelector(".np-sec"); box._p = box.querySelector(".np-pill");
    box._pn = box._p.querySelector("b"); box._pe = box._p.querySelector("em");
  }
  box.hidden = false; cls(box.closest(".nowbar"), "has-np", true);
  const key2 = [t.key, t.camelot].filter(Boolean).join(" ");
  setText(box._m, [t.bpm ? `${(+t.bpm).toFixed(1)} BPM` : "", key2].filter(Boolean).join(" · "));
  const s = d.section, now = (s && s.now) || t.segment || "";
  setText(box._s, now); box._s.hidden = !now;
  const show = !!(s && s.next);
  box._p.hidden = !show;
  if (show) {
    const bars = +s.barsToNext || 0, beats = +s.beatsToNext || 0, last = bars <= 1;
    setText(box._pn, String(s.next).toUpperCase());
    setText(box._pe, bars <= 0 ? "now" : last ? `in ${plural(Math.max(1, beats), "beat")}` : `in ${plural(bars, "bar")}`);
    cls(box._p, "near", bars <= 2 && !last); cls(box._p, "last", last); cls(box._p, "fx", !!s.fx && CK().dropFx);
  }
}

// ─── Screen mirror of the pad-ring effect (§8) + pill pulse. CSS vars on .rig / the pill; rAF only while something moves. ───
const A = { on: false, sub: 1, lvl: 0, flash: 0, last: false, frac: 0, bpm: 120, t: 0 };
let raf = 0;
function plan(fromLive) {
  const d = DJ(), s = d && d.section, c = CK(), k = LK();
  const bars = s ? +s.barsToNext || 0 : 99;
  A.on = !!(c.dropFx && s && s.fx && bars >= 1 && bars <= 4);
  A.sub = bars <= 1 ? .25 : bars <= 2 ? .5 : 1;          // 4-3 bars = every beat, 2 = ½ beat, last bar = ¼ beat
  A.lvl = bars <= 1 ? 1 : bars <= 2 ? .8 : .6;            // getting brighter
  A.flash = d && c.dropFx ? Math.max(0, Math.min(1, +d.flash || 0)) : 0;
  A.last = !!(s && s.next && bars <= 1);
  if (fromLive || !A.t) { A.frac = typeof k.frac === "number" ? k.frac : 0; A.bpm = +k.bpm > 0 ? +k.bpm : 120; A.t = performance.now(); }
  const rig = $(".rig");
  cls(rig, "dropfx", A.on || A.flash > 0);
  if (!(A.on || A.flash > 0)) { setVar(rig, "--dfx", "0"); setVar(rig, "--dfl", "0"); }
  if (STILL) tick();
  else if ((A.on || A.flash > 0 || A.last) && !raf) raf = requestAnimationFrame(tick);
}
function tick() {
  raf = 0;
  const dtB = STILL ? 0 : Math.min(1.5, (performance.now() - A.t) / 1000 * A.bpm / 60);   // beats since the last live frame (capped)
  const fr = A.frac + dtB;
  const kick = sub => Math.exp(-(((fr % sub) + sub) % sub) / sub * 6);              // Beat Pulse
  const flash = Math.max(0, A.flash - dtB);
  const rig = $(".rig");
  if (A.on || flash > 0) {
    const r = v => (Math.round(v * 100) / 100).toFixed(2);
    setVar(rig, "--dfx", r(Math.max(A.on ? A.lvl * kick(A.sub) : 0, flash)));
    setVar(rig, "--dfl", r(flash));
  }
  const pill = $("[data-np] .np-pill");
  if (pill) setVar(pill, "--pk", A.last ? (Math.round(kick(1) * 100) / 100).toFixed(2) : "0");
  if (!STILL && (A.on || flash > 0 || A.last)) raf = requestAnimationFrame(tick);
}

// ─── Events (registered before app.js's, so Escape here wins) ───
document.addEventListener("click", e => {
  if (!open) return;
  const t = e.target, M = menu();
  if (t.closest("[data-link]")) return;                          // app.js toggles
  if (!M || !M.contains(t)) { toggle(false); return; }
  const src = t.closest("[data-sy-src]");
  if (src) { if (src.dataset.sySrc !== modeOf()) { M.querySelectorAll("[data-sy-src]").forEach(b => cls(b, "on", b === src)); post({ cmd: "clock", source: src.dataset.sySrc }); } return; }
  const s = t.closest(".sy-sw");
  if (s) {
    const on = !s.classList.contains("on"); cls(s, "on", on); s.setAttribute("aria-checked", on);
    if (s.dataset.sy === "link") post({ cmd: "link", enabled: on });
    if (s.dataset.sy === "dropFx") setPatch({ dropFx: on });
    if (s.dataset.sy === "phRings") phPatch({ rings: on });
    return;
  }
  const pb = t.closest("[data-sy-bars]");
  if (pb) { const n = +pb.dataset.syBars; if (n !== PHC().bars) { M.querySelectorAll("[data-sy-bars]").forEach(b => cls(b, "on", b === pb)); phPatch({ bars: n }); } return; }
  const fx = t.closest("[data-sy-fxsec]");
  if (fx) {
    const n = fx.dataset.syFxsec, cur = CK().dropFxSections.slice(), i = cur.indexOf(n);   // CK() includes clicks not echoed yet
    if (i >= 0) cur.splice(i, 1); else cur.push(n);
    cls(fx, "on", i < 0);
    setPatch({ dropFxSections: cur });
  }
});
document.addEventListener("change", e => {
  const s = e.target.closest && e.target.closest("select[data-sy-act]"); if (!s) return;
  const txt = s.parentElement.querySelector(".txt"); if (txt) txt.textContent = s.value ? s.options[s.selectedIndex].text.replace(/ · (lights|DJ app)$/, "") : "none";
  post({ cmd: "sectionAction", section: s.dataset.syAct, pad: s.value || null });
  s.blur();
});
function phPatch(patch) { Object.assign(localPh, patch); post({ cmd: "phraseSet", patch }); }
function setPatch(patch) { Object.assign(local, patch); post({ cmd: "clockSet", patch }); }
function commit(f) {
  const c = CK(), v = f.value.trim();
  if (f.matches("[data-sy-port]")) {
    const n = Number(v);
    if (!/^\d+$/.test(v) || n < 1024 || n > 65535) { portErr = "Port must be a number from 1024 to 65535"; f.value = c.oscPort; menuKey = ""; return; }
    portErr = ""; if (n !== +c.oscPort) setPatch({ oscPort: n });
  } else if (f.matches("[data-sy-off]")) {
    let n = Number(v); if (!isFinite(n) || v === "") { f.value = c.oscOffsetMs; return; }
    n = Math.max(-100, Math.min(100, Math.round(n / 5) * 5)); f.value = n;
    if (n !== +c.oscOffsetMs) setPatch({ oscOffsetMs: n });
  }
}
document.addEventListener("keydown", e => {
  const f = e.target.closest && e.target.closest("[data-sy-port], [data-sy-off]");
  if (f) {
    if (e.key === "Enter") { e.preventDefault(); f.blur(); }
    if (e.key === "Escape") { e.stopImmediatePropagation(); f.dataset.cancel = "1"; f.blur(); }
    return;
  }
  if (e.key === "Escape" && open) { e.stopImmediatePropagation(); toggle(false); }
});
document.addEventListener("focusout", e => {
  const f = e.target;
  if (!f.matches || !f.matches("[data-sy-port], [data-sy-off], select[data-sy-act]")) return;
  if (f.dataset.cancel) { delete f.dataset.cancel; menuKey = ""; }
  else if (!f.matches("select")) commit(f);
  setTimeout(() => { if (pending || !menuKey) { menuKey = ""; renderMenu(); } }, 0);
});

window.OpenPadSync = {
  chip,
  toggle,
  isOpen: () => open,
  // A new state = the truth: drop our pending patches and redraw the popover from it (a rejected change flips back).
  onUpdate(state) { S = state; local = {}; localPh = {}; menuKey = ""; const M = menu(); if (M) M._h = null; renderMenu(); renderNow(); plan(false); },
  onLive(frame) { L = frame; if (!S) return; if (open) renderMenu(); renderNow(); plan(true); },
};
})();
