# Add a new controller to OpenPad

OpenPad works with any MIDI pad controller once it has a **profile**: a small JSON file that says which messages the pads send, how banks work, and how to light the LEDs.

There are two ways to get one.

- **Learn controller (no typing).** In OpenPad, open **Controller → Learn** and press the pads when asked. Best when you have the controller in front of you.
- **Ask an AI (this page).** Give an AI chat (Claude, ChatGPT, Gemini, or any other) your controller's manual or MIDI implementation chart, plus the prompt below. It writes the profile for you. Best for LED colors, bank switching and other things that are hard to find by pressing buttons.

You can mix them: let the AI write a profile, then check it with Learn controller.

## Step 1: get the manual

Find your controller's user manual or **MIDI implementation chart** (search for "<your controller> MIDI implementation" or check the maker's download page). You need to know:

- which note or CC each pad sends, and on which MIDI channel,
- how banks or pages work (if it has them),
- any extra buttons,
- whether the computer can light the pads, and how (usually "send the same note back, velocity = color").

If the manual doesn't say, open **Controller → Learn** in OpenPad and press each pad: the wizard shows exactly what it sends.

## Step 2: copy this prompt into your AI

Paste everything in the box below, then attach or paste the manual.

````text
You are writing a controller profile for OpenPad, a free macOS sample launcher for MIDI pad controllers.
Read the attached manual / MIDI implementation chart and write ONE JSON profile that follows these rules exactly.
Reply with the JSON in a code block, then a short list of anything you had to guess.

