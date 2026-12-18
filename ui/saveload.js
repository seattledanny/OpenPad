// OpenPad v0.8 · Save / Load popover + Export dialog (piece E, design mockups 1a, 1b, 2).
// Mounts itself: a "Save / Load" button in the header (after the Controller picker) with the popover under it.
// Hooks itself up: wraps window.openpad.update / .event (the original runs first). Contract: vault
// Projects/Midi Fighter 3D/CONTRACT-v0.8-saveload.md. Every string from the engine is escaped (names come from strangers' files).
(() => {
"use strict";
if (window.OpenPadSaveLoad) return;

const LED = ["off","red","orange","amber","gold","lime","green","cyan","blue","purple","pink","white"];
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const led = c => `var(--led-${LED.includes(c) ? c : "off"})`;
const svg = (d, cls = "") => `<svg${cls ? ` class="${cls}"` : ""} viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
const IC = {
  folder: '<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>',
  chev: '<path d="m6 9 6 6 6-6"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  sliders: '<path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"/>',
  import: '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5"/><path d="M12 15V3"/>',
  export: '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m17 8-5-5-5 5"/><path d="M12 3v12"/>',
  people: '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>',
  plug: '<path d="M12 22v-5"/><path d="M9 8V2"/><path d="M15 8V2"/><path d="M18 8v5a4 4 0 0 1-4 4h-4a4 4 0 0 1-4-4V8Z"/>',
  warn: '<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3"/><path d="M12 9v4"/><path d="M12 17h.01"/>',
  grid: '<rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18M3 15h18M9 3v18M15 3v18"/>',
  minus: '<circle cx="12" cy="12" r="10"/><path d="M8 12h8"/>',
  info: '<circle cx="12" cy="12" r="10"/><path d="M12 16v-4"/><path d="M12 8h.01"/>',
  chip: '<rect x="4" y="4" width="16" height="16" rx="2"/><circle cx="9" cy="9" r="1.5"/><circle cx="15" cy="9" r="1.5"/><circle cx="9" cy="15" r="1.5"/><circle cx="15" cy="15" r="1.5"/>',
};
const WORD = { layout: "layout", mapping: "mapping", device: "device" };
const EXPLAIN = {
  device: "Device = how a controller's pads, buttons and lights talk to OpenPad.",
  mapping: "Mapping = what the side buttons and knobs do.",
  layout: "Layout = sounds on pads, colors, banks and pad settings.",
};
const plural = (n, w) => `${n} ${w}${n === 1 ? "" : "s"}`;

// ─── Bridge ───
function post(msg) {
  const o = window.openpad, A = window.OpenPadApp;
  if (o && typeof o.post === "function") return o.post(msg);
  if (A && typeof A.post === "function") return A.post(msg);
  try { window.webkit.messageHandlers.openpad.postMessage(msg); } catch (e) { console.error("saveload: could not send", msg && msg.cmd, e); }
}
function toast(t, ms) { const A = window.OpenPadApp; if (A && A.toast) A.toast(t, ms); }

// ─── State ───
let S = null;
let tab = "layout";                 // popover tab: "layout" | "mapping"
let isOpenPop = false;
const lists = { layout: null, mapping: null, device: null };
let edit = null;                    // { kind: "rename", what, id, value } | { kind: "saveas", what, value }
let armed = null, armT = 0;         // "del:<id>" / "load:<id>" waiting for the second click
let X = null;                       // export dialog state
let wrap = null, btn = null, pop = null, xroot = null, lastFocus = null;

const store = what => (S && S.store && S.store[what]) || {};
const devId = () => (S && S.device) || null;
const devName = id => { const d = ((S && S.devices) || []).find(x => x.id === (id || devId())); return d ? (d.profileName || d.name || d.id) : ""; };
const items = what => Array.isArray(lists[what]) ? lists[what] : [];

// ─── Dates: "today 2:14 PM", "yesterday", "Dec 9", "Dec 9, 2025" ───
function toDate(v) {
  if (v == null || v === "") return null;
  if (typeof v === "number") return new Date(v < 1e12 ? v * 1000 : v);
  const d = new Date(v); return isNaN(d) ? null : d;
}
function when(it, withTime) {
  const d = toDate(it.modified != null ? it.modified : it.created); if (!d) return "";
  const now = new Date(), day = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const t = d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
  if (d >= day) return withTime ? `today ${t}` : "today";
  if (d >= new Date(day - 864e5)) return "yesterday";
  const md = d.toLocaleDateString("en-US", { month: "short", day: "numeric" });
  return d.getFullYear() === now.getFullYear() ? md : `${md}, ${d.getFullYear()}`;
}
const sortNewest = a => a.slice().sort((x, y) => (toDate(y.modified || y.created) || 0) - (toDate(x.modified || x.created) || 0));
function fmtBytes(b) {
  b = +b || 0;
  if (b >= 1e9) return `${(b / 1e9).toFixed(1)} GB`;
  if (b >= 1e6) return `${Math.round(b / 1e6)} MB`;
  return `${Math.max(1, Math.round(b / 1e3))} KB`;
}

// ─── Mount ───
function mount() {
  if (wrap && document.body.contains(wrap)) return true;
  const top = document.querySelector("header.top"); if (!top) return false;
  wrap = top.querySelector(".sl-wrap");
  if (!wrap) {
    wrap = document.createElement("div"); wrap.className = "sl-wrap";
    const dp = top.querySelector(".devpick");
    let after = dp && dp.nextElementSibling && dp.nextElementSibling.classList.contains("sep") ? dp.nextElementSibling : dp;
    const sep = document.createElement("span"); sep.className = "sep";
    if (after) { after.after(wrap); wrap.after(sep); } else top.appendChild(wrap);
  }
  btn = wrap.querySelector("[data-saveload-btn]");
  if (!btn) { btn = document.createElement("button"); btn.setAttribute("data-saveload-btn", ""); wrap.prepend(btn); }
  btn.classList.add("sv-btn"); btn.type = "button";
  btn.setAttribute("aria-haspopup", "dialog"); btn.setAttribute("aria-expanded", "false");
  pop = wrap.querySelector(".sl-pop");
  if (!pop) { pop = document.createElement("div"); pop.className = "sl-pop"; wrap.appendChild(pop); }
  pop.hidden = true; pop.setAttribute("role", "dialog"); pop.setAttribute("aria-label", "Save and load");
  btn.addEventListener("click", () => isOpenPop ? close() : open());
  pop.addEventListener("click", onPopClick);
  pop.addEventListener("keydown", onPopKey);
  renderBtn();
  return true;
}

// ─── Header button ───
function renderBtn() {
  if (!btn) return;
  const L = store("layout"), M = store("mapping");
  const it = isOpenPop ? store(tab) : L;
  const dirty = isOpenPop ? !!it.dirty : !!(L.dirty || M.dirty);
  const title = dirty ? (L.dirty && M.dirty ? "layout and mapping have unsaved changes" : (isOpenPop ? tab : L.dirty ? "layout" : "mapping") + " has unsaved changes") : "";
  const h = `${svg(IC.folder)}<span class="lbl">Save / Load</span>${it.name ? `<span class="cur">${esc(it.name)}</span>` : ""}${dirty ? `<span class="dirty" title="${esc(title)}"></span>` : ""}${svg(IC.chev, "chev")}`;
  const changed = btn._h !== h;
  if (changed) { btn._h = h; btn.innerHTML = h; }
  btn.classList.toggle("on", isOpenPop);
  btn.setAttribute("aria-expanded", String(isOpenPop));
  btn.setAttribute("aria-label", `Save / Load${it.name ? ` · ${it.name}` : ""}${dirty ? " · unsaved changes" : ""}`);
  if (changed) fit();
}
// A crowded header (two controllers, small window): drop the words "Save / Load", keep the icon + name.
function fit() {
  const top = wrap && wrap.closest("header.top"); if (!top) return;
  wrap.classList.remove("tight");
  const over = () => [...top.children].some(c => c.getBoundingClientRect().right > top.clientWidth + 1) || top.scrollWidth > top.clientWidth + 1;
  if (over()) wrap.classList.add("tight");
}
window.addEventListener("resize", () => { clearTimeout(fit.h); fit.h = setTimeout(fit, 80); });

// ─── Popover ───
function rowMetaLayout(it) {
  const other = it.device && devId() && it.device !== devId();
  const bits = [esc(it.deviceName || devName(it.device) || "")];
  if (it.banks != null) bits.push(esc(plural(+it.banks, "bank")));
  if (it.pads != null) bits.push(other ? `fits: ${esc(it.pads)} pads` : esc(plural(+it.pads, "pad")));
  return bits.filter(Boolean).join("<i>·</i>");
}
function rowMetaMapping(it, other) {
  const bits = [];
  if (other) bits.push(esc(it.deviceName || devName(it.device) || it.device || ""));
  String(it.summary || "").split(" · ").forEach(s => { if (s.trim()) bits.push(esc(s.trim())); });
  return bits.filter(Boolean).join("<i>·</i>");
}
function swatch(it) {
  const c = (Array.isArray(it.colors) ? it.colors : []).slice(0, 4);
  while (c.length < 4) c.push("off");
  return `<span class="sw" aria-hidden="true">${c.map(x => `<i style="--c:${led(x)}"></i>`).join("")}</span>`;
}
function acts(what, it, builtIn) {
  const id = it.id, dirty = !!store(what).dirty;
  const ld = armed === "load:" + id;
  let h = `<button type="button" class="go${ld ? " armed" : ""}" data-sl="load" data-id="${esc(id)}" data-dev="${esc(it.device || "")}"${dirty && !ld ? ` title="Your ${what} has unsaved changes"` : ""}>${ld ? "Lose changes? Load" : "Load"}</button>`;
  if (!builtIn) {
    const del = armed === "del:" + id;
    h += `<button type="button" data-sl="rename" data-id="${esc(id)}">Rename</button>`
       + `<button type="button" data-sl="export" data-id="${esc(id)}">Export</button>`
       + `<button type="button" class="del${del ? " armed" : ""}" data-sl="delete" data-id="${esc(id)}">${del ? "Delete? click again" : "Delete"}</button>`;
  }
  return `<div class="acts">${h}</div>`;
}
function renameRow(lead, e) {
  return `<div class="sl-row editing">${lead}<div class="ren"><input data-sl-ren value="${esc(e.value)}" aria-label="New name" maxlength="80" spellcheck="false"><span class="kb">↵ save</span><span class="kb">esc</span></div></div>`;
}
function row(what, it, opts = {}) {
  const loaded = store(what).id != null && store(what).id === it.id;
  const lead = what === "layout" ? swatch(it) : `<span class="sw dev" aria-hidden="true">${svg(IC.sliders)}</span>`;
  if (edit && edit.kind === "rename" && edit.what === what && edit.id === it.id) return renameRow(lead, edit);
  const lm = store("mapping").lastMapping, auto = what === "mapping" && (lm != null ? lm === it.id : loaded && store("mapping").autoload);
  const chips = (auto ? ` <span class="bdg auto sm">loads on plug-in</span>` : "")
    + (it.verified === false ? ` <span class="bdg untested sm">Untested</span>` : "");
  const meta = what === "layout" ? rowMetaLayout(it) : (opts.meta != null ? opts.meta : rowMetaMapping(it, opts.other));
  const wh = opts.when != null ? opts.when : when(it, what === "layout");
  return `<div class="sl-row${loaded ? " cur" : ""}" tabindex="0" data-row="${esc(it.id)}" aria-label="${esc(it.name)}${loaded ? " (loaded)" : ""}">${lead}
    <div class="t"><b><span class="nm">${esc(it.name)}</span>${chips}</b><span>${meta}</span></div>
    <span class="when">${esc(wh)}</span>${loaded ? svg(IC.check, "chk") : ""}${acts(what, it, opts.builtIn)}</div>`;
}
function nowCard() {
  const what = tab, st = store(what), saveas = edit && edit.kind === "saveas" && edit.what === what;
  const eyebrow = what === "layout" ? "Loaded layout" : `Loaded mapping${devName() ? " · " + esc(devName()) : ""}`;
  if (saveas) {
    return `<div class="sl-now"><div class="t"><span class="eyebrow">Save ${WORD[what]} as</span>
      <div class="ren"><input data-sl-saveas value="${esc(edit.value)}" aria-label="Name for the new ${WORD[what]}" maxlength="80" spellcheck="false" placeholder="Name"><span class="kb">↵ save</span><span class="kb">esc</span></div></div></div>`;
  }
  let line;
  if (st.dirty) line = `<em>● changed since last save${what === "layout" && +st.changedPads > 0 ? ` (${esc(plural(+st.changedPads, "pad"))})` : ""}</em>`;
  else {
    const it = items(what).find(x => x.id === st.id);
    const extra = it ? (what === "layout" ? [it.banks != null && plural(+it.banks, "bank"), it.pads != null && plural(+it.pads, "pad")].filter(Boolean).join(" · ") : String(it.summary || "")) : "";
    line = `<em class="clean">${st.id === "__default" ? "as the device file ships" : st.id ? "saved" + (extra ? " · " + esc(extra) : "") : "not saved yet"}</em>`;
  }
  const name = st.name || (what === "layout" ? "Not saved yet" : "Default");
  const canSave = !!(st.id && st.id !== "__default" && st.dirty);
  // Nothing saved behind it (never saved, or its file was deleted): Save as… is the one action, in lime (look pass).
  if (!st.id || st.id === "__default" || (lists[what] != null && !items(what).some(x => x.id === st.id))) {
    const gone = st.id && st.id !== "__default";
    if (gone) line = `<em>● deleted from your list</em>`;
    return `<div class="sl-now"><div class="t"><span class="eyebrow">${eyebrow}</span><strong>${esc(name)}</strong>${line}</div>
    <button type="button" class="wz-btn primary" data-sl="saveas">Save as…</button></div>`;
  }
  return `<div class="sl-now"><div class="t"><span class="eyebrow">${eyebrow}</span><strong>${esc(name)}</strong>${line}</div>
    <button type="button" class="wz-btn" data-sl="saveas">Save as…</button>
    <button type="button" class="wz-btn primary" data-sl="save"${canSave ? "" : " disabled"}>Save<kbd>⌘S</kbd></button></div>`;
}
function listHTML() {
  if (tab === "layout") {
    const L = sortNewest(items("layout"));
    const body = lists.layout == null ? `<div class="sl-empty">Loading…</div>` : L.length ? L.map(it => row("layout", it)).join("") : `<div class="sl-empty">No saved layouts yet. Save as… keeps what's on the pads now.</div>`;
    return `<div class="sl-list"><span class="eyebrow">Your layouts · newest first</span>${body}</div>`;
  }
  const M = sortNewest(items("mapping")), here = devId();
  const mine = M.filter(it => !it.device || it.device === here), other = M.filter(it => it.device && it.device !== here);
  const def = { id: "__default", name: "Default", device: here };
  let h = `<span class="eyebrow">For ${esc(devName() || "this controller")}</span>`;
  h += mine.map(it => row("mapping", it)).join("");
  h += row("mapping", def, { builtIn: true, meta: "as the device file ships", when: "built in" });
  if (other.length) h += `<span class="eyebrow sl-gap">Other controllers</span>` + other.map(it => row("mapping", it, { other: true })).join("");
  return `<div class="sl-list">${h}</div><div class="sl-tip">${svg(IC.plug)}Plug in a controller and its last mapping loads by itself.</div>`;
}
function renderPop() {
  if (!pop || !isOpenPop) return;
  const n = w => lists[w] == null ? "" : items(w).length;
  const tabBtn = (w, label, sub) => `<button type="button" class="sl-tab${tab === w ? " on" : ""}" role="tab" aria-selected="${tab === w}" data-sl-tab="${w}"><b>${label} <span class="n">${n(w)}</span></b><span>${sub}</span></button>`;
  const h = `<div class="sl-tabs" role="tablist">${tabBtn("layout", "Layouts", "sounds on pads, colors, banks")}${tabBtn("mapping", "Mappings", "what side buttons + knobs do")}</div>
    ${nowCard()}${listHTML()}
    <div class="sl-foot"><button type="button" class="wz-btn" data-sl="import">${svg(IC.import)}Import…</button><button type="button" class="wz-btn" data-sl="exportdlg">${svg(IC.export)}Export…</button><button type="button" class="wz-btn" data-sl="browse">${svg(IC.people)}Browse community</button><span class="where">drop a .openpad file anywhere</span></div>`;
  if (pop._h === h) return;
  const keep = document.activeElement && pop.contains(document.activeElement) ? focusKey(document.activeElement) : null;
  const ol = pop.querySelector(".sl-list"), top = ol ? ol.scrollTop : 0;
  pop._h = h; pop.innerHTML = h;
  const nl = pop.querySelector(".sl-list"); if (nl && top) nl.scrollTop = top;
  const inp = pop.querySelector("[data-sl-ren], [data-sl-saveas]");
  if (inp && edit && !edit.focused) { edit.focused = true; inp.focus(); inp.select(); }
  else if (keep) { const el = pop.querySelector(keep); if (el) el.focus(); }
}
function focusKey(el) {
  if (el.matches("[data-sl-tab]")) return `[data-sl-tab="${el.dataset.slTab}"]`;
  if (el.matches("[data-sl][data-id]")) return `[data-sl="${el.dataset.sl}"][data-id="${CSS.escape(el.dataset.id)}"]`;
  if (el.matches("[data-sl]")) return `[data-sl="${el.dataset.sl}"]`;
  if (el.matches("[data-row]")) return `[data-row="${CSS.escape(el.dataset.row)}"]`;
  return null;
}

