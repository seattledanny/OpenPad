// OpenPad light show: Paint & Fade. GPL-3.0-or-later.
(function (L) {
  const { idleAll, blank, hsv, sc, add, neighbours, clamp, out } = L.lib, exp = Math.exp;
  L.register({
    id: "paint", name: "Paint & Fade", group: "Press",
    about: "Each hit paints the pad a new colour that bleeds into its neighbours, then slowly dries out. Hold a pad and its colour keeps changing.",
    frame(t, inp) {
      const R = idleAll(inp, 0.06), BLEED = blank(); let wet = 0;
      inp.presses.forEach((p, n) => {
        const held = p.up == null, hue = 0.02 + n * 0.137 + ((held ? t : p.up) - p.t) * 0.35;
        const lvl = held ? 1 : exp(-(t - p.up) * 0.55); if (lvl < 0.01) return;
        const col = sc(hsv(hue), lvl);
        R[p.pad] = col;                                          // newest paint on a pad wins
        for (const nb of neighbours(p.pad)) BLEED[nb] = add(BLEED[nb], sc(col, 0.22 * clamp((t - p.t) * 4)));
        wet += lvl;
      });
      return out(R.map((c, i) => add(c, BLEED[i])), [0, 1, 2, 3].map(j => clamp(wet / 2 - j)));
    },
  });
})(globalThis.OpenPadLights);
