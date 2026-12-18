#!/usr/bin/env node
// OpenPad light shows test. No deps. Run: node tools/lights-test.js
// Loads ui/lights/lib.js, shows/_list.js and every listed show in a fresh vm context,
// then plays each show for 6 s at 30 fps with made-up input and checks every frame.
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const DIR = path.join(__dirname, "..", "ui", "lights");
let passed = 0, failed = 0;
const check = (ok, label, why) => {
  if (ok) { passed++; console.log("PASS " + label); }
  else { failed++; console.log("FAIL " + label + (why ? ": " + why : "")); }
};

function load() {
  const ctx = vm.createContext({ console, Math });
  const run = f => vm.runInContext(fs.readFileSync(f, "utf8"), ctx, { filename: f });
  run(path.join(DIR, "lib.js"));
  run(path.join(DIR, "shows", "_list.js"));
  const L = ctx.OpenPadLights;
  for (const f of L.files) run(path.join(DIR, "shows", f));
  return L;
}

let L;
try { L = load(); check(true, "load lib.js, _list.js and all shows"); }
catch (e) { check(false, "load", e.message); // edge input: nothing pressed, dt 0, every pad empty, no tilt
for (const show of L.shows) {
  const st = {}, inp = { presses: [], tilt: { x: 0, y: 0 }, shakes: [], bpm: 120, beatT0: 0,
    bank: { pads: Array(16).fill(null), active: 4 }, dt: 0, level: 0 };
  let err = null;
  try {
    for (let f = 0; f < 60 && !err; f++) {
      const o = show.frame(f * DT, inp, st);
      if (o.rings.length !== 16 || !o.rings.every(c => c.length === 3 && c.every(in01)) || o.bars.length !== 4 || !o.bars.every(in01)) err = "frame " + f + " bad";
    }
  } catch (e) { err = e.message; }
  check(!err, show.id + " edge input (no presses, dt 0, empty bank)", err);
}

console.log(passed + " passed, " + failed + " failed"); process.exit(1); }

// ---- registry ----
const GROUPS = ["Startup", "Press", "Tilt", "Beat"];
check(L.files.length === 15, "15 files listed", "got " + L.files.length);
check(L.shows.length === 15, "15 shows registered", "got " + L.shows.length);
const ids = L.shows.map(s => s.id);
check(new Set(ids).size === ids.length, "ids unique");
check(L.shows.every(s => /^[a-z0-9-]+$/.test(s.id)), "ids are lowercase-dash");
check(L.shows.every(s => GROUPS.includes(s.group)), "groups valid");
check(L.shows.filter(s => s.group === "Startup").every(s => s.len > 0), "Startup shows have len");
check(L.shows.every(s => typeof s.about === "string" && s.about.length > 10), "every show has about text");
check(L.shows.every((s, i) => s.id + ".js" === L.files[i]), "register order = file order");
// register() rejects bad shows
const n0 = L.shows.length, warn = console.warn; console.warn = () => {};
L.register({ id: "Bad Id", name: "x", group: "Press", frame() {} });
L.register({ id: "ripple", name: "dup", group: "Press", frame() {} });
L.register({ id: "nolen", name: "x", group: "Startup", frame() {} });
L.register({ id: "nogroup", name: "x", group: "Other", frame() {} });
L.register({ id: "badneeds", name: "x", group: "Press", needs: ["gps"], frame() {} });
console.warn = warn;
check(L.shows.length === n0, "register() rejects bad shows");

// ---- synthetic input ----
const FPS = 30, DT = 1 / FPS, SECS = 6;
const PRESSES = [
  { pad: 5, t: 0.3, up: 0.45 },
  { pad: 0, t: 1.0, up: 1.1 },
  { pad: 3, t: 1.05, up: 1.2 },      // near-together hit (combo blast)
  { pad: 10, t: 2.0, up: 3.6 },      // held 1.6 s
  { pad: 15, t: 2.4, up: 2.6 },      // pressed while the other is held
  { pad: 12, t: 4.2, up: null },     // held to the end
];
const SHAKES = [{ t: 1.5, power: 0.6 }, { t: 4.0, power: 1 }];
const PADS = Array.from({ length: 16 }, (_, i) => (i % 5 === 3 ? null : [((i * 37) % 16) / 15, ((i * 11) % 16) / 15, ((i * 5 + 3) % 16) / 15]));

function inputAt(t) {
  return {
    presses: PRESSES.filter(p => p.t <= t).map(p => ({ pad: p.pad, t: p.t, up: p.up != null && p.up <= t ? p.up : null })),
    tilt: { x: 0.8 * Math.cos(t * 2), y: 0.8 * Math.sin(t * 2) },
    shakes: SHAKES.filter(s => s.t <= t),
    bpm: 120, beatT0: 0,
    bank: { pads: PADS, active: 1 },
    dt: DT,
    level: 0.5 + 0.5 * Math.sin(t * 3),
  };
}

const in01 = v => typeof v === "number" && Number.isFinite(v) && v >= 0 && v <= 1;
function play(show) {
  const st = {}, frames = [];
  let err = null, ms = 0, peak = 0;
  for (let f = 0; f < SECS * FPS; f++) {
    const t = f * DT, inp = inputAt(t);
    const t0 = process.hrtime.bigint();
    const o = show.frame(t, inp, st);
    ms += Number(process.hrtime.bigint() - t0) / 1e6;
    if (!err) {
      if (!o || !Array.isArray(o.rings) || o.rings.length !== 16) err = "frame " + f + ": rings not 16";
      else if (!o.rings.every(c => Array.isArray(c) && c.length === 3 && c.every(in01))) err = "frame " + f + ": ring value out of 0..1";
      else if (!Array.isArray(o.bars) || o.bars.length !== 4 || !o.bars.every(in01)) err = "frame " + f + ": bars bad";
    }
    if (o && o.rings) peak = Math.max(peak, ...o.rings.map(c => Math.max(...c)));
    frames.push(JSON.stringify(o));
  }
  return { err, frames, peak, avg: ms / (SECS * FPS) };
}

for (const show of L.shows) {
  let a, b;
  try { a = play(show); b = play(show); }
  catch (e) { check(false, show.id + " runs", e.message); continue; }
  check(!a.err, show.id + " frames valid (" + SECS * FPS + " frames)", a.err);
  check(a.frames.every((f, i) => f === b.frames[i]), show.id + " deterministic");
  check(a.avg < 2, show.id + " speed " + a.avg.toFixed(3) + " ms/frame", "avg over 2 ms");
  // the show must actually light something
  check(a.peak > 0.2, show.id + " lights up", "brightest ring " + a.peak.toFixed(2));
}

// edge input: nothing pressed, dt 0, every pad empty, no tilt
for (const show of L.shows) {
  const st = {}, inp = { presses: [], tilt: { x: 0, y: 0 }, shakes: [], bpm: 120, beatT0: 0,
    bank: { pads: Array(16).fill(null), active: 4 }, dt: 0, level: 0 };
  let err = null;
  try {
    for (let f = 0; f < 60 && !err; f++) {
      const o = show.frame(f * DT, inp, st);
      if (o.rings.length !== 16 || !o.rings.every(c => c.length === 3 && c.every(in01)) || o.bars.length !== 4 || !o.bars.every(in01)) err = "frame " + f + " bad";
    }
  } catch (e) { err = e.message; }
  check(!err, show.id + " edge input (no presses, dt 0, empty bank)", err);
}

console.log(passed + " passed, " + failed + " failed");
process.exit(failed ? 1 : 0);
