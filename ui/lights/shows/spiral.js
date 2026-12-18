// OpenPad light show: Spiral Boot. GPL-3.0-or-later.
(function (L) {
  const { SPIRAL, blank, mix, sc, hsv, idle, barsIdle, out, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "spiral", name: "Spiral Boot", group: "Startup", len: 3.2,
    about: "A rainbow spirals in from the corner and spins. Then it flashes white back out and settles on the bank colours.",
    frame(t, inp) {
      const R = blank();
      SPIRAL.forEach((p, k) => {
        const tOn = 0.1 + k * 0.08, tBack = 1.85 + (15 - k) * 0.045;
        if (t >= tOn) {
          const lvl = 0.45 + 0.55 * exp(-(t - tOn) * 5);
          R[p] = mix(sc(hsv(k / 16 - t * 0.35), lvl), WHITE, exp(-(t - tOn) * 14));
        }
        if (t >= tBack) R[p] = mix(idle(inp, p), WHITE, exp(-(t - tBack) * 4.5));
      });
      const bars = t < 1.4 ? [0, 0, 0, 0] : t < 2.75 ? [0, 1, 2, 3].map(j => t > 1.4 + j * 0.12 ? 1 : 0) : barsIdle(inp);
      return out(R, bars);
    },
  });
})(globalThis.OpenPadLights);
