// OpenPad light show: Ripple. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, idleAll, mix, padCol, add, sc, glow, d2, out, WHITE } = L.lib;
  L.register({
    id: "ripple", name: "Ripple", group: "Press",
    about: "Each hit sends a ring out across the pads and into the bars. Hold a pad and it keeps sending rings.",
    frame(t, inp) {
      const R = idleAll(inp, 0.08), B = [0, 0, 0, 0], LIFE = 1.6;
      for (const p of inp.presses) {
        const src = PXY[p.pad], col = mix(padCol(inp, p.pad), WHITE, 0.25), end = p.up ?? t;
        const first = Math.ceil(Math.max(0, t - LIFE - p.t) / 0.5);   // skip rings that have already faded
        for (let e = p.t + first * 0.5; e <= end + 1e-6; e += 0.5) {   // one ring now, then one every 0.5 s while held
          const a = t - e; if (a < 0 || a > LIFE) continue;
          const r = a * 4.2, fade = (1 - a / LIFE) ** 1.5;
          for (let i = 0; i < 16; i++) R[i] = add(R[i], sc(col, glow((Math.sqrt(d2(PXY[i], src)) - r) ** 2, 0.3) * fade));
          BXY.forEach((b, j) => { B[j] += glow((Math.sqrt(d2(b, src)) - r) ** 2, 0.3) * fade; });
        }
        if (p.up == null) R[p.pad] = add(R[p.pad], col);
      }
      return out(R, B.map((b, j) => Math.max(b, j + 1 === inp.bank.active ? 0.35 : 0.03)));
    },
  });
})(globalThis.OpenPadLights);
