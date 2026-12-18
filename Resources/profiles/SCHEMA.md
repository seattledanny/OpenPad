# Controller profile format

A profile is one JSON file that tells OpenPad how a MIDI controller talks: which messages its pads send, how it changes banks, which extra buttons it has, and how to light its LEDs. No code changes are needed for a new controller.

- Shipped profiles: `Resources/profiles/` in this repo (inside the app bundle).
- Your profiles: `~/Library/Application Support/OpenPad/profiles/`. A file there with the same `id` as a shipped one wins.
- Profiles load when OpenPad starts. Restart after adding or editing a file. (Learn controller reloads by itself.)
- A broken profile is skipped. The reason is in the log: `~/Library/Logs/OpenPad/`.
- A machine-readable version of these rules: [profile.schema.json](profile.schema.json).

Keys starting with `_` (like `_doc`) are comments. OpenPad ignores them.

## Top level

| Key | Required | Type | Meaning |
|---|---|---|---|
| `schema` | no | `1` | Format version. Always `1`. |
| `id` | yes | string | Unique id. Lower-case letters, digits and `-`, 1 to 41 characters, starting with a letter or digit (regex `^[a-z0-9][a-z0-9-]{0,40}$`). Name the file `<id>.json`. |
| `name` | no | string | Name shown in the app. Default: the id. |
| `maker` | no | string | Who makes it. |
| `learned` | no | bool | `true` = confirmed on real hardware. Learn controller sets it. |
| `match` | yes | list of strings | Parts of the MIDI port name. A port whose name contains any of these strings is this controller. At least one. |
| `grid` | yes | object | `{"rows": R, "cols": C}`, each 1-16, and R x C must be 16 or less. |
| `pads` | yes | list | Exactly R x C entries. See below. |
| `banks` | no | object | How banks work. Default: one bank. |
| `sides` | no | list | Extra buttons that are the same in every bank. Default: none. |
| `led` | no | object | How to light the pads. Default: no LED control. |
| `view` | no | object | How the controller is drawn on screen. |
| `outNotes` | no | `"grid"` or `"pad"` | Which notes go out on OpenPad Out. Default `"grid"`. |
| `verified` | no | bool | `true` = someone confirmed this file on the real controller. `false` shows **untested** in the app. Default: same as `learned`. |
| `sources` | no | list of strings | Links to the maker's MIDI chart or manual this file was written from. |
| `controls` | no | list | Knobs, faders, encoders and extra buttons. See below. What each one does is saved in your **mapping**, not here. |
| `kind`, `author`, `description` | no | string | `kind` is `"device"` in shared files. The others are shown in Browse. |

## pads

One entry per pad, in reading order: **top-left to bottom-right, as you hold the controller** (row by row). Each entry is the message the pad sends in bank 1:

```json
{"ch": 10, "note": 36}     // a note on channel 10
{"ch": 1, "cc": 20}        // or a CC
null                       // no pad here
```

- `ch` is the MIDI channel **1-16** (not 0-15).
- Give exactly one of `note` or `cc`, 0-127.
- No two pads may send the same message.
- At least one pad must not be `null`.

## banks

| Key | Type | Meaning |
|---|---|---|
| `mode` | `"noteOffset"`, `"app"` or `"none"` | See below. Default `"none"`. |
| `count` | 1-5 | Number of banks. Ignored for `none` (always 1). |
| `offset` | integer | `noteOffset` only, must be more than 0: how far the notes move per hardware bank. |
| `fwBank` | list | `noteOffset` only. `fwBank[n-1]` = which hardware bank is app bank n. Must list each of 1..count once. Leave it out for `[1, 2, 3, ...]`. |
| `select` | list | Messages the controller sends when you change bank on it. `{"ch": 4, "note": 3, "bank": 1}` (or `cc` instead of `note`). `bank` is the app bank. List them left to right as held; this is also the order of the bank bars on screen. |

The three modes:

- **`noteOffset`**: the controller has its own banks and sends different notes in each. App bank n, pad i sends `pads[i].note + offset x (fwBank[n-1] - 1)`. The highest pad note + `offset x (count - 1)` must stay at 127 or below.
- **`app`**: the controller sends the same notes in every bank. OpenPad keeps `count` banks and you switch them on screen, with a `select` message, or with a side button set to "next bank".
- **`none`**: one bank.

## sides

Buttons that are not part of the grid and do the same thing in every bank.

```json
{"key": "left-0", "ch": 4, "note": 23, "label": "Left 1"}
```

| Key | Meaning |
|---|---|
| `key` | Stable id. Your button settings are saved under it, so don't rename it later. |
| `ch` | Channel 1-16. |
| `note` or `cc` | One of them, 0-127. |
| `label` | Name shown in the app. Default: the key. |

