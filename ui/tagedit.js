// OpenPad v0.7 · tag editor sheet in the Library.
// app.js owns WHEN it opens (row click) and gives it a container (.te) + helpers. This file owns what is inside.
// Save → tagSet {path, patch} with ONLY the changed keys. Re-tag → tagAuto {path}. Every user/tag string goes through esc().
(() => {
"use strict";
const TYPES = ["voice line", "sfx", "game sfx", "scratch", "crowd", "hook", "loop", "acapella", "vocal", "stinger"];
const SUG = ["hype", "raffle", "game", "win", "comedy", "karaoke", "toast", "drop", "build", "transition", "intro", "reveal", "award", "trivia", "giveaway", "fun", "lose", "last song"];
const KEYS = ["name", "source", "publisher", "type", "said", "tags", "use"];
const LABEL = { name: "Name", source: "Source", publisher: "Company", type: "Type", said: "Said", tags: "Tags", use: "Use" };
const P = {
  x: '<path d="M18 6 6 18M6 6l12 12"/>',
  spark: '<path d="M12 3v4M12 17v4M3 12h4M17 12h4M6 6l2.5 2.5M15.5 15.5 18 18M6 18l2.5-2.5M15.5 8.5 18 6"/>',
  tag: '<path d="M20.6 13.4 13.4 20.6a2 2 0 0 1-2.8 0L3 13V3h10l7.6 7.6a2 2 0 0 1 0 2.8z"/><circle cx="8" cy="8" r="1.5"/>',
};
const ic = k => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${P[k]}</svg>`;
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const clean = s => String(s ?? "").trim().toLowerCase().replace(/\s+/g, " ").slice(0, 40);
const same = (a, b) => Array.isArray(a) ? JSON.stringify(a) === JSON.stringify(b) : String(a ?? "") === String(b ?? "");

let el = null, ctx = null;
let item = null, orig = null, cur = null, touched = new Set();
let st = "saved";            // saved | dirty | saving | tagging
let ask = null;              // {then: fn} while "Save changes?" shows
let typeMenu = false, typeOther = false, tagWait = null, tagStamp = "", saveWait = null;
const RO_WHY = "Only files in the sounds folder (wav/aif/mp3/flac) can be tagged";

function valsOf(x) {
  const t = (x && x.t) || {};
  return { name: t.name || x.name || "", source: t.source || "", publisher: t.publisher || "", type: t.type || "", said: t.said == null ? "" : String(t.said),
    tags: Array.isArray(t.tags) ? t.tags.map(String) : [], use: Array.isArray(t.use) ? t.use.map(String) : [] };
}
const copy = v => JSON.parse(JSON.stringify(v));
const changed = () => cur && orig ? KEYS.filter(k => !same(cur[k], orig[k])) : [];
const dirty = () => changed().length > 0;
const tOf = () => (item && item.t) || {};
const isAuto = k => { const t = tOf(); return !touched.has(k) && Array.isArray(t.auto) && t.auto.includes(k) && !(Array.isArray(t.user) && t.user.includes(k)) && t.v !== 1; };
const canWrite = () => !!(item && ctx && ctx.canWrite(item));

function mount(container, c) {
  el = container; ctx = c;
  el.addEventListener("click", onClick);
  el.addEventListener("input", onInput);
  el.addEventListener("keydown", onKey);
  el.addEventListener("pointerdown", e => e.stopPropagation());   // never starts a library drag
}

// Opens `x`. Unsaved edits on another sound: asks first (returns false).
function open(x) {
  if (item && x && item.path === x.path) return true;
  if (item && dirty() && st !== "saving") { ask = { then: () => load(x) }; render(); return false; }
  load(x); return true;
}
function load(x) {
  item = x; orig = valsOf(x); cur = copy(orig); touched = new Set(); st = "saved"; ask = null; typeMenu = typeOther = false; clearTimeout(tagWait); clearTimeout(saveWait);
  render();
  if (ctx) ctx.onState();
}
function close(force) {
  if (!item) return true;
  if (!force && dirty() && st !== "saving") { ask = { then: () => close(true) }; render(); return false; }
  item = null; orig = cur = null; ask = null; clearTimeout(tagWait); clearTimeout(saveWait); st = "saved";
  el.hidden = true; el.innerHTML = "";
  if (ctx) ctx.onState();
  return true;
}

function row(k) {
  const ro = !canWrite(), dis = ro ? " readonly" : "", a = isAuto(k), lab = `<label>${LABEL[k]}${a ? `<span class="te-auto" title="Filled by auto-tag">${ic("spark")}</span>` : ""}</label>`;
  let body;
  if (k === "said") {
    const ss = (tOf().status || {}).said, ph = ss === "pending" ? "waiting for the tagger…" : ss === "none" ? "no words (music only)" : "the words they say";
    body = `<textarea class="te-in said" rows="1" data-te="said" spellcheck="false"${dis} placeholder="${esc(ph)}">${esc(cur.said)}</textarea>`;
  } else if (k === "type") {
    body = `<div class="te-chips te-typewrap">${typeOther
      ? `<input class="te-in te-other" data-te-other placeholder="Type, then Enter" value="${esc(cur.type)}" spellcheck="false">`
      : `<button class="tc one" data-te-type title="${ro ? RO_WHY : "Pick a type"}"${ro ? " disabled" : ""}>${esc(cur.type || "pick a type")}</button>`}
      ${typeMenu ? `<div class="devmenu te-types">${TYPES.map(t => `<button class="dm-item sm ${t === cur.type ? "on" : ""}" data-te-pick="${esc(t)}"><b>${esc(t)}</b></button>`).join("")}<button class="dm-item sm" data-te-pick=""><b>Other…</b></button></div>` : ""}</div>`;
  } else if (k === "tags" || k === "use") {
    const sug = k === "use" && !ro ? SUG.filter(u => !cur.use.includes(u)).slice(0, 2) : [];
    body = `<div class="te-chips">${cur[k].map((v, i) => `<span class="tc">${esc(v)}${ro ? "" : `<button class="x" data-te-rm="${k}" data-i="${i}" title="Remove">${ic("x")}</button>`}</span>`).join("")}${sug.map(u => `<button class="tc sug" data-te-sug="${esc(u)}">${esc(u)}</button>`).join("")}${ro ? "" : `<input class="tc-add" data-te-add="${k}" placeholder="${k === "tags" ? "+ add tag" : "+ add"}" spellcheck="false">`}</div>`;
  } else {
    body = `<input class="te-in" data-te="${k}" value="${esc(cur[k])}" spellcheck="false"${dis}>`;
  }
  return `<div class="te-row ${a ? "auto" : ""}" data-row="${k}">${lab}${body}</div>`;
}
function foot() {
  if (ask) return `<span class="te-st dirty">Save changes?</span><button class="btn ghost" data-te-discard>Discard</button><button class="btn primary" data-te-save>Save</button>`;
  const cw = canWrite(), d = dirty();
  const s = st === "saving" ? ["busy", "Saving…"] : st === "tagging" ? ["busy", "Tagging…"] : d ? ["dirty", "Not saved"] : ["", "Saved"];
  return `<button class="btn" data-te-retag ${cw && st !== "tagging" ? "" : "disabled"} title="${cw ? "Ask the tagger to tag it again. Your own fields stay." : "Can't write tags to this file"}">${ic("spark")}Re-tag</button>
    <span class="te-st ${s[0]}">${s[1]}</span><button class="btn primary" data-te-save ${d && cw && st !== "saving" ? "" : "disabled"}>Save</button>`;
}
function render() {
  if (!el) return;
  if (!item) { el.hidden = true; return; }
  const f = document.activeElement && el.contains(document.activeElement) ? document.activeElement : null;
  const fk = f ? (f.dataset.te || (f.dataset.teAdd ? "add:" + f.dataset.teAdd : f.dataset.teOther != null ? "other" : null)) : null;
  const scroll = el.querySelector(".te-body") ? el.querySelector(".te-body").scrollTop : 0;
  const folder = item.folder ? item.folder + " / " : "";
  el.hidden = false;
  el.innerHTML = `
    <div class="te-head"><div class="te-ttl"><span class="eyebrow">${ic("tag")}Tags</span><h3>${esc(cur.name || item.name)}</h3>
      <span class="te-file" title="${esc(item.path)}">${esc(folder + (item.file || ""))}</span>
      <div class="te-legend"><span><i class="d"></i>${ic("spark")} auto (the tagger)</span><span><i></i>yours</span></div></div>
      <button class="te-x" data-te-x title="Close (Esc)">${ic("x")}</button></div>
    <div class="te-body">${canWrite() ? "" : `<div class="te-ro">${RO_WHY}</div>`}${KEYS.map(row).join("")}</div>
    <div class="te-foot">${foot()}</div>`;
  el.querySelector(".te-body").scrollTop = scroll;
  if (fk) {
    const g = fk === "other" ? el.querySelector("[data-te-other]") : fk.startsWith("add:") ? el.querySelector(`[data-te-add="${fk.slice(4)}"]`) : el.querySelector(`[data-te="${fk}"]`);
    if (g) { g.focus(); if (g.setSelectionRange && g.value != null) { const n = g.value.length; g.setSelectionRange(n, n); } }
  }
  if (typeOther) { const o = el.querySelector("[data-te-other]"); if (o && !fk) o.focus(); }
  grow(el.querySelector("textarea.said"));
}
function renderFoot() { const ft = el && el.querySelector(".te-foot"); if (ft) ft.innerHTML = foot(); }
function grow(ta) { if (!ta) return; ta.style.height = "28px"; ta.style.height = Math.min(Math.max(28, ta.scrollHeight + 2), 64) + "px"; }

function touch(k) {
  touched.add(k); if (st === "saved") st = "dirty";
  const r = el.querySelector(`[data-row="${k}"]`);
  if (r && r.classList.contains("auto")) { r.classList.remove("auto"); const s = r.querySelector(".te-auto"); if (s) s.remove(); }
}
function addChip(k, raw) {
  const vals = String(raw).split(",").map(clean).filter(Boolean);
  let n = 0;
  for (const v of vals) { if (cur[k].includes(v) || (k === "tags" && cur[k].length >= 24)) continue; cur[k].push(v); n++; }
  if (n) { touch(k); render(); }
  return n;
}
function save(then) {
  const keys = changed(); if (!keys.length) { if (then) then(); return; }
  if (!canWrite()) { ask = null; ctx.toast(RO_WHY, 3000); renderFoot(); return; }   // never drop edits silently
  if (keys.includes("name") && !cur.name.trim()) { ask = null; ctx.toast("The name can't be empty", 2500); renderFoot(); return; }
  const patch = {}; for (const k of keys) patch[k] = Array.isArray(cur[k]) ? cur[k].slice() : cur[k].trim();
  st = "saving"; ask = null;
  ctx.post({ cmd: "tagSet", path: item.path, patch });
  clearTimeout(saveWait);
  const p = item.path;
  saveWait = setTimeout(() => { if (item && item.path === p && st === "saving") { st = "dirty"; ctx.toast("Couldn't save the tags", 3000); renderFoot(); } }, api.saveMs);
  if (then) then(); else renderFoot();
}

function onClick(e) {
  const t = e.target;
  if (t.closest("[data-te-x]")) { close(false); return; }
  if (t.closest("[data-te-discard]")) { const a = ask; ask = null; cur = copy(orig); touched = new Set(); st = "saved"; if (a) a.then(); else render(); return; }
  if (t.closest("[data-te-save]")) { const b = t.closest("[data-te-save]"); if (b.disabled) return; const a = ask; save(a ? a.then : null); return; }
  if (t.closest("[data-te-retag]")) {
    if (!canWrite() || st === "tagging") return;
    ctx.post({ cmd: "tagAuto", path: item.path }); st = "tagging"; tagStamp = JSON.stringify(item.t || null); renderFoot();
    clearTimeout(tagWait); tagWait = setTimeout(() => { if (st === "tagging") { st = dirty() ? "dirty" : "saved"; ctx.toast("The tagger didn't answer · try again later", 3000); renderFoot(); } }, 120000);
    return;
  }
  if (t.closest("[data-te-type]")) { if (!canWrite()) return; typeMenu = !typeMenu; render(); return; }
  const pk = t.closest("[data-te-pick]");
  if (pk) { typeMenu = false; const v = pk.dataset.tePick; if (v) { typeOther = false; if (cur.type !== v) { cur.type = v; touch("type"); } } else typeOther = true; render(); return; }
  const rm = t.closest("[data-te-rm]");
  if (rm) { const k = rm.dataset.teRm; cur[k].splice(+rm.dataset.i, 1); touch(k); render(); return; }
  const sg = t.closest("[data-te-sug]");
  if (sg) { addChip("use", sg.dataset.teSug); return; }
  const chips = t.closest(".te-chips");
  if (chips && !t.closest("button")) { const a = chips.querySelector(".tc-add"); if (a) a.focus(); }
}
function onInput(e) {
  const f = e.target, k = f.dataset.te;
  if (k) { cur[k] = f.value; touch(k); if (k === "said") grow(f); if (k === "name") { const h = el.querySelector(".te-head h3"); if (h) h.textContent = f.value || item.name; } renderFoot(); return; }
  if (f.dataset.teAdd && f.value.includes(",")) { const k2 = f.dataset.teAdd, v = f.value; f.value = ""; addChip(k2, v); }
}
function onKey(e) {
  const f = e.target;
  e.stopPropagation();   // the app's own keys (Tab = Perform, Esc) never fire from inside the editor
  if (e.key === "Escape") {
    e.preventDefault();
    if (typeMenu || typeOther) { typeMenu = typeOther = false; render(); return; }
    if (ask) { ask = null; renderFoot(); return; }
    if (f.matches("input, textarea")) f.blur(); else close(false);
    return;
  }
  if (f.dataset.teOther != null && e.key === "Enter") { e.preventDefault(); const v = f.value.trim().toLowerCase().slice(0, 40); typeOther = false; if (v && v !== cur.type) { cur.type = v; touch("type"); } render(); return; }
  if (f.dataset.teAdd) {
    const k = f.dataset.teAdd;
    if (e.key === "Enter") { e.preventDefault(); const v = f.value; f.value = ""; addChip(k, v); }
    else if (e.key === "Backspace" && !f.value && cur[k].length) { e.preventDefault(); cur[k].pop(); touch(k); render(); }
    return;
  }
  if (e.key === "Enter" && f.matches("input.te-in, textarea.said") && !e.shiftKey) { e.preventDefault(); if (dirty()) save(); }
  if ((e.key === "s" || e.key === "S") && (e.metaKey || e.ctrlKey)) { e.preventDefault(); if (dirty()) save(); }
}

// Fresh library item for the open path (or null when it left the library).
function onItem(x) {
  if (!item) return;
  if (!x) { const had = dirty(); close(true); if (had) ctx.toast("That sound is gone · edits not saved", 3000); return; }
  const was = JSON.stringify(item.t || null);
  item = x;
  const nv = valsOf(x);
  for (const k of KEYS) if (!touched.has(k)) { orig[k] = copy(nv[k]); cur[k] = copy(nv[k]); }
  const ai = ((x.t || {}).status || {}).ai;   // done when the tags changed AND the file is no longer waiting on the tagger
  if (st === "tagging" && JSON.stringify(x.t || null) !== tagStamp && ai !== "pending") { clearTimeout(tagWait); st = dirty() ? "dirty" : "saved"; if (ai === "failed") ctx.toast("The tagger couldn't tag it · try again later", 3000); }
  if (st === "saved") touched = new Set();
  if (was !== JSON.stringify(x.t || null) || st !== "saving") {
    const typingHere = document.activeElement && el.contains(document.activeElement) && document.activeElement.matches("input, textarea");
    if (typingHere) renderFoot(); else render();
  }
}
// {kind:"tagged", path, ok, error?}
function onEvent(ev) {
  if (!ev || ev.kind !== "tagged") return false;
  if (!item || ev.path !== item.path) { if (ev.ok === false) ctx.toast("Couldn't save the tags · " + String(ev.error || "unknown error").slice(0, 80), 4000); return true; }
  clearTimeout(saveWait);
  if (ev.ok === false) { st = "dirty"; ctx.toast("Couldn't save the tags · " + String(ev.error || "unknown error").slice(0, 80), 4000); renderFoot(); return true; }
  for (const k of changed()) orig[k] = copy(cur[k]);   // touched stays until the library push carries t.user (rows stay solid)
  st = dirty() ? "dirty" : "saved";
  render();
  return true;
}

const api = window.OpenPadTagEdit = { mount, open, close, onItem, onEvent, saveMs: 15000,
  get path() { return item ? item.path : null; }, get isOpen() { return !!item; }, get dirty() { return !!item && dirty(); }, get asking() { return !!ask; } };
})();
