# OpenPad

A free, open-source sample and loop launcher for any MIDI pad controller. For macOS 14 and later.

Load sounds onto your pads, hit them live, and keep loops locked to the beat of your DJ software. OpenPad works next to Serato, djay Pro, SoundSwitch and anything else that speaks MIDI or Ableton Link.

![Perform view](docs/screenshots/perform.png)

## What it does

- **Pads and banks.** Up to 16 pads per bank, up to 5 banks per controller, up to 2 controllers at once.
- **One-shots and loops.** Loops start on the bar and stay in time. Tempo comes from Ableton Link or djay Pro, and Rubber Band stretches loops to match without changing pitch.
- **Loop editor and slicer.** Trim a loop, set its length in bars, or slice it across the pads.
- **Phrases.** A bar counter and phrase ring show where you are in the track.
- **Sound library.** Search your sounds by name, folder and tags, with your own search shortcuts. Optional auto-tagging (see below).
- **Learn controller.** Teach OpenPad a new controller by pressing its pads. No code needed.
- **Color check.** For controllers with colored LEDs, match the colors on screen to what the pads really show.
- **Lights.** 15 light shows for your pads: startup shows, shows that react to your hits, tilt shows and a beat show. Pick speed, brightness and colors. They play on screen and on controllers with LEDs, and your pads keep working.
- **Save and load.** Save what's on your pads as a **layout** and what the side buttons and knobs do as a **mapping**. Switch between them from **Save / Load** (⌘S saves). Plug a controller in and its last mapping loads by itself (OpenPad asks first if you have unsaved changes).
- **Share.** Export any layout, mapping or controller file as one `.openpad` file and send it to anyone. Opening one shows which sounds matched your library and which are missing, so you can pick files for the missing pads. Sounds stay out of the file unless you tick **Include sounds** (only for sounds you made or have the rights to share).
- **Community.** Browse layouts, mappings and controller files other people shared on GitHub, and add them with one click. **Share to community** opens GitHub in your browser with your file filled in. No login inside OpenPad.
- **Verified and untested controllers.** Controller files built from a maker's MIDI chart are marked **untested** until someone checks them on real hardware. A 2-minute check and **Works on my device** mark yours as working. Controller files from other people always come in as untested, after you say yes, and never replace one you have.
- **MIDI out to your DJ app.** Pads and side buttons can also send MIDI to your DJ or lighting software.

| Load sounds | Learn a controller |
|---|---|
| ![Load view](docs/screenshots/load.png) | ![Learn controller](docs/screenshots/learn.png) |

## Install