function disarm() { armed = null; clearTimeout(armT); }
function arm(key) { armed = key; clearTimeout(armT); armT = setTimeout(() => { armed = null; renderPop(); }, 3000); }
function refresh(what) { post({ cmd: "storeList", what }); }

function onPopClick(e) {
  const t = e.target.closest("[data-sl-tab], [data-sl]"); if (!t) return;
  if (t.dataset.slTab) { if (tab !== t.dataset.slTab) { tab = t.dataset.slTab; edit = null; disarm(); renderPop(); renderBtn(); } return; }
  const a = t.dataset.sl, id = t.dataset.id, what = tab;
  const it = id ? items(what).find(x => x.id === id) || (id === "__default" ? { id, name: "Default" } : null) : null;
  if (a !== "delete" && a !== "load") disarm();
  if (a === "save") { doSave(what); return; }
  if (a === "saveas") { startSaveAs(what); return; }
  if (a === "load" && it) {
    const st = store(what);
    if (st.dirty && armed !== "load:" + id) { arm("load:" + id); renderPop(); return; }
    disarm();
    const msg = { cmd: "storeLoad", what, id };
    if (what === "mapping" && t.dataset.dev) msg.device = t.dataset.dev;
    post(msg); close(); return;
  }
  if (a === "rename" && it) { edit = { kind: "rename", what, id, value: it.name || "" }; renderPop(); return; }
  if (a === "export" && it) { openExport(what, id); return; }
  if (a === "delete" && it) {
    if (armed !== "del:" + id) { arm("del:" + id); renderPop(); const b = pop.querySelector(`[data-sl="delete"][data-id="${CSS.escape(id)}"]`); if (b) b.focus(); return; }
    disarm(); post({ cmd: "storeDelete", what, id }); return;
  }
  if (a === "import") { close(); post({ cmd: "importPick" }); return; }
  if (a === "exportdlg") { const st = store(what); openExport(what, st.id && st.id !== "__default" ? st.id : null); return; }
  if (a === "browse") { close(); if (window.OpenPadShare && window.OpenPadShare.open) window.OpenPadShare.open("browse"); else toast("Community browser isn't ready yet"); }
}
function onPopKey(e) {
  const inp = e.target;
  if (inp.matches && inp.matches("[data-sl-ren], [data-sl-saveas]")) {
    if (e.key === "Enter" && !e.isComposing) { e.preventDefault(); commitEdit(inp.value); }
    else if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); cancelEdit(); }
    return;
  }
  if (e.key === "Enter" && inp.matches && inp.matches("[data-row]")) {   // Enter on a focused row = Load
    const b = inp.querySelector('[data-sl="load"]'); if (b) { e.preventDefault(); b.click(); }
  }
}
function startSaveAs(what) {
  const st = store(what);
  edit = { kind: "saveas", what, value: st.name && st.id !== "__default" ? `${st.name} 2` : "" };
  renderPop();
}
function commitEdit(v) {
  const e = edit; if (!e) return;
  v = String(v || "").trim().replace(/\s+/g, " ").slice(0, 80);
  if (!v) { toast("Type a name first"); return; }
  if (e.kind === "rename") { if (v !== (items(e.what).find(x => x.id === e.id) || {}).name) post({ cmd: "storeRename", what: e.what, id: e.id, name: v }); }
  else { const m = { cmd: "storeSave", what: e.what, name: v }; if (e.what === "mapping" && devId()) m.device = devId(); post(m); }
  edit = null; renderPop(); renderBtn();
  const b = pop && pop.querySelector(e.kind === "rename" ? `[data-row="${CSS.escape(e.id)}"]` : '[data-sl="saveas"]'); if (b) b.focus();
}
function cancelEdit() {
  const e = edit; edit = null; renderPop();
  const b = pop && pop.querySelector(e && e.kind === "rename" ? `[data-row="${CSS.escape(e.id)}"]` : '[data-sl="saveas"]'); if (b) b.focus();
}
function doSave(what) {
  const st = store(what);
  if (!st.id || st.id === "__default") { open(what); startSaveAs(what); return; }
  const m = { cmd: "storeSave", what, id: st.id, name: st.name || "" };
  if (what === "mapping" && devId()) m.device = devId();
  post(m);
}

