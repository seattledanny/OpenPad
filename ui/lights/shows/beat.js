// OpenPad light show: Beat Pulse. GPL-3.0-or-later.
(function (L) {
  const { fract, hsv, idleAll, OUTER, INNER, add, sc, out, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "beat", name: "Beat Pulse", group: "Beat", needs: ["beat"],
    about: "Pulses to the tempo: a big flash on the 1, the middle on 2 and 4, the outside on 3, and a fast chaser around the edge. The bars count 1-2-3-4.",
    frame(t, inp) {
      const pos = (t - inp.beatT0) * inp.bpm / 60, n = Math.floor(pos), f = fract(pos), m = ((n % 4) + 4) % 4, kick = exp(-f * 6);
      const A = hsv(0.08 + Math.floor(n / 4) * 0.17), Bc = hsv(0.58 + Math.floor(n / 4) * 0.17);
      const R = idleAll(inp, 0.06);
      const lit = m === 0 ? [...OUTER, ...INNER] : m === 2 ? OUTER : INNER;
      for (const i of lit) R[i] = add(R[i], sc(m === 0 ? A : Bc, kick * (m === 0 ? 1 : 0.75)));
      const s16 = Math.floor(pos * 4);
      for (let k = 0; k < 3; k++) { const i = OUTER[(((s16 - k) % 12) + 12) % 12]; R[i] = add(R[i], sc(WHITE, 0.7 * (1 - k / 3))); }
      for (const p of inp.presses) { const a = t - p.t; if (a < 0.6) R[p.pad] = add(R[p.pad], sc(WHITE, exp(-a * 6))); }
      return out(R, [0, 1, 2, 3].map(j => j === m ? 0.3 + 0.7 * kick : 0.04));
    },
  });
})(globalThis.OpenPadLights);