RULES
- "schema": 1
- "id": lower-case letters, digits and "-" only, starts with a letter or digit, max 41 chars. Example: "acme-pad16".
- "name": the product name. "maker": the company.
- "learned": false and "verified": false (a human hasn't confirmed it on hardware yet).
- "sources": the links to the manual or MIDI chart you used.
- "controls": knobs, faders and encoders that aren't pads, if the controller has them (see Resources/profiles/SCHEMA.md).
- "match": list of strings that appear in the device's MIDI port name on macOS (usually the product name, e.g. ["Pad16", "ACME"]). At least one.
- "grid": {"rows": R, "cols": C}. R and C are 1-16 and R x C must be 16 or less.
- "pads": exactly R x C entries, in reading order: TOP-LEFT to BOTTOM-RIGHT, row by row, as the user holds the controller.
  Each entry is the message the pad sends in bank 1: {"ch": 1-16, "note": 0-127} or {"ch": 1-16, "cc": 0-127}, or null for no pad.
  MIDI channels are 1-16, NOT 0-15. No two pads may send the same message.
  Careful: many controllers number pads from the BOTTOM-left. The list must still start at the top-left.
- "banks": one of
  - {"mode": "none", "count": 1} : no banks.
  - {"mode": "app", "count": 1-5, "offset": 0, "select": []} : the controller sends the same notes in every bank (or has no banks); OpenPad switches banks itself. Use this when unsure.
  - {"mode": "noteOffset", "count": 1-5, "offset": N, "select": [...]} : the controller has hardware banks and each bank shifts every pad's note by N.
    Optional "fwBank": [..] maps app bank n to hardware bank fwBank[n-1] (a reordering of 1..count).
    The highest pad note + offset x (count - 1) must be 127 or less.
  - "select" (optional): messages the controller sends when its bank changes, left to right as held: {"ch": 1-16, "note" or "cc": 0-127, "bank": app bank 1-5}.
- "sides": list of extra buttons that are not pads (same in every bank): {"key": "side-0", "ch": 1-16, "note" or "cc": 0-127, "label": "short name"}. Use [] if none.
  Skip knobs, faders, encoders, touch strips and tilt: OpenPad does not use them yet.
- "led": one of
  - {"type": "none", "ring": false} : the computer can't light the pads, or the manual doesn't say how.
  - {"type": "noteVelocity", "ring": false, "ch": "same", "offVelocity": 0, "palette": {...}} :
    the pad lights when its own note (or CC) is sent back to the controller, and the velocity (or value) picks the color.
    "ch": "same" = use each pad's own channel, or a number 1-16 if the manual names a fixed LED channel.
    "offVelocity": velocity that turns the pad off (usually 0).
    "palette": color name -> velocity. Only these names: off, red, orange, amber, gold, lime, green, cyan, blue, purple, pink, white.
      Include "off". Leave out colors the device can't show. For one-color LEDs use {"off": 0, "white": 127}.
  - Do NOT use "type": "mf3d"; it is only for the DJ TechTools Midi Fighter 3D.
- "view": {"kind": "grid", "glb": null, "image": null}
- Leave out "outNotes" (the default is right for new controllers).
- No other keys. No comments inside the JSON.
````

## Step 3: check what the AI wrote

Quick checks before you try it:

- The number of `pads` entries is rows x cols.
- The first pad is the **top-left** one as you hold it.
- Channels are 1-16. If the manual says "channel 0", that is channel 1 here. "Channel 9 (0-based)" is channel 10.
- `id` is lower-case, no spaces.
- The full rules are in [Resources/profiles/SCHEMA.md](Resources/profiles/SCHEMA.md). There is also a JSON Schema at [Resources/profiles/profile.schema.json](Resources/profiles/profile.schema.json) that most editors (and many AIs) can check against.

## Step 4: try it

1. Save the JSON as `<id>.json` (for example `acme-pad16.json`) in:
   `~/Library/Application Support/OpenPad/profiles/`
   (In Finder: **Go → Go to Folder…** and paste the path. Make the `profiles` folder if it isn't there.)
2. Quit and reopen OpenPad.
3. Plug in the controller. Open the **Controller** menu and add it if it isn't picked up by itself.
4. Press each pad. The matching pad should flash on screen. If a pad lights up in the wrong place, the order in `pads` is off.
5. If you set `led`, run **LED test**, then **Color check** to fix colors that look wrong.

If the controller doesn't show up at all, check the log in `~/Library/Logs/OpenPad/`. A profile with a mistake is skipped, and the log says why (for example `pads: need 16 (rows x cols), got 15`). Also check that one of your `match` strings is really part of the port name (Learn controller's first step lists every MIDI port).

## Worked example

A made-up "ACME Pad16": a 4x4 pad controller. The manual says:

> Pads send notes C1 to D#2 (36-51) on MIDI channel 10. Pad 1 is bottom-left, numbered left to right, bottom to top. The pad LEDs are not controllable from the host. There is no bank button.

So:

- Bottom row (as held) = 36, 37, 38, 39. Top row = 48, 49, 50, 51.
- The list starts top-left, so: 48-51, then 44-47, then 40-43, then 36-39.
- Channel 10 (it's already 1-16 style).
- No hardware banks: use `app` mode so you still get 4 banks, switched in OpenPad.
- No LED control: `"type": "none"`.

```json
{
  "schema": 1,
  "id": "acme-pad16",
  "name": "ACME Pad16",
  "maker": "ACME",
  "learned": false,
  "match": ["Pad16"],
  "grid": { "rows": 4, "cols": 4 },
  "pads": [
    { "ch": 10, "note": 48 }, { "ch": 10, "note": 49 }, { "ch": 10, "note": 50 }, { "ch": 10, "note": 51 },
    { "ch": 10, "note": 44 }, { "ch": 10, "note": 45 }, { "ch": 10, "note": 46 }, { "ch": 10, "note": 47 },
    { "ch": 10, "note": 40 }, { "ch": 10, "note": 41 }, { "ch": 10, "note": 42 }, { "ch": 10, "note": 43 },
    { "ch": 10, "note": 36 }, { "ch": 10, "note": 37 }, { "ch": 10, "note": 38 }, { "ch": 10, "note": 39 }
  ],
  "banks": { "mode": "app", "count": 4, "offset": 0, "select": [] },
  "sides": [],
  "led": { "type": "none", "ring": false },
  "view": { "kind": "grid", "glb": null, "image": null }
}
```

If the same controller could light its pads ("send the pad's note back on channel 10; velocity 1 = red, 2 = green, 3 = blue, 0 = off"), the `led` block would be:

```json
"led": {
  "type": "noteVelocity",
  "ring": false,
  "ch": "same",
  "offVelocity": 0,
  "palette": { "off": 0, "red": 1, "green": 2, "blue": 3 }
}
```

For a full example with hardware banks, side buttons and colored LEDs, see [Resources/profiles/mf3d.json](Resources/profiles/mf3d.json).

## Step 5: share it

If your profile works, please send it in so others with the same controller get it out of the box.

1. Set `"learned": true` and `"verified": true` once you've checked every pad on real hardware.
2. Fork [seattledanny/OpenPad](https://github.com/seattledanny/OpenPad) on GitHub.
3. Add your file to `Resources/profiles/<id>.json`.
4. Open a pull request. Say which controller and firmware version you tested, and what works (pads, banks, lights).

See [CONTRIBUTING.md](CONTRIBUTING.md) for more.
