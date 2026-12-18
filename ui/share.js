// share.js (v0.8, piece E): Import result, Browse community, Untested device chip, device-file confirm, auto-load ask.
// Contract: vault Projects/Midi Fighter 3D/CONTRACT-v0.8-saveload.md. Mockups: design/openpad-sharing/3, 4, 5a.
// Loads after app.js. Hooks itself onto window.openpad.update / .event (original first, then ours), so app.js
// needs no change; if app.js also calls OpenPadShare.onUpdate/onEvent directly, the repeat call is ignored.
// Every string from the engine is escaped (names come from strangers' files).
(() => {
"use strict";

// ─── helpers ─────────────────────────────────────────────────────────────
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const LEDS = new Set(["off", "red", "orange", "amber", "gold", "lime", "green", "cyan", "blue", "purple", "pink", "white"]);
const led = n => `var(--led-${LEDS.has(n) ? n : "off"})`;
const base = p => String(p || "").split("/").pop();
const plural = (n, w) => `${n} ${w}${n === 1 ? "" : "s"}`;
const SVG = p => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${p}</svg>`;
const I = {
  check: SVG('<path d="M20 6 9 17l-5-5"/>'),
  xc: SVG('<circle cx="12" cy="12" r="10"/><path d="m15 9-6 6"/><path d="m9 9 6 6"/>'),
  search: SVG('<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>'),
  plus: SVG('<path d="M5 12h14"/><path d="M12 5v14"/>'),
  users: SVG('<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>'),
  ext: SVG('<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>'),
  help: SVG('<circle cx="12" cy="12" r="10"/><path d="M9.09 9a3 3 0 0 1 5.83 1c0 2-3 3-3 3"/><path d="M12 17h.01"/>'),
  file: SVG('<path d="M14.5 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7.5L14.5 2z"/><path d="M14 2v6h6"/>'),
  warn: SVG('<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3"/><path d="M12 9v4"/><path d="M12 17h.01"/>'),
};
const BDG = {
  verified: (sm = true) => `<span class="bdg verified${sm ? " sm" : ""}">${I.check}Verified</span>`,
  untested: (sm = true, icon = false) => `<span class="bdg untested${sm ? " sm" : ""}">${icon ? I.help : ""}Untested</span>`,
};

function post(msg) {
  try {
    if (window.openpad && typeof window.openpad.post === "function") { window.openpad.post(msg); return true; }
    window.webkit.messageHandlers.openpad.postMessage(msg); return true;
  } catch (e) { console.warn("[share] could not send", msg && msg.cmd, e); toast("Can't reach the app · quit and reopen it", 4000); return false; }
}
function toast(t, ms) {
  const A = window.OpenPadApp;
  if (A && typeof A.toast === "function") { A.toast(t, ms || 2200); return; }
  const el = document.querySelector(".toast"); if (!el) return;
  el.textContent = t; el.classList.add("show"); clearTimeout(toast.h); toast.h = setTimeout(() => el.classList.remove("show"), ms || 2200);
}

// ─── state ───────────────────────────────────────────────────────────────
let S = null;
let view = null;              // "import" | "browse" | null (the big dialog)
let imp = null;               // import result being shown
let br = null;                // browse state (kept while the import result is on top)
let cf = null;                // { path, name, from, id } device confirm
let ask = null;               // askMapping card
const ut = { open: false, checked: {}, verifying: {} };   // untested chip popover; checked[deviceId] = Check it now pressed
let lastFocus = null;

const devices = () => (S && Array.isArray(S.devices)) ? S.devices : [];
const viewed = () => devices().find(d => d.id === (S && S.device)) || devices()[0] || null;
const devName = id => { const d = devices().find(x => x.id === id); return d ? (d.name || d.profileName || id) : ""; };

// ─── roots ───────────────────────────────────────────────────────────────
function mkRoot(cls, modal) {
  const r = document.createElement("div");
  r.className = cls;
  if (modal) { r.setAttribute("role", "dialog"); r.setAttribute("aria-modal", "true"); }
  r.addEventListener("click", onClick);
  r.addEventListener("input", onInput);
  document.body.appendChild(r);
  return r;
}
let dlg = null, cfr = null, askr = null, utr = null;
// Re-render a root, keeping focus on the element with the same data-fk.
function paint(root, html) {
  const a = document.activeElement, fk = a && root.contains(a) ? a.getAttribute("data-fk") : null;
  const sc = [...root.querySelectorAll("[data-keep-scroll]")].map(el => [el.getAttribute("data-keep-scroll"), el.scrollTop]);
  const had = !!fk || (a && root.contains(a));
  root.innerHTML = html;
  for (const [k, t] of sc) { const el = root.querySelector(`[data-keep-scroll="${k}"]`); if (el) el.scrollTop = t; }
  const el = fk && root.querySelector(`[data-fk="${CSS.escape(fk)}"]`);
  if (el) el.focus({ preventScroll: true });
  else if (had && root.getAttribute("aria-modal") === "true") focusFirst(root);   // never drop focus to <body> inside a dialog
}
const focusables = root => [...root.querySelectorAll('button:not([disabled]), input:not([disabled]), a[href], [tabindex]:not([tabindex="-1"])')].filter(el => el.offsetParent !== null);
function focusFirst(root, sel) { const el = (sel && root.querySelector(sel)) || focusables(root)[0]; if (el) el.focus({ preventScroll: true }); }

// ═══ 3 · IMPORT RESULT ═══════════════════════════════════════════════════
const HOW = { name: "same name", file: "same file name", tags: "matched by tags", included: "inside the file", builtin: "built-in sound" };
function startImport(ev) {
  const sounds = (Array.isArray(ev.sounds) ? ev.sounds : []).filter(s => s && typeof s === "object").map((s, k) => {
    const pads = (Array.isArray(s.pads) ? s.pads : []).filter(p => Array.isArray(p) && p.length >= 2).map(p => [+p[0] || 1, +p[1] || 0]);
    pads.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
    const how = s.path ? (s.how || "name") : "missing";
    const fileName = s.fileName || (how === "builtin" ? "" : base(s.path));
    return { k, sound: s.sound, name: String(s.name || s.sound || "Sound"), info: s.info || {}, pads, bankColor: s.bankColor,
      orig: { path: s.path || null, how, fileName }, cur: { path: s.path || null, how, fileName }, fixed: false, empty: false, op: null };
  });
  sounds.sort((a, b) => ((a.pads[0] || [99, 99])[0] - (b.pads[0] || [99, 99])[0]) || ((a.pads[0] || [99, 99])[1] - (b.pads[0] || [99, 99])[1]));
  const banks = (Array.isArray(ev.banks) ? ev.banks : []).map((b, i) => ({ name: String((b && b.name) || `Bank ${i + 1}`), color: b && b.color }));
  imp = { id: ev.id, what: ev.what || "layout", name: String(ev.name || "Layout"), file: String(ev.file || ""), hasSounds: !!ev.hasSounds,
    warnings: Array.isArray(ev.warnings) ? ev.warnings.map(String) : [], sounds, banks, bank: 1, filter: "all",
    community: ev.community || null };
  const g = ev.grid || {}, gc = Math.floor(+g.cols) || 0, gr = Math.floor(+g.rows) || 0;
  imp.cols = Math.max(1, Math.min(8, gc || 4));
  imp.per = Math.max(1, Math.min(64, gr && gc ? gr * imp.cols : Math.floor(+ev.padsPerBank) || 16));
  open("import");
}
const stOf = s => s.empty || s.fixed ? "fix" : s.cur.path ? "ok" : "miss";
function counts() {
  const c = { ok: 0, fix: 0, miss: 0 };
  for (const s of imp.sounds) c[stOf(s)]++;
  return c;
}
function infoLine(s) {
  const i = s.info || {}, t = [];
  if (i.type) t.push(String(i.type));
  const tags = Array.isArray(i.tags) ? i.tags : i.tags ? [i.tags] : [];
  if (+i.bpm > 0) { t.push(`${Math.round(+i.bpm)} BPM`); if (+i.bars > 0) t.push(plural(+i.bars, "bar")); else if (tags[0]) t.splice(1, 0, String(tags[0])); }
  else { if (tags[0]) t.push(String(tags[0])); if (+i.dur > 0) t.push(`${(+i.dur).toFixed(1).replace(/\.0$/, "")} s`); }
  return t.join(" · ");
}
function padCell(s) {
  const p = s.pads[0];
  if (!p) return `<span class="sh-pad"><i style="--c:var(--led-off)"></i>–</span>`;
  const col = s.bankColor || (imp.banks[p[0] - 1] || {}).color;
  const more = s.pads.length > 1 ? `<em title="${esc(s.pads.map(q => `bank ${q[0]} pad ${q[1] + 1}`).join(", "))}">+${s.pads.length - 1}</em>` : "";
  return `<span class="sh-pad" title="Bank ${p[0]} · pad ${p[1] + 1}"><i style="--c:${led(col)}"></i>${p[1] + 1}${more}</span>`;
}
function rowHTML(s) {
  const st = stOf(s), fk = `r${s.k}`;
  let mf, acts;
  if (st === "miss") {
    const why = String((s.info || {}).type || "").toLowerCase() === "loop" ? "No loop with these tags" : "No sound like this in your library";
    mf = `<div class="mf">${I.xc}<span>Missing<small>${why}</small></span></div>`;
    acts = `<button class="wz-btn primary" data-act="find" data-k="${s.k}" data-fk="${fk}f">${I.search}Find…</button><button class="lnk" data-act="empty" data-k="${s.k}" data-fk="${fk}e">Leave empty</button>`;
  } else if (s.empty) {
    mf = `<div class="mf">${I.check}<span><span class="p">Left empty</span><span class="how fixhow">you chose this · pad stays silent</span></span></div>`;
    acts = `<button class="lnk" data-act="undo" data-k="${s.k}" data-fk="${fk}u">Undo</button><button class="wz-btn" data-act="find" data-k="${s.k}" data-fk="${fk}f">Find…</button>`;
  } else {
    const how = s.fixed ? `<span class="how fixhow">fixed · you picked this</span>` : `<span class="how">${esc(Object.prototype.hasOwnProperty.call(HOW, s.cur.how) ? HOW[s.cur.how] : "matched")}</span>`;
    mf = `<div class="mf">${I.check}<span><span class="p" title="${esc(s.cur.path)}">${esc(s.cur.fileName || (s.cur.how === "builtin" ? s.name : base(s.cur.path)))}</span>${how}</span></div>`;
    acts = `${s.fixed ? `<button class="lnk" data-act="undo" data-k="${s.k}" data-fk="${fk}u">Undo</button>` : ""}<button class="wz-btn" data-act="find" data-k="${s.k}" data-fk="${fk}f">Change…</button>`;
  }
  return `<tr class="${st}" data-row="${s.k}"><td>${padCell(s)}</td><td class="snd"><b>${esc(s.name)}</b><span>${esc(infoLine(s))}</span></td><td>${mf}</td><td><div class="acts">${acts}</div></td></tr>`;
}
function miniGrid() {
  const cells = [];
  for (let i = 0; i < imp.per; i++) {
    const s = imp.sounds.find(x => x.pads.some(p => p[0] === imp.bank && p[1] === i));
    const st = s ? stOf(s) : "none";
    cells.push(`<div class="wz-mini ${st}" title="${s ? esc(s.name) : "Empty pad"}"><span class="ring"></span><span class="cap"></span><span class="nm">${s ? esc(s.name) : ""}</span></div>`);
  }
  const cols = imp.cols;
  return `<div class="wz-plate mini" style="--cols:${cols}">${cells.join("")}</div>`;
}
function importHTML() {
  const c = counts(), all = imp.sounds.length;
  const list = imp.sounds.filter(s => imp.filter === "all" || stOf(s) === imp.filter);
  const eyebrow = `Import · ${imp.file || "file"} · ${imp.hasSounds ? "sounds inside" : "no sounds inside"}`;
  const lead = imp.hasSounds
    ? `The sounds came inside the file. <b>Green is ready.</b> You can still swap any of them for one of yours.`
    : `We looked for each sound in your library by name and tags. <b>Green is ready.</b> Red pads stay silent until you pick a file.`;
  const seg = [["all", `All ${all}`], ["miss", `Missing ${c.miss}`], ["ok", `Matched ${c.ok}`]]
    .map(([f, t]) => `<button class="${imp.filter === f ? "on" : ""}" data-act="filter" data-f="${f}" data-fk="flt-${f}" aria-pressed="${imp.filter === f}">${esc(t)}</button>`).join("");
  const rows = list.length ? list.map(rowHTML).join("") : `<tr class="none"><td colspan="4">${imp.filter === "miss" ? "Nothing missing. Every pad has a sound." : "Nothing here."}</td></tr>`;
  const bankChips = imp.banks.length ? imp.banks.map((b, i) =>
    `<button class="bank-tab${imp.bank === i + 1 ? " on" : ""}" style="--c:${led(b.color)}" data-act="bank" data-bk="${i + 1}" data-fk="bk${i + 1}" aria-pressed="${imp.bank === i + 1}"><i></i>${i + 1} ${esc(b.name)}</button>`).join("") : "";
  const warn = imp.warnings.length ? `<p class="sh-warn">${I.warn}<span>${imp.warnings.map(esc).join(" · ")}</span></p>` : "";
  const nEmpty = imp.sounds.filter(x => x.empty).length;
  const foot = c.miss
    ? `<span class="wz-small sh-footnote">${I.xc}${plural(c.miss, "pad")} still missing. You can fix ${c.miss === 1 ? "it" : "them"} now or later from the pad panel.</span>`
    : !all ? `<span class="wz-small sh-footnote ok">${I.check}This layout has no sounds to match.</span>`
    : `<span class="wz-small sh-footnote ok">${I.check}${nEmpty ? `Nothing missing · ${plural(nEmpty, "pad")} left empty on purpose.` : "Every pad has a sound."}</span>`;
  return `<div class="wz-card sh-imp" aria-labelledby="sh-imp-t">
    <header class="wz-head"><div class="wz-tt"><span class="wz-eyebrow">${esc(eyebrow)}</span><h2 id="sh-imp-t">${esc(imp.name)}</h2></div>
      <div class="sumchips"><div class="sumchip ok"><b>${c.ok}</b><span>Matched</span></div><div class="sumchip fix"><b>${c.fix}</b><span>Fixed by you</span></div><div class="sumchip${c.miss ? " miss" : ""}"><b>${c.miss}</b><span>Still missing</span></div></div>
      <button class="wz-x" data-act="close" data-fk="x" aria-label="Close" title="Close (Esc)">✕</button></header>
    <div class="wz-body"><div class="wz-two sh-imp-two">
      <div class="wz-col sh-imp-left">
        <div class="sh-lead"><p class="wz-lead">${lead}</p><div class="seg" role="group" aria-label="Show">${seg}</div></div>
        ${warn}
        <div class="sh-tblw" data-keep-scroll="t"><table class="mt"><thead><tr><th>Pad</th><th>Sound in the file</th><th>Your file</th><th><span class="sr">Actions</span></th></tr></thead><tbody>${rows}</tbody></table></div>
        <span class="wz-small sh-more" aria-hidden="true"></span>
      </div>
      <div class="imp-side">
        ${bankChips ? `<div class="minibanks">${bankChips}</div>` : ""}
        ${miniGrid()}
        <div class="legend"><div><i style="--c:var(--sage)"></i>Matched in your library</div><div><i style="--c:var(--accent)"></i>Fixed by you</div><div><i class="dash" style="--c:var(--led-red)"></i>Missing · pad stays silent</div></div>
      </div>
    </div></div>
    <footer class="wz-foot">${foot}<span class="grow"></span><button class="wz-btn ghost" data-act="cancelImport" data-fk="cancel">Cancel import</button><button class="wz-btn" data-act="close" data-fk="later">Fix later</button><button class="wz-btn primary" data-act="load" data-fk="load">Load ${esc(imp.name)}</button></footer>
  </div>`;
}
function moreHint() {
  if (!dlg || view !== "import") return;
  const w = dlg.querySelector(".sh-tblw"), h = dlg.querySelector(".sh-more");
  if (!w || !h) return;
  const bottom = w.getBoundingClientRect().bottom;
  const rows = [...w.querySelectorAll("tbody tr")].filter(r => r.getBoundingClientRect().top >= bottom - 8);
  const ok = rows.length && rows.every(r => r.classList.contains("ok"));
  h.textContent = rows.length ? `${rows.length} more ${ok ? "matched " : ""}${rows.length === 1 ? "pad" : "pads"} below ↓` : "";
}
function importClick(act, el) {
  const s = el.dataset.k != null ? imp.sounds.find(x => x.k === +el.dataset.k) : null;
  switch (act) {
    case "filter": imp.filter = el.dataset.f; render(); break;
    case "bank": imp.bank = +el.dataset.bk || 1; render(); break;
    case "find": if (s) { s.op = "find"; post({ cmd: "layoutFindSound", id: imp.id, sound: s.sound }); } break;
    case "empty": if (s) { s.op = "empty"; post({ cmd: "layoutSetSound", id: imp.id, sound: s.sound, path: null }); } break;
    case "undo": if (s) { s.op = "undo"; post({ cmd: "layoutSetSound", id: imp.id, sound: s.sound, path: s.orig.path }); } break;
    case "load": post({ cmd: "storeLoad", what: imp.what || "layout", id: imp.id }); close(); break;
    case "cancelImport": post({ cmd: "storeDelete", what: imp.what || "layout", id: imp.id }); toast(`Import cancelled · ${imp.name} removed`); close(); break;
  }
}
function onLayoutSound(ev) {
  if (!imp || ev.id !== imp.id) return;
  const s = imp.sounds.find(x => x.sound === ev.sound);
  if (!s) return;
  const path = ev.path || null, op = s.op;
  s.op = null;
  if (op === "find" && !path) { if (view === "import") render(); return; }   // picker cancelled: keep what it was
  if (op === "undo" || (!op && path === s.orig.path)) { s.cur = { ...s.orig }; s.fixed = false; s.empty = false; }
  else if (!path) { s.cur = { path: null, how: "missing" }; s.fixed = false; s.empty = !!s.orig.path || op === "empty"; }
  else { s.cur = { path, how: "user", fileName: ev.name || base(path) }; s.fixed = true; s.empty = false; }
  if (view === "import") render();
}

// ═══ 4 · BROWSE COMMUNITY ════════════════════════════════════════════════
const KIND_WORD = { device: "Device", mapping: "Mapping", layout: "Layout" };
const kindOf = x => { const k = String(x.kind || "").toLowerCase().replace(/s$/, ""); return KIND_WORD[k] ? k : "layout"; };
function startBrowse() {
  br = br || { items: [], added: new Set(), offline: false, updated: null, loading: true, q: "", kind: "all", dev: "all", verified: false, pending: null };
  br.loading = !br.items.length; br.open = true; br.failed = false;
  post({ cmd: "communityIndex" });
  clearTimeout(br.loadT);
  br.loadT = setTimeout(() => { if (br && br.loading) { br.loading = false; br.failed = true; if (view === "browse") render(); } }, 15000);
  open("browse");
}
function fmtUpdated(iso) {
  const d = iso ? new Date(iso) : null;
  if (!d || isNaN(d)) return "";
  const t = d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }), now = new Date();
  if (d.toDateString() === now.toDateString()) return `today ${t}`;
  return d.toLocaleDateString([], { month: "short", day: "numeric" }) + ` ${t}`;
}
const mb = b => { const n = +b || 0; return n >= 1e6 ? `${Math.max(1, Math.round(n / 1e6))} MB` : n > 0 ? `${Math.max(1, Math.round(n / 1e3))} KB` : ""; };
function brFiltered() {
  const q = br.q.trim().toLowerCase();
  return br.items.filter(x => {
    if (br.kind !== "all" && kindOf(x) !== br.kind) return false;
    if (br.dev !== "all" && String(x.deviceName || x.device || "") !== br.dev) return false;
    if (br.verified && x.verified !== true) return false;
    if (!q) return true;
    const hay = [x.name, x.author, x.deviceName, x.device, x.note, ...(Array.isArray(x.tags) ? x.tags : [])].map(v => String(v || "").toLowerCase()).join("\n");
    return q.split(/\s+/).every(w => hay.includes(w));
  });
}
function cardHTML(x) {
  const k = kindOf(x), id = String(x.id || ""), added = br.added.has(id);
  let meta;
  if (k === "device") {
    const bits = [];
    if (+x.pads > 0) bits.push(plural(+x.pads, "pad"));
    if (+x.knobs > 0) bits.push(plural(+x.knobs, "knob"));
    if (+x.banks > 1) bits.push(plural(+x.banks, "bank"));
    meta = `<b>${esc(bits.join(" · ") || x.deviceName || x.name)}</b><br>by ${esc(x.author || "someone")}`;
  } else meta = `<b>${esc(x.deviceName || x.device || "Any controller")}</b><br>by ${esc(x.author || "someone")}`;
  const cols = Array.isArray(x.colors) ? x.colors.slice(0, 16) : [];
  const strip = k === "layout" && cols.length ? `<div class="strip" aria-hidden="true">${cols.map(c => `<i style="--c:${led(c)}"></i>`).join("")}</div>` : "";
  const desc = x.note ? `<p class="desc">${esc(x.note)}</p>` : "";
  const snd = k === "layout" ? (x.hasSounds ? `<span class="bdg sounds sm">Has sounds${mb(x.sizeBytes) ? " · " + mb(x.sizeBytes) : ""}</span>` : `<span class="bdg names sm">Names only</span>`) : "";
  const btn = added ? `<span class="added">${I.check}Added</span>`
    : br.pending === id ? `<button class="wz-btn primary" disabled data-fk="add-${esc(id)}">Adding…</button>`
    : `<button class="wz-btn primary" data-act="add" data-id="${esc(id)}" data-fk="add-${esc(id)}" aria-label="Add ${esc(x.name)}">${I.plus}Add</button>`;
  return `<div class="ccard"><div class="top-r"><span class="bdg kind sm">${KIND_WORD[k]}</span>${x.verified === true ? BDG.verified() : BDG.untested()}</div>
    <h4>${esc(x.name || id)}</h4><div class="meta">${meta}</div>${strip}${desc}<div class="bot">${snd}${btn}</div></div>`;
}
function cardsHTML() {
  if (br.loading) return `<p class="sh-empty">Getting the list…</p>`;
  if (br.failed && !br.items.length) return `<p class="sh-empty">Couldn't get the list. Close this and try again.</p>`;
  const list = brFiltered();
  if (!list.length) return `<p class="sh-empty">${br.items.length ? "Nothing matches. Try fewer words or another filter." : "The list is empty."}</p>`;
  return list.map(cardHTML).join("");
}
function browseHTML() {
  const devs = [...new Set(br.items.map(x => String(x.deviceName || x.device || "")).filter(Boolean))].sort();
  if (br.dev !== "all" && !devs.includes(br.dev)) br.dev = "all";
  const seg = [["all", "All"], ["device", "Devices"], ["mapping", "Mappings"], ["layout", "Layouts"]]
    .map(([k, t]) => `<button class="${br.kind === k ? "on" : ""}" data-act="kind" data-kd="${k}" data-fk="kd-${k}" aria-pressed="${br.kind === k}">${t}</button>`).join("");
  const chips = [["all", "All devices"], ...devs.map(d => [d, d])]
    .map(([v, t]) => `<button class="devchip${br.dev === v ? " on" : ""}" data-act="dev" data-dv="${esc(v)}" data-fk="dv-${esc(v)}" aria-pressed="${br.dev === v}">${esc(t)}</button>`).join("");
  const count = br.offline
    ? `<span class="wz-count sh-offline">${I.warn}Couldn't reach GitHub · showing the list that came with OpenPad</span>`
    : br.loading ? `<span class="wz-count">Getting the list…</span>`
    : `<span class="wz-count">${plural(br.items.length, "item")}${fmtUpdated(br.updated) ? ` · list updated ${esc(fmtUpdated(br.updated))}` : ""}</span>`;
  return `<div class="wz-card wide sh-br" aria-labelledby="sh-br-t">
    <header class="wz-head"><div class="wz-tt"><span class="wz-eyebrow">Community · shared on GitHub</span><h2 id="sh-br-t">Browse shared setups</h2></div>
      ${count}<button class="wz-x" data-act="close" data-fk="x" aria-label="Close" title="Close (Esc)">✕</button></header>
    <div class="wz-body">
      <div class="br-filters">
        <label class="br-search">${I.search}<input type="search" data-in="q" data-fk="q" placeholder="Search names, tags" aria-label="Search names, authors, tags" value="${esc(br.q)}" autocomplete="off" spellcheck="false"></label>
        <div class="seg" role="group" aria-label="Kind">${seg}</div>
        <div class="devchips" role="group" aria-label="Controller">${chips}</div>
        <button class="tgl${br.verified ? " on" : ""}" data-act="verified" data-fk="vf" role="switch" aria-checked="${br.verified}"><i></i>Verified only</button>
      </div>
      <div class="br-main">
        <div class="cards" data-keep-scroll="c">${cardsHTML()}</div>
        <aside class="share">
          <span class="wz-eyebrow">Share yours</span>
          <h3>Put your setup in the list</h3>
          <ol>
            <li><b>1</b><span>Pick a device, mapping or layout.</span></li>
            <li><b>2</b><span>OpenPad saves the .openpad file and opens GitHub <em>in your browser</em>, form already filled in.</span></li>
            <li><b>3</b><span>Drop the file in and send it. A quick check runs, and it shows up here once it’s approved.</span></li>
          </ol>
          <button class="wz-btn primary" data-act="shareYours" data-fk="share">${I.users}Share to community…${I.ext}</button>
          <div class="sep"></div>
          <p class="small">No GitHub login inside OpenPad. You sign in on github.com.<br>Sounds: only share ones you made or have the rights to share.</p>
        </aside>
      </div>
    </div>
    <footer class="wz-foot"><span class="wz-small">Added items go to <b>Save / Load</b>. A layout without sounds shows the matched / missing list when you load it.</span><span class="grow"></span><button class="wz-btn" data-act="close" data-fk="done">Done</button></footer>
  </div>`;
}
function renderCards() {
  const c = dlg && dlg.querySelector(".sh-br .cards");
  if (!c) { render(); return; }
  paint(c, cardsHTML());
}
function browseClick(act, el) {
  switch (act) {
    case "kind": br.kind = el.dataset.kd; render(); break;
    case "dev": br.dev = el.dataset.dv; render(); break;
    case "verified": br.verified = !br.verified; render(); break;
    case "add": {
      const id = el.dataset.id; if (!id) return;
      if (post({ cmd: "communityAdd", id })) setPending(id);
      break;
    }
    case "shareYours": {
      const SL = window.OpenPadSaveLoad;
      if (SL && typeof SL.open === "function") { close(); SL.open("export"); }
      else toast("Share comes from Save / Load · Export");
      break;
    }
  }
}
function setPending(id) {
  br.pending = id; if (view === "browse") renderCards();
  clearTimeout(br.pendT);
  br.pendT = setTimeout(() => {
    if (!br || br.pending !== id) return;
    br.pending = null; if (view === "browse") renderCards();
    const x = br.items.find(i => String(i.id) === id);
    toast(`Couldn't add ${x && x.name || "that"} · try again`, 3500);
  }, 15000);
}
function onCommunity(ev) {
  br = br || { items: [], added: new Set(), q: "", kind: "all", dev: "all", verified: false, pending: null };
  if (Array.isArray(ev.items) && (ev.ok !== false || !br.items.length)) br.items = ev.items.filter(x => x && typeof x === "object" && x.id != null);
  br.added = new Set((Array.isArray(ev.added) ? ev.added : []).map(String).concat([...(br.added || [])]));
  br.offline = !!ev.offline || ev.ok === false;
  br.updated = ev.updated || null;
  br.loading = false; br.failed = false; clearTimeout(br.loadT);
  if (br.pending && br.added.has(br.pending)) { br.pending = null; clearTimeout(br.pendT); }
  if (view === "browse") render();
}

// ═══ device confirm (importConfirm) ══════════════════════════════════════
function confirmHTML() {
  return `<div class="wz-card sh-cf-card" aria-labelledby="sh-cf-t" aria-describedby="sh-cf-d">
    <div class="sh-cf-hd">${BDG.untested(false, true)}<span class="wz-eyebrow">Device file${cf.from === "community" ? " · community" : ""}</span></div>
    <h2 id="sh-cf-t">${esc(cf.name || "Controller")}</h2>
    <p id="sh-cf-d">This device file is from someone else and untested. Add it?</p>
    <p class="wz-small">It's added as <b>Untested</b> and never replaces a controller you already have. OpenPad runs a 2-minute check the first time you use it.</p>
    <div class="sh-cf-acts"><button class="wz-btn ghost" data-act="cfCancel" data-fk="cfc">Cancel</button><button class="wz-btn primary" data-act="cfAdd" data-fk="cfa">Add it</button></div>
  </div>`;
}
function openConfirm(ev) {
  cf = { path: ev.path, name: String(ev.name || ""), from: ev.from === "community" ? "community" : "file", id: ev.id };
  if (!cfr) { cfr = mkRoot("wz sh sh-cf", true); cfr.setAttribute("aria-labelledby", "sh-cf-t"); cfr.setAttribute("aria-describedby", "sh-cf-d"); }
  if (!lastFocus && !view) lastFocus = document.activeElement;
  paint(cfr, confirmHTML());
  focusFirst(cfr, '[data-act="cfAdd"]');
}
function closeConfirm(add) {
  if (!cf) return;
  const c = cf; cf = null;
  if (add) {
    if (c.from === "community") { if (post({ cmd: "communityAdd", id: c.id, confirmed: true }) && br) setPending(String(c.id)); }
    else post({ cmd: "importFile", path: c.path, confirmed: true });
  } else if (br && br.pending && c.from === "community") { br.pending = null; clearTimeout(br.pendT); if (view === "browse") renderCards(); }
  if (cfr) { cfr.remove(); cfr = null; }
  if (dlg) focusFirst(dlg); else restoreFocus();
}

// ═══ auto-load ask (askMapping) ══════════════════════════════════════════
function askHTML() {
  return `<div class="sh-ask-card" role="alertdialog" aria-labelledby="sh-ask-t" aria-describedby="sh-ask-d">
    <span class="wz-eyebrow">${esc(ask.deviceName || devName(ask.device) || "Controller")} plugged in</span>
    <p id="sh-ask-t"><b>Load ${esc(ask.name || "its mapping")}?</b></p>
    <p id="sh-ask-d" class="wz-small">You have unsaved changes. Loading it swaps the buttons back to that mapping.</p>
    <div class="sh-ask-acts"><button class="wz-btn ghost" data-act="askKeep" data-fk="ak">Keep mine</button><button class="wz-btn primary" data-act="askLoad" data-fk="al">Load</button></div>
  </div>`;
}
function openAsk(ev) {
  ask = { device: ev.device, deviceName: ev.deviceName, id: ev.id, name: ev.name };
  if (!askr) askr = mkRoot("sh sh-ask", false);
  paint(askr, askHTML());
}
function closeAsk(load) {
  if (!ask) return;
  if (load) post({ cmd: "storeLoad", what: "mapping", id: ask.id, device: ask.device });
  const had = askr && askr.contains(document.activeElement);
  ask = null; if (askr) { askr.remove(); askr = null; }
  if (had && dlg) focusFirst(dlg);
}

// ═══ 5a · UNTESTED CHIP ══════════════════════════════════════════════════
function srcLabel(url, name) {
  try { const u = new URL(url), host = u.hostname.replace(/^www\./, ""); if (/\.pdf$/i.test(u.pathname)) return `${name} MIDI chart (PDF) · ${host}`; return host + (u.pathname.length > 1 ? u.pathname : ""); }
  catch (_) { return String(url); }
}
const httpsOnly = u => /^https:\/\//i.test(String(u || ""));
function utHTML(d) {
  const name = d.name || d.profileName || "Controller";
  const chip = `<button class="dev sh-utchip${ut.open ? " open" : ""}" data-act="utToggle" data-fk="ut" aria-expanded="${ut.open}" aria-haspopup="dialog" aria-label="${esc(name)} is untested: what that means" title="${esc(name)} hasn't been checked on real hardware"><span class="dot"></span><strong>${esc(name)}</strong>${BDG.untested()}</button>`;
  if (!ut.open) return chip;
  const srcs = (Array.isArray(d.sources) ? d.sources : []).filter(httpsOnly).slice(0, 3);
  const src = srcs.map((u, i) => `<button class="ut-src" data-act="utSrc" data-i="${i}" data-fk="src${i}" title="${esc(u)}">${I.file}<span>Source: <u>${esc(srcLabel(u, d.profileName || name))}</u></span></button>`).join("");
  const checked = !!ut.checked[d.id];
  const acts = checked
    ? `<button class="wz-btn primary" data-act="utVerify" data-fk="utv">${I.check}Works on my device</button><button class="wz-btn" data-act="utCheck" data-fk="utc">Check again</button><button class="wz-btn ghost" data-act="utLater" data-fk="utl">Later</button>`
    : `<button class="wz-btn primary" data-act="utCheck" data-fk="utc">Check it now</button><button class="wz-btn ghost" data-act="utLater" data-fk="utl">Later</button>`;
  return `${chip}<div class="ut-pop" role="dialog" aria-label="${esc(name)} is untested">
    <div class="hd"><strong>${esc(name)}</strong>${BDG.untested(false, true)}</div>
    <p>OpenPad knows this controller from the maker’s published MIDI chart, but <b>nobody has confirmed it on a real one yet.</b> A pad or knob might be in the wrong spot.</p>
    ${src}
    <div class="ut-steps"><div><b>1</b>Press each pad and knob when asked (about 2 min).</div><div><b>2</b><span>If it all lines up, tap <i>Works on my device</i>.</span></div><div><b>3</b>Optional: share the result so it turns Verified for everyone.</div></div>
    <div class="acts">${acts}</div>
  </div>`;
}
function renderUT() {
  const top = document.querySelector("header.top"), pick = top && top.querySelector(".devpick");
  const d = viewed();
  if (!pick || !d || d.verified !== false) { if (utr) { utr.remove(); utr = null; } ut.open = false; return; }
  if (!utr || !utr.isConnected) {
    utr = document.createElement("div"); utr.className = "sh sh-ut";
    utr.addEventListener("click", onClick);
  }
  // Sits in the device picker right after the device buttons (mockup 5a: the viewed device's own chip, with the badge).
  const devsEl = pick.querySelector("[data-devs]");
  if (devsEl ? utr.previousElementSibling !== devsEl : utr.parentNode !== pick) { if (devsEl) devsEl.after(utr); else pick.prepend(utr); }
  utr.dataset.dev = d.id;
  const html = utHTML(d);
  if (utr._h !== html) { utr._h = html; paint(utr, html); }
  fitUT(top);
}
// The top bar is tight: if the chip makes it overflow, drop the name (the device button right before it has it).
function fitUT(top) {
  if (!utr) return;
  const fit = () => { if (!utr) return; utr.classList.remove("compact"); if (top.scrollWidth > top.clientWidth + 1) utr.classList.add("compact"); };
  fit();
  requestAnimationFrame(fit);   // again once the rest of the top bar has its final width (the viewed device's plain button hides)
}
addEventListener("resize", () => { const t = document.querySelector("header.top"); if (t) fitUT(t); });
function utClick(act, el) {
  const d = viewed(); if (!d) return;
  switch (act) {
    case "utToggle": ut.open = !ut.open; renderUT(); if (ut.open) focusFirst(utr, ".ut-pop .wz-btn.primary"); break;
    case "utLater": ut.open = false; renderUT(); focusFirst(utr, ".sh-utchip"); break;
    case "utSrc": { const u = (d.sources || []).filter(httpsOnly)[+el.dataset.i]; if (u) post({ cmd: "openUrl", url: u }); break; }
    case "utCheck": ut.checked[d.id] = true; post({ cmd: "deviceCheck", device: d.id }); ut.open = false; renderUT(); break;
    case "utVerify": if (post({ cmd: "deviceVerify", device: d.id })) ut.verifying[d.id] = d.name || "this controller"; ut.open = false; renderUT(); break;
  }
}
document.addEventListener("pointerdown", e => {
  if (ut.open && utr && !utr.contains(e.target)) { ut.open = false; renderUT(); }
}, true);

// ═══ the big dialog: open / render / close ═══════════════════════════════
function open(what) {
  if (!view && !cf) lastFocus = document.activeElement;
  view = what === "import" ? "import" : "browse";
  if (!dlg) dlg = mkRoot("wz sh sh-dlg", true);
  dlg.setAttribute("aria-labelledby", view === "import" ? "sh-imp-t" : "sh-br-t");
  render();
  focusFirst(dlg, view === "browse" ? "[data-in=q]" : '[data-act="load"]');
}
function render() {
  if (!dlg || !view) return;
  dlg.classList.toggle("sh-v-import", view === "import");
  dlg.classList.toggle("sh-v-browse", view === "browse");
  paint(dlg, view === "import" ? importHTML() : browseHTML());
  if (view === "import") requestAnimationFrame(moreHint);
}
function restoreFocus() { const f = lastFocus; lastFocus = null; if (f && f.isConnected && typeof f.focus === "function") f.focus({ preventScroll: true }); }
function close() {
  if (view === "import" && br && br.open) { imp = null; view = "browse"; render(); focusFirst(dlg, "[data-in=q]"); return; }   // back to the list
  if (br) br.open = false;
  view = null; imp = null;
  if (dlg) { dlg.remove(); dlg = null; }
  if (!cf) restoreFocus();
}

// ─── input ───────────────────────────────────────────────────────────────
const UT_ACTS = new Set(["utToggle", "utLater", "utSrc", "utCheck", "utVerify"]);
function onClick(e) {
  e.stopPropagation();               // app.js's document click handler reacts to .bank-tab / .pad etc.; our clicks are ours
  const el = e.target.closest("[data-act]");
  if (!el || el.disabled) return;
  const act = el.dataset.act;
  if (act === "close") { close(); return; }
  if (act === "cfAdd") { closeConfirm(true); return; }
  if (act === "cfCancel") { closeConfirm(false); return; }
  if (act === "askLoad") { closeAsk(true); return; }
  if (act === "askKeep") { closeAsk(false); return; }
  if (UT_ACTS.has(act)) { utClick(act, el); return; }
  if (view === "import" && imp && dlg && dlg.contains(el)) importClick(act, el);
  else if (view === "browse" && br && dlg && dlg.contains(el)) browseClick(act, el);
}
function onInput(e) {
  const t = e.target;
  if (t.dataset.in === "q" && br) { br.q = t.value; renderCards(); }
}
function topModal() { return cf ? cfr : view ? dlg : null; }
window.addEventListener("keydown", e => {
  const m = topModal();
  if (m) {
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); if (cf) closeConfirm(false); else close(); return; }
    if (e.key === "Tab") {           // focus stays inside the dialog
      const f = focusables(m); if (!f.length) { e.preventDefault(); return; }
      const i = f.indexOf(document.activeElement);
      if (e.shiftKey && (i <= 0)) { e.preventDefault(); f[f.length - 1].focus(); }
      else if (!e.shiftKey && (i === -1 || i === f.length - 1)) { e.preventDefault(); f[0].focus(); }
      e.stopPropagation(); return;
    }
    if (window.OpenPadWizards && window.OpenPadWizards.isOpen && window.OpenPadWizards.isOpen()) return;
    e.stopPropagation();             // no app shortcuts (pads, modes) behind the dialog; typing and buttons still work
    return;
  }
  if (e.key === "Escape") {
    if (ut.open) { e.preventDefault(); e.stopPropagation(); ut.open = false; renderUT(); focusFirst(utr, ".sh-utchip"); return; }
    if (ask && askr && askr.contains(document.activeElement)) { e.preventDefault(); e.stopPropagation(); closeAsk(false); }
  }
}, true);
window.addEventListener("resize", () => { if (view === "import") moreHint(); const top = document.querySelector("header.top"); if (top && utr) fitUT(top); });
document.addEventListener("scroll", e => { if (view === "import" && e.target && e.target.classList && e.target.classList.contains("sh-tblw")) moreHint(); }, true);

