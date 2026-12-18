// OpenPad light show: Shake Sparkle. GPL-3.0-or-later.
(function (L) {
  const { PXY, hash, sc, add, mix, hsv, out, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "sparkle", name: "Shake Sparkle", group: "Tilt", needs: ["tilt"],
    about: "Quiet starlight twinkles. Shake the controller (or drag fast on the tilt pad) and it bursts into coloured sparkles. A harder shake makes more.",
    frame(t, inp) {
      const R = PXY.map((_, i) => sc([0.55, 0.7, 1], 0.25 * Math.max(0, Math.sin(t * 1.3 + hash(i) * 6.28)) ** 8));
      let B = [0.03, 0.03, 0.03, 0.03];
      inp.shakes.forEach((s, k) => {
        const a = t - s.t; if (a < 0 || a > 1.6) return;
        for (let i = 0; i < 16; i++) {
          if (hash(s.t * 13.3 + k, i) > 0.35 + 0.6 * s.power) continue;
          const del = hash(s.t, i + 50) * 0.25, aa = a - del; if (aa < 0) continue;
          const flick = 0.7 + 0.3 * Math.sin(aa * 50 + i);
          R[i] = add(R[i], sc(mix(hsv(hash(s.t + 1.7, i)), WHITE, exp(-aa * 12)), exp(-aa * 3.2) * flick));
        }
        B = B.map((b, j) => Math.max(b, s.power * exp(-(a - j * 0.04) * 5) * (a > j * 0.04 ? 1 : 0)));
      });
      return out(R, B);
    },
  });
})(globalThis.OpenPadLights);
