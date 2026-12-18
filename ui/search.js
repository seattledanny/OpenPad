// OpenPad v0.7 · sound search. Pure: no DOM. Runs in the page (window.OpenPadSearch) and in node (tools/search-test.js).
// Item = library item {name, file, folder, kind, bpm, key, t: {name, source, publisher, type, said, tags[], use[]} | null}.
// search(items, q, {chip, aliases}) → {hits: [{x, score, why, words}], used: [[alias, meaning]], chip}
//   tokens: quoted phrases stay whole; multi-word aliases are taken first; each token = itself OR its alias; AND across tokens.
//   A token hits a field when a word in it starts with the token (phrases: the words in a row). Exact whole word ×1.5.
//   A token that IS an alias key ("horn", "boo") only counts itself as a whole word, so "boo" never hits "boom".
(function (root) {
"use strict";
// Built-in shortcuts are generic words only. Your own (game names, show names...) live in the library's _tags.json "aliases".
const DEFAULT_ALIASES = { "airhorn": "air horn", "horn": "air horn", "clap": "applause", "claps": "applause", "drum roll": "drumroll",
  "giveaway": "raffle", "record scratch": "scratch", "boo": "crowd boo" };
const W = { name: 5, said: 4, source: 4, tags: 3, publisher: 3, type: 2, use: 2, folder: 2, file: 1, key: 1, bpm: 1 };
const HIDDEN = new Set(["tags", "use", "publisher", "folder", "file"]);   // not on the row: shown as a "why" pill
const WHY_WORD = { tags: "tag", use: "use", publisher: "company", folder: "folder", file: "file" };
const has = (a, v) => Array.isArray(a) && a.some(s => norm(s) === v);
// Chips (§6): one at a time, AND with the text. rule = the words shown in the results bar.
const CHIPS = {
  "Video Games": { rule: "tag · video game", why: ["tag ", "video game"], test: x => has(T(x).tags, "video game") || /video games?/i.test(x.folder || "") },
  "Raffle":      { rule: "use · raffle", why: ["use ", "raffle"], test: x => has(T(x).use, "raffle") },
  "Karaoke":     { rule: "use · karaoke", why: ["use ", "karaoke"], test: x => has(T(x).use, "karaoke") },
  "Hooks":       { rule: "type · hook", why: ["type ", "hook"], test: x => norm(T(x).type) === "hook" || has(T(x).tags, "hook") || /hooks?/i.test(x.folder || "") },
  "DJ Classics": { rule: "tag · dj classic", why: ["tag ", "dj classic"], test: x => has(T(x).tags, "dj classic") || /dj classics?/i.test(x.folder || "") },
  "Scratches":   { rule: "type · scratch", why: ["type ", "scratch"], test: x => norm(T(x).type) === "scratch" || has(T(x).tags, "scratch") || /scratch/i.test(x.folder || "") },
};
const CHIP_NAMES = Object.keys(CHIPS);
const T = x => (x && x.t && typeof x.t === "object") ? x.t : {};
// lower case, apostrophes dropped, anything not a letter/number = one space
function norm(s) { return String(s == null ? "" : s).toLowerCase().replace(/['’`]/g, "").replace(/[^\p{L}\p{N}]+/gu, " ").trim(); }

// Normalized fields per item, cached (a new library push = new objects = fresh cache).
const cache = new WeakMap();
function fieldsOf(x) {
  let f = cache.get(x); if (f) return f;
  const t = T(x), arr = a => Array.isArray(a) ? a.map(v => ({ raw: String(v), n: " " + norm(v) + " " })).filter(v => v.n.length > 2) : [];
  const one = v => v == null || v === "" ? [] : [{ raw: String(v), n: " " + norm(v) + " " }].filter(v => v.n.length > 2);
  const names = one(x.name); if (t.name && norm(t.name) !== norm(x.name)) names.push(...one(t.name));
  f = { name: names, said: one(t.said), source: one(t.source), tags: arr(t.tags), publisher: one(t.publisher), type: one(t.type),
    use: arr(t.use), folder: one(x.folder), file: one(String(x.file || "").replace(/\.\w+$/, "")), key: one(x.key), bpm: one(x.bpm ? Math.round(+x.bpm) : "") };
  try { cache.set(x, f); } catch (_) {}
  return f;
}

// q → tokens [{text, alts: [{s, whole}], alias: [k, v] | null}]
function parse(q, aliases) {
  const A = Object.assign({}, DEFAULT_ALIASES, aliases || {}), al = Object.create(null);   // no inherited keys ("constructor")
  for (const k of Object.keys(A)) { const nk = norm(k), nv = norm(A[k]); if (nk && nv) al[nk] = nv; }
  const toks = [];
  let rest = String(q || "").replace(/["“”]([^"“”]*)["“”]?/g, (_, p) => { const n = norm(p); if (n) toks.push({ text: n, alts: [{ s: n, whole: false }], alias: null, phrase: true }); return " "; });
  rest = " " + norm(rest) + " ";
  // multi-word aliases first (longest first)
  for (const k of Object.keys(al).filter(k => k.includes(" ")).sort((a, b) => b.length - a.length)) {
    while (rest.includes(" " + k + " ")) { rest = rest.replace(" " + k + " ", "  "); toks.push(mk(k, al)); }
  }
  for (const w of rest.split(" ")) if (w) toks.push(mk(w, al));
  return toks;
}
function mk(w, al) {
  const v = al[w];
  if (v && v !== w) return { text: w, alts: [{ s: v, whole: false }, { s: w, whole: true }], alias: [w, v] };
  return { text: w, alts: [{ s: w, whole: false }], alias: null };
}

// best hit of one token on one item: {score, field, raw, s} | null
function hitOf(f, tok) {
  let best = null;
  for (const k in W) {
    for (const v of f[k]) for (const a of tok.alts) {
      const i = v.n.indexOf(" " + a.s + (a.whole ? " " : ""));
      if (i < 0) continue;
      const whole = v.n.includes(" " + a.s + " ");
      const sc = W[k] * (whole ? 1.5 : 1);
      if (!best || sc > best.score) best = { score: sc, field: k, raw: v.raw, s: a.s };
    }
  }
  return best;
}

function search(items, q, opt) {
  opt = opt || {};
  const toks = parse(q, opt.aliases), chip = CHIPS[opt.chip] ? opt.chip : null, C = chip && CHIPS[chip];
  const hits = [], used = [];
  for (const t of toks) if (t.alias && !used.some(u => u[0] === t.alias[0])) used.push(t.alias);
  if (!toks.length && !C) return { hits: (items || []).map(x => ({ x, score: 0, why: null, words: [] })), used, chip, tokens: 0 };
  for (const x of items || []) {
    if (!x || (C && !C.test(x))) continue;
    const f = fieldsOf(x);
    let score = 0, why = null, ok = true; const words = [];
    for (const t of toks) {
      const h = hitOf(f, t);
      if (!h) { ok = false; break; }
      score += h.score;
      for (const a of t.alts) if (!words.includes(a.s)) words.push(a.s);
      if (!why && HIDDEN.has(h.field)) why = [WHY_WORD[h.field] + " ", h.raw];
    }
    if (!ok) continue;
    if (!why && C && !toks.length) why = C.why;
    hits.push({ x, score, why, words });
  }
  hits.sort((a, b) => b.score - a.score || String(a.x.name || "").localeCompare(String(b.x.name || "")));
  return { hits, used, chip, tokens: toks.length };
}

// Escaped HTML of `text` with <mark> around word starts that match `words` (normalized strings). XSS-safe: only esc'd pieces + <mark>.
const escH = s => String(s == null ? "" : s).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const reEsc = s => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
function mark(text, words) {
  text = String(text == null ? "" : text);
  if (!words || !words.length || !text) return escH(text);
  const R = [];
  for (const w of words) {
    if (!w) continue;
    const pat = w.split(" ").map(p => p.split("").map(c => reEsc(c) + "['’`]?").join("")).join("[^\\p{L}\\p{N}]+");
    let re; try { re = new RegExp("(?<![\\p{L}\\p{N}])" + pat, "giu"); } catch (_) { continue; }
    let m; while ((m = re.exec(text))) { if (!m[0]) { re.lastIndex++; continue; } R.push([m.index, m.index + m[0].replace(/['’`]$/, "").length]); }
  }
  if (!R.length) return escH(text);
  R.sort((a, b) => a[0] - b[0]);
  const M = [R[0].slice()];
  for (const r of R.slice(1)) { const l = M[M.length - 1]; if (r[0] <= l[1]) l[1] = Math.max(l[1], r[1]); else M.push(r.slice()); }
  let out = "", p = 0;
  for (const [a, b] of M) { out += escH(text.slice(p, a)) + "<mark>" + escH(text.slice(a, b)) + "</mark>"; p = b; }
  return out + escH(text.slice(p));
}

const api = { search, parse, mark, norm, CHIPS, CHIP_NAMES, DEFAULT_ALIASES, WEIGHTS: W };
if (typeof module === "object" && module.exports) module.exports = api; else root.OpenPadSearch = api;
})(typeof window !== "undefined" ? window : this);
