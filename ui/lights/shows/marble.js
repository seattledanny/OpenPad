// OpenPad light show: Marble. GPL-3.0-or-later.
(function (L) {
  const { PXY, BXY, hash, glow, blank, add, sc, mix, d2, out, WHITE } = L.lib, exp = Math.exp;
  L.register({
    id: "marble", name: "Marble", group: "Tilt", needs: ["tilt"],
    about: "A gold marble rolls around the grid. Tilt to roll it. It flashes the edge when it hits a wall. Hit a pad near it to kick it away.",
    frame(t, inp, st) {
      st.p ??= [0, 0]; st.v ??= [0, 0]; st.hits ??= []; st.trail ??= []; st.seen ??= 0; st.tt ??= 0;
      const dt = Math.min(inp.dt || 0.016, 0.05);
      for (const p of inp.presses) if (p.t > st.seen) {          // a hit near the marble kicks it
        st.seen = p.t; const s = PXY[p.pad], dx = st.p[0] - s[0], dy = st.p[1] - s[1], d = Math.hypot(dx, dy);
        if (d < 1.8) { const k = 7 * (1 - d / 1.8) + 2; st.v[0] += (d ? dx / d : hash(t) - 0.5) * k; st.v[1] += (d ? dy / d : hash(t, 1) - 0.5) * k; }
      }
      for (let k = 0; k < 2; k++) {
        st.v[k] += (k ? inp.tilt.y : inp.tilt.x) * 16 * dt; st.v[k] *= 1 - 0.6 * dt; st.p[k] += st.v[k] * dt;
        if (Math.abs(st.p[k]) > 1.5) {
          const pw = Math.min(1, Math.abs(st.v[k]) / 6);
          if (pw > 0.08) st.hits.push({ t, pos: [...st.p], pw, axis: k });
          st.p[k] = Math.sign(st.p[k]) * 1.5; st.v[k] *= -0.55;
        }
      }
      if (t - st.tt > 0.03) { st.tt = t; st.trail.unshift([...st.p]); st.trail.length = Math.min(st.trail.length, 7); }
      st.hits = st.hits.filter(h => t - h.t < 0.6);
      const R = blank(), B = BXY.map(([x]) => 0.08 * glow((x - st.p[0]) ** 2, 0.4)), GOLD = [1, 0.8, 0.35];
      for (let i = 0; i < 16; i++) {
        R[i] = add(R[i], sc(mix(GOLD, WHITE, 0.35), glow(d2(PXY[i], st.p), 0.3)));
        st.trail.forEach((q, k) => { R[i] = add(R[i], sc(GOLD, 0.3 * (1 - k / 7) * glow(d2(PXY[i], q), 0.25))); });
        for (const h of st.hits) R[i] = add(R[i], sc([1, 0.35, 0.05], h.pw * exp(-(t - h.t) * 7) * glow(d2(PXY[i], h.pos), 0.8)));
      }
      for (const h of st.hits) if (h.axis === 1 && h.pos[1] > 0) BXY.forEach((b, j) => { B[j] = Math.max(B[j], h.pw * exp(-(t - h.t) * 6) * glow((b[0] - h.pos[0]) ** 2, 0.5)); });
      return out(R, B);
    },
  });
})(globalThis.OpenPadLights);
