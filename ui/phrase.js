// OpenPad v0.6 · Bar counter + phrases · page side.
// Bridge: live.phrase, pad ph/phOf/phrase, ring screen mirror. Look: phrase.css.
// app.js calls: OpenPadPhrase.onLive(L, S) after the pads are drawn, .padBc(P, x) per pad, .retick(el), .q(L).
// Draws: the phrase strip .phbar (above the Now strip, Perform only), body.has-ph, ticks, --ph-tick-ms, --pk pulse, ring mirror.
(() => {
"use strict";
const STILL = new URLSearchParams(location.search).has("still");
const html = document.documentElement;
const $ = s => document.querySelector(s);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const plural = (n, w) => `${n} ${w}${+n === 1 ? "" : "s"}`;
function setText(el, v) { if (el && el.textContent !== v) el.textContent = v; }
function setHTML(el, v) { if (el && el._h !== v) { el._h = v; el.innerHTML = v; } }
function setVar(el, k, v) { if (el && el["_" + k] !== v) { el["_" + k] = v; el.style.setProperty(k, v); } }
function cls(el, c, on) { if (el && el.classList.contains(c) !== !!on) el.classList.toggle(c, !!on); }
// Restart a one-shot CSS animation: remove, force a reflow, add again.
function retick(el) { if (!el) return; el.classList.remove("tick"); void el.offsetWidth; el.classList.add("tick"); }

const KNOWN = new Set(["intro", "verse", "chorus", "drop", "groove", "outro", "trim"]);
const secCls = t => "sec-" + (t && KNOWN.has(String(t).toLowerCase()) ? String(t).toLowerCase() : "unknown");
const LENS = [4, 8, 16];
const lenOf = n => LENS.includes(+n) ? +n : 8;
const INFO = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="9"/><path d="M12 11v6M12 7.5v.5"/></svg>`;
const q = L => { const v = +(L && L.link && L.link.quantum); return v > 0 ? v : 4; };   // beats per bar (Link quantum; 4 if not sent)
const segs = (n, bar) => Array.from({ length: n }, (_, j) => `<i class="${j < bar - 1 ? "on" : j === bar - 1 ? "now" : ""}"></i>`).join("");
// Segment classes in place (no rebuild); `pop` on the new current segment when the bar moved (not on the phrase downbeat).
function paintSegs(it, bar, pop) {   // it = the <i> segments
  for (let j = 0; j < it.length; j++) {
    const c = j < bar - 1 ? "on" : j === bar - 1 ? (pop ? "now pop" : "now") : "";
    if (it[j].className !== c && !(c === "now" && it[j].className === "now pop")) it[j].className = c;
  }
}

// ─── Phrase strip ───
const PB = { el: null, lay: "", last: null, bar: 0, down: false, bpmMs: 0, raf: 0, frac: 0, bpm: 120, t: 0, isLast: false };
function strip(L, mode) {
  const el = $("[data-ph]"); if (!el) return;
  if (mode !== "perform") { cls(document.body, "has-ph", false); stopPulse(); PB.down = !!(L && L.phrase && L.phrase.downbeat); return; }   // Perform only (CSS hides it in Load)
  const ph = L && L.phrase && typeof L.phrase === "object" ? L.phrase : null;
  if (!ph) { if (!el.hidden) { el.hidden = true; PB.lay = ""; } cls(document.body, "has-ph", false); stopPulse(); return; }
  const n = lenOf(ph.bars), bar = Math.max(1, Math.min(n, Math.round(+ph.bar) || 1)), sx = ph.sections && typeof ph.sections === "object" ? ph.sections : null;
  el.hidden = false;
  cls(document.body, "has-ph", !!sx);   // the Now strip drops its section + countdown pills only when this strip shows them
  const lay = (sx ? "s" : "l") + n;
  if (PB.lay !== lay) {
    PB.lay = lay; PB.bar = bar; el._h = null;
    const head = `<span class="eyebrow">Phrase</span><span class="ph-n">bar <b></b><em></em></span><span class="ph-m" data-n="${n}">${segs(n, bar)}</span><span class="ph-sep"></span>`;
    el.innerHTML = sx ? `${head}<span class="ph-secs"></span><span class="ph-in"></span><div class="ph-tl"></div>`
      : `${head}<span class="ph-in"></span><span class="ph-hint" hidden>${INFO}<span></span></span>`;
    PB.n = el.querySelector(".ph-n"); PB.nb = PB.n.querySelector("b"); PB.ne = PB.n.querySelector("em"); PB.m = el.querySelector(".ph-m");
    PB.secs = el.querySelector(".ph-secs"); PB.inn = el.querySelector(".ph-in"); PB.tl = el.querySelector(".ph-tl"); PB.hint = el.querySelector(".ph-hint");
  }
  // counter + meter
  setText(PB.nb, String(bar)); setText(PB.ne, `of ${n}`);
  const t = `bar ${bar} of ${n}`; if (PB.n.title !== t) PB.n.title = t;
  const moved = bar !== PB.bar; PB.bar = bar;
  paintSegs(PB.m.children, bar, moved && bar > 1 && !STILL);
  // phrase downbeat: the stronger tick, on the false → true edge only
  const down = !!ph.downbeat;
  if (down && !PB.down && !STILL) [PB.m, PB.n, PB.tl].forEach(retick);
  PB.down = down;
  let last = false, near = false;
  if (sx) {
    const nx = sx.next ? String(sx.next) : "", inBars = Math.max(0, Math.round(+sx.inBars || 0)), inBeats = Math.max(1, Math.round(+sx.inBeats || 1));
    setHTML(PB.secs, `<span class="ph-tag ${secCls(sx.now)}">${esc(sx.now || "?")}</span>${nx ? `<span class="ph-arrow">→</span><span class="ph-tag nx ${secCls(nx)}">${esc(nx)}</span>` : ""}`);
    if (!nx) setHTML(PB.inn, "next section: not known yet");
    else {
      last = inBars <= 1; near = !last && inBars <= 4;
      setHTML(PB.inn, `${esc(nx)} in <b>${last ? plural(inBeats, "beat") : plural(inBars, "bar")}</b>`);
    }
    timeline(sx, ph, L);
  } else {
    const nb = ph.next && ph.next.inBars != null ? Math.max(1, Math.round(+ph.next.inBars)) : null;
    setHTML(PB.inn, nb != null ? `next phrase in <b>${plural(nb, "bar")}</b>` : "");
    PB.hint.hidden = !ph.hint; setText(PB.hint.lastChild, ph.hint ? String(ph.hint).replace(/^./, c => c.toUpperCase()) : "");
  }
  cls(el, "near", near); cls(el, "last", last);
  PB.isLast = last;
  pulse(L);
}
// Timeline blocks as native sends them (Phrase.timeline). Rebuilt only when the blocks change; --p moves every frame.
function timeline(sx, ph, L) {
  const blocks = Array.isArray(sx.blocks) ? sx.blocks.filter(b => b && isFinite(+b.bar)) : [];
  const barNo = +ph.barNo || 0;
  // The block the play-head is in (by bar range; the engine can mark later blocks "now" too while the section lasts)
  let cur = blocks.findIndex(b => barNo >= +b.bar && barNo < +b.bar + (+b.bars || 8));
  if (cur < 0) cur = blocks.findIndex(b => b.state === "now");
  const h = blocks.map((b, i) => {
    const st = ["past", "now", "next", "seen", "unknown"].includes(b.state) ? b.state : "unknown", ty = st === "unknown" ? null : b.type, bars = +b.bars || 8;
    return `<div class="ph-blk ${secCls(ty)}${b.cont ? " cont" : ""}" data-st="${st}" title="bars ${+b.bar}–${+b.bar + bars - 1}${ty ? " · " + esc(ty) : ""}">${i === cur ? `<span class="ph-done"></span>` : ""}<b>${esc(ty || "?")}</b><em>${+b.bar}</em>${i === cur ? `<span class="ph-head"></span>` : ""}</div>`;
  }).join("");
  setHTML(PB.tl, h);
  const now = cur >= 0 ? PB.tl.children[cur] : null;
  if (now) {
    const b = blocks[cur], bars = +b.bars || 8;
    const p = Math.max(0, Math.min(1, (barNo - +b.bar + ((+ph.beat || 1) - 1 + (+ph.frac || 0)) / q(L)) / bars));
    setVar(now, "--p", p.toFixed(3));
  }
}
// --pk (1 on each beat, falling to 0) for the last-bar lime ring. rAF only while .last.
function pulse(L) {
  const k = (L && L.link) || {};
  const ph = L && L.phrase;   // the phrase grid's own frac first (djay or Link), then the clock's
  PB.frac = ph && typeof ph.frac === "number" ? ph.frac : typeof k.frac === "number" ? k.frac : 0; PB.bpm = bpmOf(L) || 120; PB.t = performance.now();
  if (!PB.isLast) { stopPulse(); return; }
  if (STILL) pk(); else if (!PB.raf) PB.raf = requestAnimationFrame(pk);
}
function pk() {
  PB.raf = 0;
  const el = $("[data-ph]"); if (!el) return;
  const fr = PB.frac + (STILL ? 0 : Math.min(1.5, (performance.now() - PB.t) / 1000 * PB.bpm / 60));
  setVar(el, "--pk", (Math.round(Math.exp(-(fr % 1) * 6) * 100) / 100).toFixed(2));
  if (!STILL && PB.isLast) PB.raf = requestAnimationFrame(pk);
}
function stopPulse() { if (PB.raf) cancelAnimationFrame(PB.raf); PB.raf = 0; setVar($("[data-ph]"), "--pk", "0"); }

// ─── Pad pill (.bc) with the phrase count. Returns true when it drew the phrase pill. ───
// P = app.js pad record { el, bc, bcN, dots }. x = live pad entry. Loops only: it replaces the v0.4 loop count (one-shots never had a pill).
function padBc(P, x) {
  const on = x.s === "loop" && x.ph != null && LENS.includes(+x.phOf);
  if (!on) {
    if (P._phOf) {   // back to the v0.4 loop counter: 4 beat dots
      P._phOf = 0; P.bc.classList.remove("ph", "tick"); delete P.bc.dataset.n;
      P.bc.innerHTML = "<b></b><i></i><i></i><i></i><i></i>"; P.bcN = P.bc.querySelector("b"); P.dots = [...P.bc.querySelectorAll("i")];
    }
    P._ph = null;
    return false;
  }
  const n = +x.phOf, b = Math.max(1, Math.min(n, Math.round(+x.ph) || 1));
  if (P._phOf !== n) {
    P._phOf = n; P.bc.classList.add("ph"); P.bc.dataset.n = n;
    P.bc.innerHTML = `<b></b>${segs(n, b)}`; P.bcN = P.bc.querySelector("b"); P.dots = [...P.bc.querySelectorAll("i")];
    P._ph = b;
  }
  setText(P.bcN, `${b}/${n}`);
  paintSegs(P.dots, b, false);
  const t = `bar ${b} of ${n} in the phrase`; if (P.bc.title !== t) P.bc.title = t;
  if (b === 1 && P._ph !== 1 && P._ph != null && !STILL) retick(P.bc);   // this pad's phrase downbeat
  P._ph = b;
  return true;
}
// Queued on the phrase: dashed "phrase · N" pill. Returns true when it shows (the plain badge hides).
function padQph(P, x, L) {
  const el = P.qph || (P.qph = P.el.querySelector(".qph"));
  if (!el) return false;
  const on = x.s === "queued" && !!x.phrase;
  cls(el, "on", on);
  if (!on) return false;
  const bars = x.inBeats != null ? Math.max(1, Math.ceil(+x.inBeats / q(L))) : null;
  setHTML(el, bars != null ? `phrase · <b>${bars}</b>` : "phrase");
  cls(el, "last", bars === 1);
  const t = bars != null ? `Starts on the phrase · ${plural(bars, "bar")}` : "Starts on the phrase"; if (el.title !== t) el.title = t;
  return true;
}

// ─── Ring mirror (§6/§7): only when phrase.rings, Perform, not during the drop countdown or slice mode ───
let ringDown = false;
function rings(L, S, mode) {
  const rig = $(".rig"); if (!rig) return;
  const ph = L && L.phrase, cfg = (S && S.config && S.config.phrase) || {};
  const dev = S && Array.isArray(S.devices) ? S.devices.find(d => d.id === S.device) : null;
  const on = !!(ph && (ph.rings != null ? ph.rings : cfg.rings)) && mode === "perform" && !(dev && dev.ring === false)
    && !rig.classList.contains("dropfx") && !rig.classList.contains("slicemode");
  cls(rig, "phrings", on);
  const pads = rig.querySelectorAll(".pad");
  if (!on) { if (rig._phf) { pads.forEach(p => cls(p, "phf", false)); rig._phf = 0; } ringDown = false; return; }
  const n = lenOf(ph.bars), qq = q(L), bar = Math.max(1, +ph.bar || 1);
  const fill = Math.ceil(16 * (bar - 1 + ((+ph.beat || 1) - 1 + (+ph.frac || 0)) / qq) / n);
  if (rig._phf !== fill || (pads[0] && pads[0]._phf !== fill)) { rig._phf = fill; pads.forEach(p => { p._phf = fill; cls(p, "phf", +p.dataset.i < fill); }); }   // pads rebuilt → repaint
  const down = !!ph.downbeat;
  if (down && !ringDown && !STILL) retick(rig);
  ringDown = down;
}

// BPM of the clock in use: live.link follows the active clock (v0.4 §6); djay's track BPM if Link sends none.
const bpmOf = L => +(L && L.link && L.link.bpm) || +(L && L.djay && L.djay.track && L.djay.track.bpm) || 0;
// --ph-tick-ms = one beat
function tickMs(L) {
  const bpm = bpmOf(L);
  if (bpm > 0) { const ms = Math.round(60000 / bpm); if (PB.bpmMs !== ms) { PB.bpmMs = ms; html.style.setProperty("--ph-tick-ms", ms + "ms"); } }
}

let logged = "";
window.OpenPadPhrase = {
  q, padBc, padQph, retick, secCls, lenOf,
  // after app.js drew the pads (so .dropfx / .slicemode / st-* are current)
  onLive(L, S, mode) {   // each part on its own: one bad field must not stop the others (same error logged once)
    for (const [n, f] of [["tick", () => tickMs(L)], ["strip", () => strip(L, mode)], ["rings", () => rings(L, S, mode)]]) {
      try { f(); } catch (e) { const m = n + ": " + (e && e.message || e); if (logged !== m) { logged = m; console.error("openpad phrase", m); } }
    }
  },
};
})();