What each button does (Shift, Stop all, Tap tempo, Next bank, or send MIDI to your DJ app) is saved in your settings, not in the profile.

## controls

Knobs, faders, encoders and buttons that are not grid pads or `sides`:

```json
{"key": "knob-1", "kind": "knob", "ch": 1, "cc": 70, "label": "K1"}
```

| Key | Meaning |
|---|---|
| `key` | Stable id, unique in the file. Mappings save under it. |
| `kind` | `knob`, `fader`, `encoder` or `button`. |
| `ch` | Channel 1-16. |
| `cc` or `note` | One of them, 0-127. Must not be the same message as a pad. |
| `label` | Name shown in the app. |

A mapping can set each control to: master volume, the volume of the last pad you hit, send MIDI on OpenPad Out, or nothing.

## led

| Key | Type | Used by | Meaning |
|---|---|---|---|
| `type` | `"mf3d"`, `"noteVelocity"`, `"none"` | all | LED protocol. Default `"none"`. |
| `ring` | bool | all | Only a ring around each pad lights. Changes how it's drawn. Default `false`. |
| `palette` | object | mf3d, noteVelocity | Color name to velocity, e.g. `{"off": 0, "red": 15}`. Names the app uses: `off`, `red`, `orange`, `amber`, `gold`, `lime`, `green`, `cyan`, `blue`, `purple`, `pink`, `white`. Leave out colors your controller can't show. |
| `colorCh` | 1-16 | mf3d | Channel for color messages. Default 3. |
| `brightCh` | 1-16 | mf3d | Channel for brightness messages. Default 4. |
| `bright` | object | mf3d | Brightness velocities `{"off": 18, "dim": 22, "bright": 33}` (these are the defaults). |
| `ch` | 1-16 or `"same"` | noteVelocity | Channel for LED messages. `"same"` or left out = each pad's own channel. |
| `offVelocity` | 0-127 | noteVelocity | Velocity that turns a pad off. Default 0. |
| `maxPerTick` | 4-512 | mf3d, noteVelocity | Most LED messages sent per 30 Hz tick while a light show runs. Default 48. Lower it if your controller drops LED messages. |

The types:

- **`noteVelocity`**: the most common kind. To light a pad, send its own note (or CC) back to the controller, and the velocity (or value) picks the color. Turning off sends `offVelocity`.
- **`mf3d`**: the Midi Fighter 3D way. A note-on on `colorCh` sets the color (velocity from `palette`), and a note-on on `brightCh` sets brightness (velocity from `bright`). Both use the pad's note.
- **`none`**: OpenPad can't light the pads. LED test and Color check are turned off for this controller.

Colors on a real controller often don't match their names. Use **Color check** in the app to fix them per device; that is saved in your settings, not in the profile.

## tilt

Optional. For controllers with a tilt sensor that sends CCs. The Lights tab uses it for its tilt shows.

| Key | Type | Meaning |
|---|---|---|
| `x` | `{"ch": 1-16, "cc": 0-127}` | Left/right tilt. Higher value = right side down. |
| `y` | `{"ch": 1-16, "cc": 0-127}` | Front/back tilt. Higher value = near side down. |
| `center` | 1-126 | CC value when the controller lies flat. Default 64. |

Without a `tilt` block, the tilt shows use the tilt pad on screen.

## view

| Key | Meaning |
|---|---|
| `kind` | `"grid"` (default) draws a plain grid. `"mf3d"` draws a Midi Fighter 3D. Use `"grid"` for anything else. |
| `glb`, `image` | Reserved. Use `null`. |

## outNotes

What OpenPad sends on its **OpenPad Out** port when a pad is hit, so you can map it in your DJ app.

- `"grid"` (default): note `36 + 16 x (bank - 1) + pad index` (pad index 0-15). Bank 1 = 36-51, bank 2 = 52-67, and so on.
- `"pad"`: the pad's own note plus `offset x (bank - 1)`. Used by the Midi Fighter 3D so old mappings keep working.

## Not supported yet

- More than 16 pads per bank, or more than 5 banks.
- Tilt is used only by the Lights tab. Knobs and faders do volume and MIDI only (no filter or FX yet).
- Pressure (aftertouch).

## Examples

- [mf3d.json](mf3d.json): everything (hardware banks, bank bars, side buttons, colored LEDs).
- [synido-tempopad.json](synido-tempopad.json): simple 4x4 grid, app banks, no LEDs.
- A worked example from a manual: [NEW-DEVICE.md](../../NEW-DEVICE.md).
