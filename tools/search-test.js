// v0.7 search rules on the fixture index. Usage: node tools/search-test.js [path/to/_tags.json]   (no deps)
const path = require("path"), fs = require("fs"), os = require("os");
const S = require(path.join(__dirname, "../ui/search.js"));
const file = process.argv[2] || path.join(__dirname, "..", "fixtures", "OpenPad Sounds", "_tags.json");
const idx = JSON.parse(fs.readFileSync(file, "utf8"));
// index entry → library item like native sends it (§6): {name, file, folder, kind, t: {...}}
const items = idx.items.map(x => ({ name: x.name, file: x.file.split("/").pop(), folder: x.folder || "", kind: "sound", path: "/L/" + x.file,
  t: { name: x.name, source: x.source || null, publisher: x.publisher || null, type: x.type || null, said: x.said == null ? null : x.said, tags: x.tags || [], use: x.use || [] } }));
items.push({ name: "Sunset Groove Hook", file: "Sunset Groove Hook.wav", folder: "Hooks", kind: "sound", path: "/L/Hooks/Sunset Groove Hook.wav",
  t: { name: "Sunset Groove Hook", source: "Nova Lane", type: "hook", said: "Feel the sunset groove", tags: ["nova lane", "hip hop", "2000s"], use: ["hype"] } });
items.push({ name: "Laser Gun", file: "laser-gun.wav", folder: "DJ FX", kind: "sound", path: "/L/x1", t: { tags: ["pew"] } });
items.push({ name: "Zap", file: "zap.wav", folder: "DJ FX", kind: "sound", path: "/L/x2", t: { tags: ["laser"] } });
items.push({ name: "Plain File", file: "plain.wav", folder: "", kind: "sound", path: "/L/x3", t: null });
const A = idx.aliases || {};
let pass = 0, fail = 0;
const check = (ok, what, extra) => { if (ok) pass++; else fail++; console.log(`${ok ? "PASS" : "FAIL"}  ${what}${ok || extra === undefined ? "" : "  → " + JSON.stringify(extra)}`); };
const run = (q, chip) => S.search(items, q, { aliases: A, chip });
const names = r => r.hits.map(h => h.x.name);
const same = (a, b) => a.length === b.length && [...a].sort().join("|") === [...b].sort().join("|");
const SK = ["Come Back Here 1", "Come Back Here 2", "Finish Them", "Final Blow", "Crispy"];
const SF = ["Perfect 1", "Perfect 2", "Flame Wave 1", "Flame Wave 2", "KO 1", "KO 2", "Round 1 Fight"];

