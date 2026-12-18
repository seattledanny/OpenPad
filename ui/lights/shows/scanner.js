// OpenPad light show: Scanner. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, clamp, glow, mix, sc, add, blank, idle, barsIdle, out, RED, WHITE } = L.lib;
  L.register({
    id: "scanner", name: "Scanner", group: "Startup", len: 3.0,
    about: "A red scanner beam sweeps the pads and the bars, back and forth. The last pass wipes the bank colours in behind it.",
    frame(t, inp) {
      const SW = 0.5, N = 5, END = SW * N;
      const xAt = tt => { const s = Math.min(N - 1, Math.floor(tt / SW)), u = clamp(tt / SW - s); return s % 2 === 0 ? -2.3 + 4.6 * u : 2.3 - 4.6 * u; };
      const beam = (x, row) => {
        let lvl = 0, head = 0;
        for (let k = 0; k < 8; k++) {
          const tt = t - k * 0.035 - row * 0.025; if (tt < 0 || tt > END) continue;
          const w = glow((x - xAt(tt)) ** 2, 0.12) * (k === 0 ? 1 : 0.55 * (1 - k / 8));
          lvl = Math.max(lvl, w); if (k === 0) head = w;
        }
        return mix(sc(RED, lvl), WHITE, 0.3 * head * head);
      };
      const R = blank();
      for (let i = 0; i < 16; i++) {
        const [x, y] = PXY[i], row = y + 1.5;
        let base = [0, 0, 0];
        if (t >= END || (t > SW * (N - 1) && x < xAt(t) - 0.25)) base = idle(inp, i);   // last pass wipes the bank in
        R[i] = add(base, t < END + 0.3 ? beam(x, row) : [0, 0, 0]);
      }
      const bars = t >= END + 0.2 ? barsIdle(inp) : BXY.map(([x]) => Math.max(...beam(x, 4)));
      return out(R, bars);
    },
  });
})(globalThis.OpenPadLights);
