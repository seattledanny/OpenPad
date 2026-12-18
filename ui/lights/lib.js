// OpenPad light shows. GPL-3.0-or-later.
//
// Shared helpers + the show registry. Plain browser script (no modules), also loads in Node.
//
// Every show is a small function of time + input. No DOM, no timers, no network.
//
//   show.frame(t, inp, st) -> { rings, bars }
//     t      seconds since the show started
//     inp    {
//              presses: [{ pad, t, up }]   t = press time, up = release time or null while held (show clock)
//              tilt:    { x, y } -1..1     x > 0 = right side down, y > 0 = near side (the bars) down
//              shakes:  [{ t, power }]     power 0..1
//              bpm, beatT0                 a beat lands at beatT0 + n*60/bpm
//              bank:    { pads: 16 x ([r,g,b] or null = off), active: 1..4 }
//              dt                          seconds since the last frame
//              level                       music output level 0..1 (shows may ignore it)
//            }
//     st     {} the show's own memory, kept between frames (only physics shows use it)
//     rings  16 x [r,g,b] 0..1, brightness = the biggest channel. Pad 0 = top-left, row by row.
//     bars   4 levels 0..1, left to right = bank 1-4.
//
// Grid units: 1 = one pad pitch. x right, y toward the player. Pads sit at -1.5 .. 1.5, the bars row at y = 2.4.

(function (G) {
  const L = G.OpenPadLights = G.OpenPadLights || {};
  L.shows = L.shows || [];
  const GROUPS = ["Startup", "Press", "Tilt", "Beat"];

  L.register = function (show) {
    const bad = why => { console.warn("OpenPadLights: skipped show " + (show && show.id) + ": " + why); return false; };
    if (!show || typeof show !== "object") return bad("not an object");
    if (typeof show.id !== "string" || !/^[a-z0-9-]+$/.test(show.id)) return bad("id must match /^[a-z0-9-]+$/");
    if (L.shows.some(s => s.id === show.id)) return bad("duplicate id");
    if (typeof show.name !== "string" || !show.name) return bad("missing name");
    if (!GROUPS.includes(show.group)) return bad("group must be one of " + GROUPS.join(", "));
    if (typeof show.frame !== "function") return bad("missing frame function");
    if (show.group === "Startup" && !(typeof show.len === "number" && show.len > 0)) return bad("Startup shows need len (seconds)");
    if (show.needs !== undefined && !(Array.isArray(show.needs) && show.needs.every(n => n === "tilt" || n === "beat"))) return bad('needs must be a list of "tilt" / "beat"');
    L.shows.push(show);
    return true;
  };

  // ---------- helpers ----------
  const PXY = Array.from({ length: 16 }, (_, i) => [(i % 4) - 1.5, Math.floor(i / 4) - 1.5]);
  const BXY = [0, 1, 2, 3].map(j => [j - 1.5, 2.4]);
  const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
  const fract = v => v - Math.floor(v);
  const exp = Math.exp;
  const hash = (a, b = 0) => fract(Math.sin(a * 127.1 + b * 311.7) * 43758.5453);
  function hsv(h, s = 1, v = 1) {
    h = fract(h) * 6; const i = Math.floor(h), f = h - i, p = v * (1 - s), q = v * (1 - s * f), u = v * (1 - s * (1 - f));
    return [[v, u, p], [q, v, p], [p, v, u], [p, q, v], [u, p, v], [v, p, q]][i % 6];
  }
  const sc = (c, k) => [c[0] * k, c[1] * k, c[2] * k];
  const add = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]];
  const mix = (a, b, k) => [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k];
  const blank = () => Array.from({ length: 16 }, () => [0, 0, 0]);
  const d2 = (a, b) => (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2;
  const WHITE = [1, 1, 1], RED = [1, 0.06, 0.03], RAIN = [0.35, 0.7, 1], ICE = [0.6, 0.8, 1];
  const glow = (dist2, w) => exp(-dist2 / w);
  // keep every ring legal (0..1) after colours are added together
  // (NaN or Infinity from a buggy show becomes 0, so the LEDs never get junk)
  const fin = v => (Number.isFinite(v) ? v : 0);
  const fit = rings => rings.map(c => { c = c.map(fin); const m = Math.max(c[0], c[1], c[2]); return m > 1 ? sc(c, 1 / m) : c.map(v => Math.max(0, v)); });
  const out = (rings, bars) => ({ rings: fit(rings), bars: bars.map(b => clamp(fin(b))) });

  // the bank's own colours, dimmed = the "resting" look everything settles into
  const padCol = (inp, i) => inp.bank.pads[i] || ICE;
  const idle = (inp, i, k = 0.18) => inp.bank.pads[i] ? sc(inp.bank.pads[i], k) : [0, 0, 0];
  const idleAll = (inp, k) => Array.from({ length: 16 }, (_, i) => idle(inp, i, k));
  const barsIdle = inp => [1, 2, 3, 4].map(n => n === inp.bank.active ? 1 : 0.03);
  const SPIRAL = [0, 1, 2, 3, 7, 11, 15, 14, 13, 12, 8, 4, 5, 6, 10, 9];
  const OUTER = SPIRAL.slice(0, 12), INNER = [5, 6, 10, 9];
  const neighbours = i => { const r = i >> 2, c = i & 3, n = []; if (r > 0) n.push(i - 4); if (r < 3) n.push(i + 4); if (c > 0) n.push(i - 1); if (c < 3) n.push(i + 1); return n; };
  const fold = (v, lo, hi) => { const L = hi - lo; const u = (((v - lo) % (2 * L)) + 2 * L) % (2 * L); return lo + (u > L ? 2 * L - u : u); };
  function hueOf([r, g, b]) {
    const M = Math.max(r, g, b), m = Math.min(r, g, b), d = M - m; if (d < 1e-6) return 0;
    const h = M === r ? ((g - b) / d) % 6 : M === g ? (b - r) / d + 2 : (r - g) / d + 4;
    return fract(h / 6);
  }
  // distance from point p to the segment a-b
  function segDist(p, a, b) {
    const vx = b[0] - a[0], vy = b[1] - a[1], L = vx * vx + vy * vy || 1;
    const k = clamp(((p[0] - a[0]) * vx + (p[1] - a[1]) * vy) / L);
    return Math.hypot(p[0] - a[0] - k * vx, p[1] - a[1] - k * vy);
  }

  L.lib = { PXY, BXY, clamp, fract, hash, hsv, sc, add, mix, blank, d2, glow, fit, out, padCol, idle, idleAll, barsIdle,
            SPIRAL, OUTER, INNER, neighbours, fold, hueOf, segDist, WHITE, RED, RAIN, ICE };
})(globalThis);

if (typeof module !== "undefined") module.exports = globalThis.OpenPadLights;
