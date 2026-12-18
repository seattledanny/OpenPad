// OpenPad light show: Chain Reaction. GPL-3.0-or-later.
(function (L) {
  const { neighbours, hash, idleAll, barsIdle, padCol, hsv, hueOf, add, mix, sc, out, WHITE } = L.lib, exp = Math.exp;
  // the snake's route for one press: 12 steps, pad to neighbouring pad, avoiding its last 5 pads when it can
  function chainPath(p) {
    const path = [p.pad], seed = p.t * 977 + p.pad; let cur = p.pad;
    for (let s = 1; s < 12; s++) {
      const nb = neighbours(cur), fresh = nb.filter(n => !path.slice(-5).includes(n)), pool = fresh.length ? fresh : nb;
      cur = pool[Math.floor(hash(seed, s) * pool.length)]; path.push(cur);
    }
    return path;
  }
  L.register({
    id: "chain", name: "Chain Reaction", group: "Press",
    about: "A hit sets off a snake that runs from pad to pad, changing colour as it goes. If it reaches the bottom row, the bar under it lights up.",
    frame(t, inp) {
      const R = idleAll(inp, 0.12), B = barsIdle(inp).map(b => b * 0.35), STEP = 0.075;
      for (const p of inp.presses) {
        if (t - p.t > 12 * STEP + 1.2) continue;
        const base = padCol(inp, p.pad);
        chainPath(p).forEach((pad, s) => {
          const a = t - (p.t + s * STEP); if (a < 0) return;
          const col = s === 0 ? base : hsv(hueOf(base) + s * 0.06);
          const w = exp(-a * 5) * (1 - s / 16);
          R[pad] = add(R[pad], mix(sc(col, w), sc(WHITE, w), exp(-a * 20) * 0.6));
          if (pad >> 2 === 3) B[pad & 3] = Math.max(B[pad & 3], w);
        });
      }
      return out(R, B);
    },
  });
})(globalThis.OpenPadLights);
