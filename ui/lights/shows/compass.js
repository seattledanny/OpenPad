// OpenPad light show: Colour Compass. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, clamp, hsv, glow, out } = L.lib;
  L.register({
    id: "compass", name: "Colour Compass", group: "Tilt", needs: ["tilt"],
    about: "The way you tilt picks the colour, and how far you tilt sets how strong it is. The downhill side glows brighter. The bars act like a spirit-level bubble.",
    frame(t, inp) {
      const { x: gx, y: gy } = inp.tilt, mag = Math.min(1, Math.hypot(gx, gy)), ang = Math.atan2(gy, gx);
      const len = Math.hypot(gx, gy), dir = len > 1e-3 ? [gx / len, gy / len] : [0, 0];
      const R = PXY.map(([x, y]) => {
        const down = clamp((x * dir[0] + y * dir[1]) / 2.2, -1, 1);            // -1 uphill .. +1 downhill
        const hue = ang / (Math.PI * 2) + down * 0.06;
        const v = mag < 0.05 ? 0.25 + 0.08 * Math.sin(t * 2 + x + y) : 0.12 + 0.88 * Math.min(1, mag * 1.4) * (0.5 + 0.5 * down) ** 1.6;
        return hsv(hue, 0.2 + 0.8 * mag, v);
      });
      const bub = clamp(-gx * 1.9, -1.8, 1.8);                    // bubble floats uphill
      return out(R, BXY.map(([x]) => 0.04 + glow((x - bub) ** 2, 0.25)));
    },
  });
})(globalThis.OpenPadLights);