// ─── events from the engine ─────────────────────────────────────────────
let lastEv = null, lastS = null;
function onEvent(ev) {
  if (!ev || typeof ev !== "object") return false;
  const dup = ev === lastEv; lastEv = ev;
  switch (ev.kind) {
    case "imported": {
      if (dup) return true;
      if (br && (br.pending || ev.community)) { if (ev.ok !== false) br.added.add(String(ev.community || br.pending)); br.pending = null; if (view === "browse") renderCards(); }
      if (ev.ok === false) { const why = ev.error || (ev.warnings && ev.warnings[0]); toast(`Couldn't import ${ev.name || ev.file || "that file"}${why ? " · " + String(why).slice(0, 80) : ""}`, 4000); return true; }
      if (ev.what === "layout") { if (view === "browse" && br) br.open = true; startImport(ev); }
      else if (ev.what === "device") toast(`Added ${ev.name || "the controller"} as untested`, 3200);
      else toast(`Added ${ev.name || "the mapping"} · find it in Save / Load`, 3000);
      return true;
    }
    case "layoutSound": if (!dup) onLayoutSound(ev); return true;
    case "community": if (!dup) onCommunity(ev); return true;
    case "importConfirm": if (!dup) openConfirm(ev); return true;
    case "askMapping": if (!dup) openAsk(ev); return true;
    case "deviceCheck": if (!dup && ev.device) { ut.checked[ev.device] = true; renderUT(); } return false;   // app.js opens the MIDI-in drawer
    case "toast": if (br && br.pending && !cf) { br.pending = null; if (view === "browse") renderCards(); } return false;   // e.g. unknown community id
  }
  return false;
}
function onUpdate(state) {
  if (!state || typeof state !== "object") return;
  if (state === lastS) return;
  lastS = state; S = state;
  for (const d of devices()) if (ut.verifying[d.id] && d.verified === true) { toast(`Thanks · ${ut.verifying[d.id]} marked as working on this Mac`, 3000); delete ut.verifying[d.id]; }   // engine confirmed
  try { renderUT(); } catch (e) { console.error("[share] untested chip", e); }
}

window.OpenPadShare = {
  onUpdate, onEvent,
  open(what = "browse") {
    if (what === "browse" || what === "community") { startBrowse(); return true; }
    if (what === "import" && imp) { open("import"); return true; }
    console.warn("[share] open: nothing to show for", what); return false;
  },
  close() { if (cf) closeConfirm(false); while (view) close(); },
  isOpen() { return !!(view || cf); },
};

// ─── self-hook (call the original, then ours) ────────────────────────────
(function hook(n = 0) {
  const op = window.openpad;
  if (!op || typeof op.update !== "function" || typeof op.event !== "function") { if (n < 600) setTimeout(() => hook(n + 1), 50); else console.error("[share] no window.openpad: Save / Load sharing screens are off"); return; }
  if (op.__share) return;
  const u = op.update, ev = op.event;
  op.update = function (s) { const r = u.apply(this, arguments); try { onUpdate(s); } catch (e) { console.error("[share] onUpdate", e); } return r; };
  op.event = function (e) { const r = ev.apply(this, arguments); try { onEvent(e); } catch (err) { console.error("[share] onEvent", err); } return r; };
  op.__share = true;
})();
})();
