// OpenPad light show: Bounce Spark. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, idleAll, barsIdle, hash, mix, padCol, clamp, fold, add, sc, glow, d2, out, WHITE } = L.lib;
  L.register({
    id: "spark", name: "Bounce Spark", group: "Press",
    about: "Each hit shoots a white-hot spark that bounces off the edges of the grid and cools into the pad colour. It lights the bars when it hits the bottom.",
    frame(t, inp) {
      const R = idleAll(inp, 0.1), B = barsIdle(inp).map(b => b * 0.35), LIFE = 2.4;
      for (const p of inp.presses) {
        const a = t - p.t; if (a < 0 || a > LIFE) continue;
        const ang = hash(p.t * 31.7, p.pad) * Math.PI * 2, v = [Math.cos(ang) * 6.5, Math.sin(ang) * 6.5], src = PXY[p.pad];
        const col = mix(WHITE, padCol(inp, p.pad), clamp(a / 1.2)), fade = (1 - a / LIFE) ** 1.2;
        for (let k = 0; k < 5; k++) {                         // head + a short tail
          const ak = Math.max(0, a - k * 0.03);
          const pos = [fold(src[0] + v[0] * ak, -1.5, 1.5), fold(src[1] + v[1] * ak, -1.5, 1.5)], kw = fade * (k ? 0.45 * (1 - k / 5) : 1);
          for (let i = 0; i < 16; i++) R[i] = add(R[i], sc(col, glow(d2(PXY[i], pos), 0.22) * kw));
          if (k === 0 && pos[1] > 1.2) BXY.forEach((b, j) => { B[j] = Math.max(B[j], glow((b[0] - pos[0]) ** 2, 0.3) * (pos[1] - 1.2) / 0.3 * fade); });
        }
      }
      return out(R, B);
    },
  });
})(globalThis.OpenPadLights);