Signed and notarized builds will be on the [Releases page](https://github.com/seattledanny/OpenPad/releases) (coming soon). Download the zip, unzip it, and drag **OpenPad.app** to Applications.

Until then, build it from source (below).

## Supported controllers

OpenPad works with any controller that sends MIDI notes or CCs from its pads. Each controller is described by a small JSON **profile** in `Resources/profiles/`.

| Controller | Status |
|---|---|
| DJ TechTools Midi Fighter 3D | Full support: 4x4 grid, 4 banks, bank bars, 6 side buttons, colored LED rings |
| Synido TempoPAD | Starter profile, not yet confirmed on real hardware. Run Learn controller to make your own |
| Novation Launchpad Mini mk3, Launchpad X, Launchpad Pro mk3, Launchpad mk2, Launchpad S | **Untested** starter files from Novation's MIDI guides. Uses a 4x4 part of the grid for now |
| Akai APC mini mk2 | **Untested** starter file from Akai's MIDI guide. Bottom-left 4x4, faders as knobs |
| DJ TechTools Midi Fighter Twister, Midi Fighter Spectra | **Untested** starter files from DJ TechTools' user guides |
| Anything else | Use **Learn controller** in the app, or write a profile (see [NEW-DEVICE.md](NEW-DEVICE.md)) |

"Untested" means nobody has tried that file on the real controller yet. If you have one, try it and tell us (see [CONTRIBUTING.md](CONTRIBUTING.md)).

Controllers without side buttons, LED control or hardware banks just don't show those controls. Tilt and other motion sensors are not supported yet.

## Add a new controller

Two ways:

1. **Learn controller** (easiest). Open the **Controller** menu, pick **Learn**, and follow the steps: pick the MIDI port, set the grid size, press each pad, then banks, side buttons and lights. OpenPad saves the profile for you.
2. **Write a profile.** Give [NEW-DEVICE.md](NEW-DEVICE.md) and your controller's manual (or its MIDI implementation chart) to any AI chat. It will write the profile JSON for you. Put the file in `~/Library/Application Support/OpenPad/profiles/` and restart OpenPad.

The format is in [Resources/profiles/SCHEMA.md](Resources/profiles/SCHEMA.md). If you make a profile that works, please send it in (see [CONTRIBUTING.md](CONTRIBUTING.md)).

## Connect to your DJ software

### MIDI

OpenPad makes two virtual MIDI ports:

- **OpenPad Out**: map it in Serato, djay, SoundSwitch or any other app. Pads, side buttons and light pads send notes here.
- **OpenPad In**: your DJ app can send notes back, so pads light up when that control is on in the app.

By default pads send on channel 1, light pads on channel 2 and side buttons on channel 3. A second controller is shifted up by 3 channels.

### Tempo sync: Ableton Link

Turn on Link in your DJ app (Serato, djay Pro, Rekordbox, Traktor and many others support it). OpenPad joins the Link session on your Mac and your network and follows its tempo and bar.

### Tempo sync: djay Pro OSC

djay Pro can send its deck positions over OSC. This gives OpenPad the bar and phrase of the playing track, not just the tempo.

1. In djay Pro, open **Settings → Advanced** and turn on **Enable OSC**.
2. Set the IP to `127.0.0.1` and the port to `10000` (OpenPad's default).
3. In OpenPad, click the sync box and pick **djay OSC** or **Auto**. Auto uses djay when its OSC is arriving and falls back to Link when it stops.

If port 10000 is busy, pick another port (1024-65535) in OpenPad's sync settings and use the same port in djay.

## Your files

| What | Where |
|---|---|
| Settings | `~/Library/Application Support/OpenPad/config.json` |
| Your controller profiles | `~/Library/Application Support/OpenPad/profiles/` and `devices/` |
| Saved mappings and layouts | `~/Library/Application Support/OpenPad/mappings/` and `layouts/` |
| Deleted saves (get them back by hand) | `~/Library/Application Support/OpenPad/trash/` |
| Sounds that came inside a `.openpad` file | `Imported/` in your sound library |
| Logs | `~/Library/Logs/OpenPad/` |
| Sound library (default) | `~/Music/OpenPad Sounds` |

**Your own search shortcuts.** OpenPad knows a few generic shortcuts (`horn` = air horn, `clap` = applause). Add your own in the `"aliases"` part of `_tags.json` in your sound library folder, for example `"aliases": {"bb": "big band", "hb": "happy birthday"}`. Yours win over the built-in ones.

If the sound folder is empty or missing, OpenPad uses its built-in placeholder sounds (simple synth sounds made by `tools/make_placeholders.py`). You can point the library at any folder.

Early testers: on first run OpenPad copies your old `~/Library/Application Support/MF3D` folder if it finds one, so your setup carries over.

## Auto-tagging (optional)

OpenPad can send new sounds to a tagging service that listens to them and suggests a name, type and tags. It is **off by default** and nothing leaves your Mac unless you turn it on.

The service is not included in the app. You run it yourself with `tools/openpad-tagger` (default address `http://127.0.0.1:8187`). It uses your own Whisper for speech, and by default your own Anthropic API key (billed to you). Using your Claude subscription through the Claude Code CLI is an opt-in option, for your own personal use under your plan's terms. See [tools/openpad-tagger/README.md](tools/openpad-tagger/README.md).

There is no switch in the app yet. To turn it on, quit OpenPad, add this to `~/Library/Application Support/OpenPad/config.json`, and start OpenPad again:

```json
"autotag": {
  "enabled": true,
  "url": "http://127.0.0.1:8187",
  "token": "<the contents of ~/.config/openpad-tagger/token>"
}
```

## Build from source

You need macOS 14+ and the Xcode Command Line Tools (Swift 5.9 or newer). Full Xcode is not needed.

```bash
xcode-select --install          # if you don't have the tools yet
git clone https://github.com/seattledanny/OpenPad.git
cd OpenPad
swift build -c release
bash tools/build-app.sh         # builds, tests, and makes dist/OpenPad.app
```

`build-app.sh` signs the app ad-hoc, which is fine for your own Mac. To sign with your own Developer ID:

```bash
OPENPAD_SIGN_ID="Developer ID Application: Your Name (TEAMID)" bash tools/build-app.sh
```

### Tests

```bash
.build/release/openpad-test           # all engine checks (headless, uses virtual MIDI ports)
.build/release/openpad-test ga        # tag file read/write
.build/release/openpad-test gc        # auto-tag client
.build/release/openpad-test g         # engine + test sound library (live tagger part: OPENPAD_G_LIVE=1)
.build/release/openpad-test h         # saved mappings / layouts, .openpad export + import
.build/release/openpad-test he        # Save / Load screens' engine side: unsaved changes, auto-load, community
.build/release/openpad-test l         # Lights
node tools/search-test.js             # library search rules
node tools/lights-test.js             # light shows
```

Some tests need the test sound library. Build it with `python3 tools/make-fixtures.py` (needs the `mutagen` Python package and `ffmpeg`). It goes to `fixtures/OpenPad Sounds`, which git ignores.

The live tagger check only runs with `OPENPAD_G_LIVE=1` (set `OPENPAD_TAGGER_URL` to point at another tagger).

The djay replay checks need a recording of djay Pro's OSC output, which the repo doesn't ship. Record one with `python3 tools/osc-listen.py 10000 fixtures/djay-osc-capture.tsv` while djay plays (or set `OPENPAD_DJAY_CAPTURE` to your file). Without it those checks are skipped.

Don't run two test runs at once: they share the Link session.

## Project layout

| Folder | What's in it |
|---|---|
| `Sources/OpenPad` | The app: a window with a web view over the engine |
| `Sources/OpenPadCore` | The engine: MIDI, LEDs, Link, audio and stretching, config, library, tags |
| `Sources/openpad-test` | Headless tests |
| `Sources/CLink`, `Sources/CRubberBand` | Small C++ wrappers for the vendored libraries |
| `ui/` | The interface (HTML, CSS, plain JavaScript) |
| `Resources/profiles/` | Controller profiles |
| `community/` | Shared layouts, mappings and controller files (the in-app Browse list) |
| `schemas/` | JSON schemas for device, mapping, layout and `.openpad` files |
| `Resources/samples/` | Placeholder sounds |
| `tools/` | Build script, test helpers, optional tagger |
| `Vendor/` | Ableton Link and Rubber Band sources, with their licenses |

## About

Built by [Danny Goldfarb](https://github.com/seattledanny). Bug reports, device files and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

- [Rubber Band Library](https://breakfastquay.com/rubberband/) by Breakfast Quay (Particular Programs Ltd), GPL. Time-stretching.
- [Ableton Link](https://github.com/Ableton/link) by Ableton AG, GPL. Tempo and beat sync.
- Fonts: [Inter](https://rsms.me/inter/), [JetBrains Mono](https://www.jetbrains.com/lp/mono/), [Instrument Serif](https://fonts.google.com/specimen/Instrument+Serif) and [Bowlby One](https://fonts.google.com/specimen/Bowlby+One), all under the SIL Open Font License 1.1.

License files: `Vendor/link/LICENSE.md`, `Vendor/rubberband/COPYING`, and `ui/fonts/OFL.txt` for the fonts.

## License

OpenPad is free software under the [GNU General Public License v3.0 or later](LICENSE). You can use it, change it and share it. If you share a changed version, share its source under the same license.

Copyright (C) 2026 Danny Goldfarb and contributors.

Not affiliated with or endorsed by DJ TechTools or Synido. Midi Fighter is a trademark of DJ TechTools; product names are used only to say which hardware OpenPad works with.