check(idx.items.length >= 80, `fixture loaded (${idx.items.length} items)`);
let r = run("sk"); check(same(names(r), SK), '"sk" → exactly the 5 Shadow Klash sounds', names(r));
check(r.used.length === 1 && r.used[0][0] === "sk" && r.used[0][1] === "shadow klash", '"sk" reports alias sk = shadow klash', r.used);
check(run("SK").hits.length === 5 && run("  sk  ").hits.length === 5, "case and spaces don't matter");
check(same(names(run("shadow clash")), SK), '"shadow clash" (multi-word alias) → the 5 SK sounds', names(run("shadow clash")));
check(same(names(run("klash")), SK), '"klash" (word in a field) → the 5 SK sounds');
check(same(names(run("steel fist")), SF), '"steel fist" → the 7 SF sounds', names(run("steel fist")));
check(same(names(run("sf")), SF), '"sf" → the 7 SF sounds (never "sfx")', names(run("sf")));
check(same(names(run("flam")), ["Flame Wave 1", "Flame Wave 2"]), '"flam" word-prefix → Flame Wave 1+2');
check(same(names(run("nova lane hook")), ["Sunset Groove Hook"]), '"nova lane hook" → the Nova Lane hook', names(run("nova lane hook")));
const RAFFLE = idx.items.filter(x => (x.use || []).includes("raffle")).map(x => x.name);
check(RAFFLE.length >= 12 && same(names(run("raffle")), RAFFLE), `"raffle" → the ${RAFFLE.length} use=raffle sounds`, names(run("raffle")));
r = run("", "Raffle"); check(same(names(r), RAFFLE), "chip Raffle (no text) → same set", names(r));
check(r.hits.every(h => h.why && h.why[0] === "use " && h.why[1] === "raffle"), 'chip-only rows say why: "use raffle"');
check(same(names(run("crowd", "Raffle")), ["Applause Big 1", "Applause Big 2", "Applause Big 3", "Crowd Cheer 1", "Crowd Cheer 2", "Crowd Cheer 3"]), "chip Raffle AND text \"crowd\"", names(run("crowd", "Raffle")));
const SCR = idx.items.filter(x => x.type === "scratch").map(x => x.name);
check(SCR.length === 7 && same(names(run("", "Scratches")), SCR), "chip Scratches → the 7 scratch sounds", names(run("", "Scratches")));
check(names(run("", "Hooks")).includes("Sunset Groove Hook"), "chip Hooks finds type hook");
check(run("", "Video Games").hits.length === 30, "chip Video Games → 30");
check(run("", "DJ Classics").hits.length === idx.items.filter(x => (x.tags || []).includes("dj classic")).length, "chip DJ Classics = tag dj classic");
check(run("", "Nope").hits.length === items.length, "unknown chip = no chip");
const AH = ["Air Horn 1", "Air Horn 2", "Air Horn 3", "Air Horn 4", "Air Horn 5", "Air Horn 6", "Air Horn 7", "Air Horn 8"];
check(same(names(run("air horn")), AH), '"air horn" → the 8 air horns', names(run("air horn")));
check(same(names(run("airhorn")), AH), '"airhorn" → the same 8', names(run("airhorn")));
check(same(names(run("drum roll")), ["Drumroll", "Drumroll and Crash"]), '"drum roll" → Drumroll + Drumroll and Crash', names(run("drum roll")));
check(same(names(run('"back here"')), ["Come Back Here 1", "Come Back Here 2"]), 'quoted "back here" → 2');
check(run('"here back"').hits.length === 0 && run("here back").hits.length === 2, 'quoted "here back" = 0, unquoted = 2 (phrase keeps order)');
check(same(names(run("sk finish")), ["Finish Them"]), '"sk finish" AND → Finish Them');
check(run("sk zzzz").hits.length === 0, "AND: one missing word = no hit");
r = run(""); check(r.hits.length === items.length && r.hits[0].x === items[0], "empty query → everything, order kept");
check(run("   ").hits.length === items.length, "blank query → everything");
r = run("laser"); check(names(r)[0] === "Laser Gun" && names(r).includes("Zap"), "ranking: name hit (Laser Gun) before tag hit (Zap)", names(r));
check(r.hits.find(h => h.x.name === "Zap").why.join("") === "tag laser", 'tag-only hit has why "tag laser"');
check(names(run("crispy"))[0] === "Crispy", '"crispy" → Crispy first');
r = run("cart"); check(r.hits.length === idx.items.filter(x => (x.tags || []).includes("tiny planet")).length, '"cart" → alias tiny planet (and tag cart)', names(r));
check(run("ninja").hits.every(h => h.why && h.why[0] === "tag "), '"ninja" hits show why "tag"');
check(run("plain").hits.length === 1, "item with t:null still found by name");
check(run("<script>").hits.length === 0, "markup in the query is harmless");
// mark(): escapes everything, marks word starts
check(S.mark("Shadow Klash · voice line", ["shadow klash"]) === "<mark>Shadow Klash</mark> · voice line", "mark wraps the alias phrase");
check(S.mark("<img src=x onerror=1> mk", ["mk"]) === "&lt;img src=x onerror=1&gt; <mark>mk</mark>", "mark escapes tag text (XSS)");
check(S.mark("Smoke kit", ["mk"]) === "Smoke kit", "mark only at word starts");
check(S.mark("It's go", ["its"]) === "<mark>It&#39;s</mark> go", "mark across an apostrophe");
// speed: 800 items × 3 searches
const big = []; for (let i = 0; i < 10; i++) items.forEach(x => big.push(Object.assign({}, x, { t: x.t && Object.assign({}, x.t) })));
let t0 = Date.now(); for (let i = 0; i < 3; i++) S.search(big, "sk", { aliases: A }); const ms = Date.now() - t0;
t0 = Date.now(); for (let i = 0; i < 3; i++) S.search(big, "air horn", { aliases: A, chip: "Raffle" }); const ms2 = Date.now() - t0;
check(ms < 150 && ms2 < 150, `speed: ${big.length} items × 3 = ${ms} ms first, ${ms2} ms cached`);
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
