# Write a light show

A light show is one small JavaScript file in `ui/lights/shows/`. OpenPad calls its `frame` function about 30 times a second and sends the result to your controller's LEDs.

## Add a show

1. Make `ui/lights/shows/my-show.js` (see the example below).
2. Add `"my-show.js"` to the list in `ui/lights/shows/_list.js`.
3. Run `node tools/lights-test.js` and check it ends with `0 failed`.

## The show object

```js
OpenPadLights.register({
  id: "my-show",          // lowercase letters, digits, dashes; unique
  name: "My Show",        // shown in the Lights tab
  group: "Press",         // "Startup" | "Press" | "Tilt" | "Beat"
  len: 3.0,               // seconds; required for Startup shows (they play once)
  needs: ["tilt"],        // optional: "tilt" and/or "beat"
  about: "One or two plain sentences.",
  frame(t, inp, st) { ... return { rings, bars }; },
});
```

## frame(t, inp, st)

- `t`: seconds since the show started.
- `inp`: what is happening right now.
  - `presses`: `[{ pad, t, up }]`. `t` = press time, `up` = release time, or `null` while held. Same clock as `t`.
  - `tilt`: `{ x, y }`, each -1..1. `x > 0` = right side down, `y > 0` = near side down.
  - `shakes`: `[{ t, power }]`, power 0..1.
  - `bpm`, `beatT0`: a beat lands at `beatT0 + n * 60 / bpm`.
  - `bank`: `{ pads, active }`. `pads` = 16 x `[r, g, b]` (0..1) or `null` for an empty pad. `active` = bank 1..4.
  - `dt`: seconds since the last frame.
  - `level`: music output level 0..1 (you may ignore it).
- `st`: an empty object the first frame, then kept between frames. Use it for memory (physics, trails).

## What you return

- `rings`: 16 x `[r, g, b]`, each 0..1, on a 4 x 4 grid. Pad 0 = top-left, then row by row (pad 3 = top-right, pad 12 = bottom-left).
- `bars`: 4 levels 0..1, left to right = bank 1-4.

Controllers with more pads get the same 4 x 4 picture scaled up to fit. Controllers with fewer LEDs or colours show the closest match.

Wrap your result in `out(rings, bars)` from the helpers. It clamps everything into 0..1 for you.

## Helpers (`OpenPadLights.lib`)

- Grid: `PXY` (pad positions, -1.5..1.5), `BXY` (bar positions), `neighbours(i)`, `SPIRAL`, `OUTER`, `INNER`.
- Colour: `hsv(h, s, v)`, `hueOf(rgb)`, `sc(c, k)` scale, `add(a, b)`, `mix(a, b, k)`, `WHITE`, `RED`, `RAIN`, `ICE`.
- Shape: `glow(dist2, width)`, `d2(a, b)` squared distance, `segDist(p, a, b)`, `fold(v, lo, hi)` bounce.
- Numbers: `clamp(v, a, b)`, `fract(v)`, `hash(a, b)` (repeatable 0..1 "random").
- Bank: `padCol(inp, i)`, `idle(inp, i, k)`, `idleAll(inp, k)` (dim bank colours), `barsIdle(inp)`.
- Output: `blank()`, `out(rings, bars)`, `fit(rings)`.

## Rules

- Pure: the picture depends only on `t`, `inp` and `st`. Use `hash()`, never `Math.random()`.
- No DOM, no network, no timers, no `Date`.
- Fast: under 1 ms a frame.
- Plain script, no `import` / `export` (the app loads it with a `<script>` tag).

## Example

```js
// Flash: every hit flashes the pad white, fading into its bank colour.
(function (L) {
  const { idleAll, add, mix, padCol, out, WHITE, barsIdle } = L.lib;
  L.register({
    id: "flash", name: "Flash", group: "Press",
    about: "Each hit flashes the pad white, then fades to its colour.",
    frame(t, inp) {
      const R = idleAll(inp, 0.1);
      for (const p of inp.presses) {
        const a = t - p.t, k = Math.exp(-a * 4);
        R[p.pad] = add(R[p.pad], mix(padCol(inp, p.pad), WHITE, k));
      }
      return out(R, barsIdle(inp));
    },
  });
})(globalThis.OpenPadLights);
```
