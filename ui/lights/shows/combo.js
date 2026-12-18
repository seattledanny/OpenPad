// OpenPad light show: Combo. GPL-3.0-or-later.
(function (L) {
  const { PXY, idleAll, add, sc, padCol, hsv, segDist, hash, d2, glow, barsIdle, out, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "combo", name: "Combo", group: "Press",
    about: "One pad gives a flash. Hold 2 or more pads and lightning crackles between them while the box they make fills with rainbow. Hit 2 at once for a combo blast.",
    frame(t, inp) {
      const R = idleAll(inp, 0.1);
      const held = inp.presses.filter(p => p.up == null);
      for (const p of inp.presses) { const a = t - (p.up ?? t); R[p.pad] = add(R[p.pad], sc(padCol(inp, p.pad), p.up == null ? 1 : exp(-a * 6))); }
      if (held.length >= 2) {
        const xs = held.map(p => PXY[p.pad][0]), ys = held.map(p => PXY[p.pad][1]);
        const [x0, x1, y0, y1] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)];
        for (let i = 0; i < 16; i++) {
          const [x, y] = PXY[i];
          if (x >= x0 && x <= x1 && y >= y0 && y <= y1) R[i] = add(R[i], hsv(t * 0.4 + (x + y) * 0.12, 1, 0.5 + 0.3 * Math.sin(t * 9 - (x + y))));
        }
        for (let m = 0; m < held.length; m++) for (let n = m + 1; n < held.length; n++) {   // lightning between every pair
          const A = PXY[held[m].pad], Bp = PXY[held[n].pad];
          for (let i = 0; i < 16; i++) if (segDist(PXY[i], A, Bp) < 0.45) R[i] = add(R[i], sc([0.75, 0.88, 1], hash(Math.floor(t * 24), i + m * 7 + n) > 0.45 ? 1 : 0.3));
        }
        for (const p of held) R[p.pad] = WHITE;
      }
      // combo blast: two hits within 120 ms
      const ps = inp.presses;
      for (let m = 0; m < ps.length; m++) for (let n = m + 1; n < ps.length; n++) {
        if (Math.abs(ps[m].t - ps[n].t) > 0.12) continue;
        const bt = Math.max(ps[m].t, ps[n].t), a = t - bt; if (a < 0 || a > 0.9) continue;
        const mid = PXY[ps[m].pad].map((v, k) => (v + PXY[ps[n].pad][k]) / 2);
        for (let i = 0; i < 16; i++) { const d = Math.sqrt(d2(PXY[i], mid)); R[i] = add(R[i], sc(hsv(d * 0.12 + a), glow((d - a * 6) ** 2, 0.5) * (1 - a / 0.9))); }
      }
      const bars = held.length >= 2 ? [0, 1, 2, 3].map(j => j < held.length ? 0.6 + 0.4 * Math.sin(t * 12 + j) : 0.03) : barsIdle(inp).map(b => b * 0.4);
      return out(R, bars);
    },
  });
})(globalThis.OpenPadLights);
