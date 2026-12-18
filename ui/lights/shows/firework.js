// OpenPad light show: Firework. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, idleAll, clamp, add, sc, mix, neighbours, hash, hsv, glow, d2, out, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "firework", name: "Firework", group: "Press",
    about: "Hold a pad to charge it: it flickers hotter and the bars fill up. Let go and it bursts. A longer hold makes a bigger burst.",
    frame(t, inp) {
      const R = idleAll(inp, 0.1), B = [0, 0, 0, 0];
      for (const p of inp.presses) {
        const src = PXY[p.pad], seed = p.t * 53.1 + p.pad;
        if (p.up == null) {                                      // charging
          const c = clamp((t - p.t) / 1.4), flick = 0.75 + 0.25 * Math.sin(t * 40 + seed);
          R[p.pad] = add(R[p.pad], sc(mix([1, 0.35, 0.05], WHITE, c * c), (0.3 + 0.7 * c) * flick));
          for (const nb of neighbours(p.pad)) R[nb] = add(R[nb], sc([1, 0.4, 0.05], 0.3 * c * flick));
          for (let j = 0; j < 4; j++) B[j] = Math.max(B[j], clamp(c * 4 - j));
          continue;
        }
        const c = clamp((p.up - p.t) / 1.4), a = t - p.up, life = 0.9 + c; if (a > life) continue;
        R[p.pad] = add(R[p.pad], sc(WHITE, exp(-a * 7) * (0.6 + 0.4 * c)));
        const K = 10;
        for (let k = 0; k < K; k++) {
          const ang = k / K * Math.PI * 2 + hash(seed, k) * 0.5, spd = (1.1 + 2.1 * c) * (0.7 + 0.6 * hash(seed, k + 20));
          const pos = [src[0] + Math.cos(ang) * spd * a, src[1] + Math.sin(ang) * spd * a + 1.6 * a * a];
          const fade = clamp(1 - a / life) ** 1.5, col = mix(hsv(hash(seed, k + 40)), WHITE, exp(-a * 6));
          for (let i = 0; i < 16; i++) R[i] = add(R[i], sc(col, glow(d2(PXY[i], pos), 0.28) * fade));
          BXY.forEach((b, j) => { B[j] = Math.max(B[j], glow(d2(b, pos), 0.4) * fade); });
        }
        for (let j = 0; j < 4; j++) B[j] = Math.max(B[j], exp(-a * 4) * c);
      }
      return out(R, B);
    },
  });
})(globalThis.OpenPadLights);