// ─── Open / close ───
function open(which) {
  if (!mount()) return;
  if (which === "layout" || which === "mapping") tab = which;
  if (!isOpenPop) { isOpenPop = true; edit = null; disarm(); pop.hidden = false; refresh("layout"); refresh("mapping"); }
  renderPop(); renderBtn();
}
function close() {
  if (!isOpenPop) return;
  isOpenPop = false; edit = null; disarm();
  if (pop) { pop.hidden = true; pop.innerHTML = ""; pop._h = ""; }
  renderBtn();
}
function save() {
  const st = store("layout");
  if (st.id && st.id !== "__default") { post({ cmd: "storeSave", what: "layout", id: st.id, name: st.name || "" }); return; }
  close(); open("layout"); startSaveAs("layout");
}

// ─── Export dialog (mockup 2) ───
function exportChoices(what) {
  const st = store(what), out = [];
  if (what === "device") {
    ((S && S.devices) || []).forEach(d => out.push({ id: d.id, name: d.profileName || d.name || d.id, tag: d.id === devId() ? "showing" : d.verified === false ? "untested" : "" }));
    return out;
  }
  if (st.id && st.id !== "__default") out.push({ id: st.id, name: st.name || "", tag: st.dirty ? "loaded · with changes" : "loaded" });
  else out.push({ id: null, name: st.id === "__default" ? "Default" : "What's on the pads now", tag: "loaded · not saved" });
  sortNewest(items(what)).forEach(it => { if (it.id !== st.id) out.push({ id: it.id, name: it.name, tag: "" }); });
  return out;
}
function openExport(what, id) {
  close();
  let author = ""; try { author = localStorage.getItem("openpad.author") || ""; } catch (_) {}
  X = { what: what || "layout", id: id === undefined ? null : id, name: "", nameEdited: false, author, note: "", sounds: false, info: null, busy: false };
  if (X.what === "device" && X.id == null) X.id = devId();
  X.name = X.id == null && X.what !== "device" ? (store(X.what).name || "") : (exportChoices(X.what).find(c => c.id === X.id) || {}).name || "";
  lastFocus = document.activeElement;
  if (!xroot || !document.body.contains(xroot)) {
    xroot = document.createElement("div");
    xroot.className = "wz sl-x"; xroot.setAttribute("role", "dialog"); xroot.setAttribute("aria-modal", "true"); xroot.setAttribute("aria-labelledby", "sl-x-title");
    xroot.addEventListener("click", onXClick); xroot.addEventListener("input", onXInput); xroot.addEventListener("change", onXInput);
    xroot.addEventListener("mousedown", e => { xroot._down = e.target; if (e.target === xroot) e.preventDefault(); });
    document.body.appendChild(xroot);
  }
  if (X.what !== "device" && !lists[X.what]) refresh(X.what);
  renderX(true); askInfo();
  const n = xroot.querySelector("[data-x=name]"); if (n) { n.focus(); n.select(); }
}
function closeExport() {
  if (!xroot) return;
  xroot.remove(); xroot = null; X = null;
  if (lastFocus && document.body.contains(lastFocus)) try { lastFocus.focus(); } catch (_) {}
}
function askInfo() { if (X) post({ cmd: "exportInfo", what: X.what, id: X.id }); }
function sideHTML() {
  const i = X.info, what = X.what;
  if (i && i.missing) return `<span class="wz-eyebrow">What goes in the file</span><div class="fcard"><div class="hd"><span class="ic">${svg(IC.warn)}</span><div class="t"><b>Can't find this one</b><span>it may have been deleted · pick another</span></div></div></div>`;
  if (!i) return `<span class="wz-eyebrow">What goes in the file</span><div class="fcard"><div class="hd"><span class="ic">${svg(IC.grid)}</span><div class="t"><b>Working it out…</b><span>&nbsp;</span></div></div></div>`;
  const banks = +i.banks || 0, pads = +i.pads || 0, sounds = +i.sounds || 0, audio = +i.audioBytes || 0;
  const guess = i.bytes != null ? +i.bytes : 2000 + pads * 450 + sounds * 220;   // no "bytes" in the contract yet: a rough guess
  const withAudio = what === "layout" && X.sounds;
  const size = `about ${fmtBytes(guess + (withAudio ? audio : 0))} · ${withAudio ? "with audio" : "no audio"}`;
  const li = (ok, b, em) => `<li${ok ? "" : ' class="no"'}>${svg(ok ? IC.check : IC.minus)}<span>${b}<em>${em}</em></span></li>`;
  let rows = "", ft = "";
  const dev = esc(i.device || devName());
  if (what === "layout") {
    rows = li(true, `Layout: ${esc(plural(banks, "bank"))}, ${esc(plural(pads, "pad"))}`, "names, colors, bank names")
      + li(true, "Pad settings", "start on, stop on, loop bars, volume, edits")
      + li(true, `Sound names + tags for ${esc(plural(sounds, "sound"))}`, "used to find matches on import")
      + li(withAudio, "Audio files", withAudio ? `on · adds about ${esc(fmtBytes(audio))}` : `off · would add about ${esc(fmtBytes(audio))}`);
    ft = `Made on ${dev}. Opens on any controller with ${esc(+i.padsPerBank || 16)} pads per bank.`;
  } else if (what === "mapping") {
    rows = li(true, `Mapping for ${dev}`, "what each side button and knob does")
      + li(true, `${esc(plural(+(i.sides ?? i.buttons) || 0, "side button"))}${+i.knobs ? `, ${esc(plural(+i.knobs, "knob"))}` : ""}`, "DJ app actions, bank moves, stop all")
      + li(false, "Sounds and pads", "not in a mapping · that's a layout");
    ft = `Made on ${dev}. Loads on a ${dev}.`;
  } else {
    rows = li(true, `Device file: ${dev}`, "pads, banks, notes, lights")
      + li(true, `${esc(plural(banks, "bank"))} × ${esc(+i.padsPerBank || pads || 16)} pads${+i.sides ? `, ${esc(plural(+i.sides, "side button"))}` : ""}${+i.knobs ? `, ${esc(plural(+i.knobs, "knob"))}` : ""}`, "how the controller is laid out")
      + li(false, "Your sounds and settings", "not in a device file");
    ft = "Others get it marked untested until it works on their controller.";
  }
  return `<span class="wz-eyebrow">What goes in the file</span>
    <div class="fcard"><div class="hd"><span class="ic">${svg(what === "layout" ? IC.grid : what === "mapping" ? IC.sliders : IC.chip)}</span><div class="t"><b>${esc(i.fileName || "file.openpad")}</b><span>${esc(size)}</span></div></div>
      <ul>${rows}</ul><div class="ft">${svg(IC.info)}<span>${ft}</span></div></div>`;
}
function renderX(first) {
  if (!xroot || !X) return;
  const what = X.what, ch = exportChoices(what), cur = ch.find(c => c.id === X.id) || ch[0] || { id: null, name: "", tag: "" };
  const seg = ["device", "mapping", "layout"].map(w => `<button type="button" role="radio" aria-checked="${w === what}" class="${w === what ? "on" : ""}" data-x-what="${w}">${w[0].toUpperCase() + w.slice(1)}</button>`).join("");
  const opts = ch.map((c, k) => `<option value="${k}"${c.id === cur.id ? " selected" : ""}>${esc(c.name)}${c.tag ? ` (${esc(c.tag)})` : ""}</option>`).join("");
  const soundsBox = what === "layout" ? `<label class="cbx"><input type="checkbox" data-x="sounds"${X.sounds ? " checked" : ""}><span class="box" aria-hidden="true">${svg(IC.check)}</span><div class="t"><b>Include sounds</b>
        <p>Off (best): the file keeps each sound's name, tags, length and BPM. The other person's OpenPad finds matching sounds in their own library.</p>
        <div class="rights">${svg(IC.warn)}<span><b>Only include sounds you made or have the rights to share.</b> Turning this on puts the audio files inside the .openpad file.</span></div></div></label>` : "";
  const shareOff = what === "layout" && X.sounds;
  const h = `<div class="wz-card">
  <div class="wz-head"><div class="wz-tt"><span class="wz-eyebrow">Export · share a file</span><h2 id="sl-x-title">Export a ${WORD[what]}</h2></div>
    <span class="wz-small sl-x-sub">Makes one <span class="wz-path">.openpad</span> file you can send to anyone.</span>
    <button type="button" class="wz-x" data-x="close" aria-label="Close">✕</button></div>
  <div class="wz-body"><div class="wz-two sl-x-two">
    <div class="wz-col sl-x-col">
      <div class="fx"><span class="lbl" id="sl-x-what">What</span><div class="seg full" role="radiogroup" aria-labelledby="sl-x-what">${seg}</div>
        <span class="hint">${EXPLAIN[what]}</span></div>
      <div class="fx2">
        <div class="fx"><label for="sl-x-which">Which one</label><div class="in sel"><span class="v">${esc(cur.name)}</span>${cur.tag ? `<em>${esc(cur.tag)}</em>` : ""}${svg(IC.chev, "chev")}<select id="sl-x-which" data-x="which">${opts}</select></div></div>
        <div class="fx"><label for="sl-x-name">Name in the file</label><input class="in" id="sl-x-name" data-x="name" value="${esc(X.name)}" maxlength="80" spellcheck="false"></div>
      </div>
      <div class="fx2">
        <div class="fx"><label for="sl-x-by">Made by</label><input class="in" id="sl-x-by" data-x="author" value="${esc(X.author)}" maxlength="60" spellcheck="false" placeholder="your name"><span class="hint">Shows on the card if you share it. Optional.</span></div>
        <div class="fx"><label for="sl-x-note">Note <span class="opt">· optional</span></label><textarea class="in area" id="sl-x-note" data-x="note" maxlength="400" placeholder="What's on it, how to use it">${esc(X.note)}</textarea></div>
      </div>
      ${soundsBox}
    </div>
    <div class="wz-side" data-x-side>${sideHTML()}</div>
  </div></div>
  <div class="wz-foot"><button type="button" class="wz-btn ghost" data-x="close">Cancel</button><span class="grow"></span>
    ${shareOff ? `<span class="wz-small sl-x-why">Sounds never go to the community</span>` : ""}
    <button type="button" class="wz-btn" data-x="share"${shareOff || (X.info && X.info.missing) ? " disabled" : ""}>${svg(IC.people)}Share to community…</button>
    <button type="button" class="wz-btn primary" data-x="save"${X.busy || (X.info && X.info.missing) ? " disabled" : ""}>Save .openpad file…</button></div>
</div>`;
  const keep = !first && document.activeElement && xroot.contains(document.activeElement) ? xKey(document.activeElement) : null;
  xroot.innerHTML = h;
  if (keep) { const el = xroot.querySelector(keep); if (el) el.focus(); }
}
function xKey(el) {
  if (el.dataset.xWhat) return `[data-x-what="${el.dataset.xWhat}"]`;
  if (el.dataset.x) return `[data-x="${el.dataset.x}"]`;
  return null;
}
function renderSide() { const s = xroot && xroot.querySelector("[data-x-side]"); if (s) s.innerHTML = sideHTML(); }
function payload() {
  const m = { what: X.what, id: X.id, name: X.name.trim() || "Untitled", author: X.author.trim(), note: X.note.trim() };
  if (X.what === "device") m.device = X.id; else if (devId()) m.device = devId();
  return m;
}
function onXClick(e) {
  if (e.target === xroot) { if (xroot._down === xroot) closeExport(); return; }
  const t = e.target.closest("[data-x-what], [data-x]"); if (!t || t.disabled) return;
  if (t.dataset.xWhat) {
    if (X.what === t.dataset.xWhat) return;
    X.what = t.dataset.xWhat; X.info = null; X.sounds = false;
    const st = store(X.what);
    X.id = X.what === "device" ? devId() : (st.id && st.id !== "__default" ? st.id : null);
    if (!X.nameEdited) X.name = X.id == null && X.what !== "device" ? (st.name || "") : (exportChoices(X.what).find(c => c.id === X.id) || {}).name || "";
    if (X.what !== "device" && !lists[X.what]) refresh(X.what);
    renderX(); askInfo(); return;
  }
  const a = t.dataset.x;
  if (a === "close") { closeExport(); return; }
  if (a === "save") {
    if (X.busy) return;   // the Save panel is up: one file per click (busy clears on the exported reply)
    try { localStorage.setItem("openpad.author", X.author.trim()); } catch (_) {}
    X.busy = true; renderX();
    post(Object.assign({ cmd: "exportItem", includeSounds: X.what === "layout" && !!X.sounds }, payload()));
    return;
  }
  if (a === "share") {
    if (X.what === "layout" && X.sounds) return;
    try { localStorage.setItem("openpad.author", X.author.trim()); } catch (_) {}
    post(Object.assign({ cmd: "communityShare" }, payload()));
    closeExport();
  }
}
function onXInput(e) {
  const t = e.target, a = t.dataset && t.dataset.x; if (!X || !a) return;
  if (a === "name") { X.name = t.value; X.nameEdited = true; return; }
  if (a === "author") { X.author = t.value; return; }
  if (a === "note") { X.note = t.value; return; }
  if (a === "sounds") { X.sounds = t.checked; renderX(); return; }
  if (a === "which" && e.type === "change") {
    const c = exportChoices(X.what)[+t.value]; if (!c) return;
    X.id = c.id; X.info = null;
    if (!X.nameEdited) X.name = c.id == null ? (store(X.what).name || "") : c.name;
    renderX(); askInfo();
  }
}
function trapTab(e) {
  const f = [...xroot.querySelectorAll("button:not([disabled]), input, select, textarea")].filter(el => el.offsetParent !== null || el.tagName === "SELECT");
  if (!f.length) return;
  const i = f.indexOf(document.activeElement);
  e.preventDefault();
  const n = e.shiftKey ? (i <= 0 ? f.length - 1 : i - 1) : (i < 0 || i === f.length - 1 ? 0 : i + 1);
  f[n].focus();
}

