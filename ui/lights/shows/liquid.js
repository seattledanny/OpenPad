// OpenPad light show: Liquid. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, clamp, add, sc, out } = L.lib;
  L.register({
    id: "liquid", name: "Liquid", group: "Tilt", needs: ["tilt"],
    about: "The grid holds a pool of glowing water. Tilt it and the water runs downhill and sloshes. Tip it toward you and it pours into the bars.",
    frame(t, inp, st) {
      st.g ??= [0, 0]; st.gv ??= [0, 0];
      const dt = Math.min(inp.dt || 0.016, 0.05);
      for (let k = 0; k < 2; k++) {                               // springy gravity = slosh
        const tgt = k ? inp.tilt.y : inp.tilt.x, acc = (tgt - st.g[k]) * 50 - st.gv[k] * 5;
        st.gv[k] += acc * dt; st.g[k] += st.gv[k] * dt;
      }
      const cells = [...PXY, ...BXY], wob = Math.min(1, Math.hypot(...st.gv));
      const h = cells.map(([x, y]) => -(x * st.g[0] + y * st.g[1]) * 1.4 + Math.sin(t * 5 + x * 2.2 + y * 1.3) * 0.15 * wob);
      const fill = lvl => h.map(v => clamp((lvl - v) / 0.6 + 0.5));
      let lo = -8, hi = 8;                                        // find the water line that holds 8.5 cells of water
      for (let k = 0; k < 30; k++) { const m = (lo + hi) / 2; (fill(m).reduce((a, b) => a + b, 0) > 8.5 ? hi = m : lo = m); }
      const f = fill((lo + hi) / 2);
      const col = f.map((v, i) => {
        const edge = 1 - Math.abs(2 * v - 1);
        return add(sc([0, 0.32, 1], v * 0.8), sc([0.2, 0.95, 1], edge * 0.5 * (0.7 + 0.3 * Math.sin(t * 7 + i * 1.7))));
      });
      return out(col.slice(0, 16), f.slice(16).map(v => v * 0.95));
    },
  });
})(globalThis.OpenPadLights);
