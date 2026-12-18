// OpenPad light show: Heartbeat. GPL-3.0-or-later.
(function (L) {
  const { PXY, clamp, sc, add, mix, blank, idle, padCol, barsIdle, out, RED, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "heartbeat", name: "Heartbeat", group: "Startup", len: 3.4,
    about: "Three red lub-dub beats pulse out from the middle. On the last one the bank colours bloom out and stay.",
    frame(t, inp) {
      const BEATS = [0.25, 1.0, 1.65], AMP = [0.55, 0.8, 1], TF = 1.85;
      const pulse = tt => BEATS.reduce((s, b, k) => s + AMP[k] * ((tt >= b ? exp(-(tt - b) * 10) : 0) + 0.65 * (tt >= b + 0.2 ? exp(-(tt - b - 0.2) * 10) : 0)), 0);
      const R = blank();
      for (let i = 0; i < 16; i++) {
        const d = Math.hypot(...PXY[i]), tt = t - d * 0.07;
        let c = sc(RED, (0.04 + pulse(tt)) * (1 - d * 0.14));
        const tb = TF + d * 0.12;
        if (t > tb) {                                   // bloom into the bank colours from the centre out
          const a = t - tb, k = clamp(a * 3);
          c = add(sc(c, 1 - k), mix(add(idle(inp, i), sc(inp.bank.pads[i] ? padCol(inp, i) : [0, 0, 0], 0.8 * exp(-a * 2.2))), WHITE, 0.5 * exp(-a * 10)));
        }
        R[i] = c;
      }
      const bars = t > TF + 0.6 ? barsIdle(inp) : [0, 0, 0, 0].map(() => 0.05 + pulse(t - 0.25));
      return out(R, bars);
    },
  });
})(globalThis.OpenPadLights);