// ─── Keys + outside clicks (capture: the app's Tab = Perform/Load and Esc handlers must not see these) ───
window.addEventListener("keydown", e => {
  if (xroot && X) {
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); closeExport(); return; }
    if (e.key === "Tab") { e.stopPropagation(); trapTab(e); return; }
    if (e.key === "Enter" && e.target.dataset && (e.target.dataset.x === "name" || e.target.dataset.x === "author")) { e.preventDefault(); e.stopPropagation(); return; }
    e.stopPropagation();   // nothing else in the app reacts while the dialog is up (⌘C/⌘V still work: default not prevented)
    return;
  }
  if (!isOpenPop) return;
  if (e.key === "Escape") {
    if (edit) { if (pop && pop.contains(e.target) && e.target.matches("input")) { e.stopPropagation(); onPopKey(e); } return; }   // Esc in a name field cancels the edit only
    e.preventDefault(); e.stopPropagation(); close(); if (btn) btn.focus(); return;
  }
  if (e.key === "Tab" && wrap && wrap.contains(document.activeElement)) { e.stopPropagation(); return; }   // the app's Tab = Perform/Load must not fire
  if (pop && pop.contains(e.target) && e.target.matches && e.target.matches("input")) { e.stopPropagation(); onPopKey(e); }   // typing a name: no app shortcuts
}, true);
document.addEventListener("mousedown", e => {
  if (!isOpenPop || !wrap) return;
  if (wrap.contains(e.target) || (xroot && xroot.contains(e.target))) return;
  close();
}, true);

