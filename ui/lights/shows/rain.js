// OpenPad light show: Rain-In. GPL-3.0-or-later.
(function (L) {
  const { blank, hash, glow, add, sc, idle, padCol, mix, barsIdle, out, RAIN, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "rain", name: "Rain-In", group: "Startup", len: 3.4,
    about: "Drops fall down each column and stack up from the bottom. Each one lands with a splash in its bank colour.",
    frame(t, inp) {
      const R = blank(); let landed = 0;
      for (let c = 0; c < 4; c++) for (let k = 0; k < 4; k++) {
        const row = 3 - k, land = 0.25 + k * 0.5 + hash(c, k) * 0.4, start = land - (row + 1) / 9;
        if (t >= start && t < land) {                       // the falling drop + a short tail
          const y = -1 + (t - start) * 9;
          for (let r = 0; r <= row; r++) {
            const w = r <= y ? Math.max(glow((r - y) ** 2, 0.35), exp(-(y - r) * 2.2) * 0.35) : glow((r - y) ** 2, 0.35);
            R[r * 4 + c] = add(R[r * 4 + c], sc(RAIN, 0.9 * w));
          }
        }
        if (t >= land) {                                    // landed: white flash, bright bank colour, then idle
          landed++;
          const a = t - land, p = row * 4 + c;
          const col = add(idle(inp, p), sc(inp.bank.pads[p] ? padCol(inp, p) : RAIN, 0.6 * exp(-a * 2.5)));
          R[p] = add(R[p], mix(col, WHITE, exp(-a * 7)));
          for (const n of [p - 1, p + 1]) if (n >> 2 === row && n >= 0) R[n] = add(R[n], sc(RAIN, 0.35 * exp(-a * 8)));  // splash
        }
      }
      const bars = t < 3.0 ? [0, 1, 2, 3].map(j => landed / 16 > j / 4 ? 0.7 : 0.03) : barsIdle(inp);
      return out(R, bars);
    },
  });
})(globalThis.OpenPadLights);
