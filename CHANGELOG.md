# Changelog

All notable changes to OpenPad are listed here. Versions follow [Semantic Versioning](https://semver.org/).

## [0.8.0] - 2026-12-18

### Save, load and share (screens)
- **Save / Load** in the top bar: your layouts and mappings, the loaded one with a dot when it has unsaved changes, Save (⌘S) and Save as, Load, Rename, Export, Delete (to OpenPad's trash folder).
- Mappings: "loads on plug-in" for the one your controller loads when you plug it in, and a Default (as the device file ships). Plugging in only loads it when nothing is unsaved; otherwise OpenPad asks.
- **Export** dialog: device, mapping or layout, name, made by, note, Include sounds (off by default, with a rights reminder), and what goes in the file.
- **Import**: pick a `.openpad` file or drop one anywhere on the window. Layouts show matched, fixed and missing sounds pad by pad; Find a file, leave a pad empty, Undo, then load it now or later.
- **Browse community**: shared items from the GitHub `community/` folder (offline: the copy inside the app), filters, Verified only, Add. **Share to community** opens GitHub's new-file page with your file filled in.
- Controller files from other people: a confirm step first, always added as untested, never replace a controller you have.
- Untested controllers show an **Untested** chip with the maker's chart link, a 2-minute check and **Works on my device**.

### Search
- Built-in search shortcuts are generic words only. Your own shortcuts go in `_tags.json` ("aliases") in your sound library.


### Lights tab
- New **Lights** tab next to Perform and Load. 15 light shows: 4 startup shows, 6 that react to pad hits, 4 tilt shows and a beat show.
- One picture drives both the on-screen controller and the real pads (any controller with LEDs the app can set; others show it on screen only).
- Speed, brightness, color palettes (Fire, Ice, Neon, Bank, One color), Follow the music, and a startup show when OpenPad opens.
- Pads keep playing while a show runs. Playing pads keep their own light (can be turned off). LED messages are capped per tick (`led.maxPerTick`).
- Device files can describe a tilt sensor (`tilt`). Without one, drag the tilt pad on screen.
- Shows are plain JS files in `ui/lights/shows/`. See "Add a light show" in CONTRIBUTING.

### Other
- About window with version, license and credit.
- Auto-tagger: your own Anthropic API key is now the default brain. Using your Claude subscription (Claude Code CLI) is opt-in, for personal use.

### Save and share (engine)
- Save and load **mappings** (what side buttons and knobs do) and **layouts** (sounds, colors and settings on the pads). Plugging a controller in loads the last mapping used with it.
- Export any device, mapping or layout as one `.openpad` file, and import it. Layouts can include their sounds (off by default). Without sounds, OpenPad finds matching sounds in your library by file name, name and tags, and lists what's missing.
- Device files can list knobs, faders and encoders (`controls`), plus `verified` and `sources`. Knobs and faders can set master volume, the last pad's volume, or send MIDI.
- 8 new untested device files: Launchpad Mini mk3, X, Pro mk3, mk2, S; APC mini mk2; Midi Fighter Twister and Spectra.
- Community library folders on GitHub (`community/`) with JSON schemas and a CI check.

## [0.7.0] - 2026-12-18

First public release.

### Pads and banks
- Up to 16 pads per bank and up to 5 banks per controller.
- Pad types: sounds, DJ app controls and lighting cues (both sent over MIDI).
- Sound pads: one-shot, hold or toggle; color, volume, choke groups; Start on (now, beat, bar, phrase) and Stop on (now, beat, bar, end of loop, phrase).
- Drag pads to move, copy or swap them.
- Side buttons with their own jobs: Shift, Stop all (tap = at the bar, hold = fade out), Tap tempo, Next bank, or MIDI out.

### Sync and loops
- Ableton Link: follows the tempo and bar of Serato, djay Pro and other Link apps.
- djay Pro OSC: follows the playing deck's bar and phrase. Auto mode falls back to Link when djay goes quiet.
- Loops start on the bar and are time-stretched with Rubber Band to the current tempo, without changing pitch.
- Tempo detection for new loops, and key matching to the playing djay deck.

### Loop editor and slicer
- Non-destructive loop editor: trim (snaps to beats), fade in and out, key change and more. Your audio files are never changed.
- Hold to slice: hold a sliced pad and the other pads in the bank play its slices.
- Transient detection for slice points.

### Phrases
- Bar counter with 4, 8 or 16 bar phrases (and a per-pad override).
- Start and stop pads on the next phrase.
- Optional phrase rings and drop countdown on the controller LEDs.

### Library
- One sound folder (default `~/Music/OpenPad Sounds`). Built-in placeholder sounds when it is empty.
- Import inbox: drop files in, sort them onto pads later. Files are copied, never moved or deleted.
- Tags stored inside the sound files (ID3 in WAV, AIFF and MP3; Vorbis comments in FLAC) plus a fast `_tags.json` index.
- Search by name, folder, source and tags. Saved searches. Load a search straight onto a bank.
- Optional auto-tagging through a self-hosted tagger. Off by default.

### Controllers
- Controller profiles in JSON: add any MIDI pad controller without code. See `NEW-DEVICE.md`.
- Ships with a full DJ TechTools Midi Fighter 3D profile and a starter Synido TempoPAD profile.
- Learn controller wizard: build a profile by pressing pads, bank buttons and side buttons, and by probing the LEDs.
- LED drivers: Midi Fighter 3D (color + brightness) and the common note-velocity style.
- LED test sweep, and Color check to match on-screen colors to the real pads.
- Up to 2 controllers at once, each with its own banks and MIDI channels.

### MIDI out
- Virtual ports "OpenPad Out" (to your DJ or lighting app) and "OpenPad In" (feedback, so pads show what is on in the app).