// ─── Engine hooks ───
function onUpdate(state) {
  if (!state) return;
  const prevDev = S && S.device;
  S = state;
  if (!mount()) return;
  renderBtn();
  if (isOpenPop && !edit) renderPop();
  if (prevDev && prevDev !== S.device && isOpenPop) refresh("mapping");
}
function onEvent(ev) {
  if (!ev || typeof ev !== "object") return false;
  if (ev.kind === "store") {
    if (lists.hasOwnProperty(ev.what)) lists[ev.what] = Array.isArray(ev.items) ? ev.items.filter(it => it && typeof it === "object" && it.id != null) : [];
    if (isOpenPop && !edit) renderPop();
    if (X && ev.what === X.what) {   // new choices for "Which one": redraw unless someone is typing
      const a = document.activeElement;
      if (!(a && xroot && xroot.contains(a) && a.matches("input:not([type=checkbox]), textarea"))) renderX();
    }
    return true;
  }
  if (ev.kind === "stored") { if (lists.hasOwnProperty(ev.what)) refresh(ev.what); return true; }
  if (ev.kind === "exportInfo") {
    if (X && ev.what === X.what && (ev.id ?? null) === (X.id ?? null)) { const was = !!(X.info && X.info.missing); X.info = ev;
      if (!X.nameEdited && !X.name && ev.name) { X.name = String(ev.name); const n = xroot && xroot.querySelector("[data-x=name]"); if (n) n.value = X.name; } if (!!ev.missing !== was) renderX(); else renderSide(); }
    return true;
  }
  if (ev.kind === "exported") {
    if (X) X.busy = false;
    if (ev.cancelled) { if (X) renderX(); return true; }
    if (ev.ok) { toast(`Saved ${String(ev.path || "").split("/").pop() || "the file"}`, 2400); closeExport(); }
    else { toast(`Couldn't save the file${ev.error ? " · " + String(ev.error).slice(0, 80) : ""}`, 4000); if (X) renderX(); }
    return true;
  }
  return false;
}
function hook() {
  const o = window.openpad;
  if (!o || o.__saveload) return !!o;
  const u = o.update, ev = o.event;
  if (typeof u !== "function" || typeof ev !== "function") return false;
  o.update = function (s) { const r = u.apply(this, arguments); try { onUpdate(s); } catch (e) { console.error("openpad: saveload.onUpdate", e); } return r; };
  o.event = function (e) { const r = ev.apply(this, arguments); try { onEvent(e); } catch (err) { console.error("openpad: saveload.onEvent", err); } return r; };
  o.__saveload = true;
  return true;
}

window.OpenPadSaveLoad = { onUpdate, onEvent, open, close, isOpen: () => isOpenPop, save, openExport, closeExport, selfHooked: true };
mount();
if (!hook()) {
  const later = () => { mount(); if (!hook()) console.error("openpad: saveload could not hook window.openpad (load saveload.js after app.js)"); };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", later); else setTimeout(later, 0);
}
})();
