# Contributing to OpenPad

Thanks for helping. Bug reports, controller profiles and code are all welcome.

## Controller profiles (the easiest way to help)

If you got OpenPad working with a controller that isn't in `Resources/profiles/`, please share the profile.

1. Make it with **Learn controller** in the app, or with [NEW-DEVICE.md](NEW-DEVICE.md). Learned profiles are saved in `~/Library/Application Support/OpenPad/profiles/`.
2. Test every pad on real hardware, plus banks, side buttons and lights if it has them.
3. Copy the file to `Resources/profiles/<id>.json` and set `"learned": true`.
4. Open a pull request. Say the controller model, its firmware version if you know it, and what you tested.

Keep the `id` stable once a profile is merged: people's settings point at it.

## Share a device, mapping or layout

The community library lives in this repo, in `community/`. OpenPad's Browse screen reads it.

- **Device**: how a controller talks (which notes and CCs it sends). Goes in `community/devices/`.
- **Mapping**: what the extra buttons, knobs and faders do. Goes in `community/mappings/`.
- **Layout**: sounds on pads, colors and banks. Goes in `community/layouts/`.

How:

1. In OpenPad, export the device, mapping or layout. Leave **Include sounds** off.
2. On GitHub, open the right folder under `community/`, click **Add file**, and add your `.json` file. Or send a pull request. (In the app, **Share to community** does both steps and opens the GitHub page for you.)
3. A check runs on your file. If it fails, the message says which file and what to fix.

Rules:

- **No audio in the community.** Layouts list each sound by name and tags; OpenPad finds the sound in the user's own library. Every sound must have `"included": false`.
- Only share layouts and sound names you have the right to share. Use plain names (like "Party Starter" or "Air horn"), not brand, game, TV show or song names.
- Device files must come from a real device or the maker's MIDI chart. Put the chart or manual link in `sources`.
- Set `"verified": true` only after you tested every pad and button on the real device. Otherwise leave it `false` and the app shows "untested".
- File names: lower-case letters, digits and `-`, ending in `.json`. A device file is named after its `id`. Each file is 200 KB at most.

Check your files before you send them (Python 3, nothing to install):

```bash
python3 tools/build-community-index.py --check       # check every file in community/
python3 -m unittest tools/test_community_index.py    # tests for the checker
```

A maintainer rebuilds `community/index.json` with `python3 tools/build-community-index.py` after merging. The file formats are in [`schemas/`](schemas/).

## Add a light show

The **Lights** tab plays light shows on the screen and on the controller's pads. Each show is one small JavaScript file in [`ui/lights/shows/`](ui/lights/shows/).

1. Copy a show that is close to yours (for example `ui/lights/shows/ripple.js`) to a new file. Name it after its `id`: lower-case letters, digits and `-`.
2. Write its `frame(t, inp, st)` function. It returns 16 colors for a 4x4 grid (bigger controllers scale it) and 4 bar levels. No DOM, no timers, no network. The guide is in [`ui/lights/README.md`](ui/lights/README.md).
3. Add the file name to [`ui/lights/shows/_list.js`](ui/lights/shows/_list.js).
4. Run `node tools/lights-test.js` (no packages needed). It plays every show for 6 seconds and checks every frame.
5. Open a pull request with a short description of the show.

## Bug reports

Open an issue with:

- your macOS version and OpenPad version (shown in the app),
- your controller and DJ software,
- what you did, what you expected, and what happened,
- the log from `~/Library/Logs/OpenPad/` if it helps (check it first for anything private, like file names).

## Code

### Set up

You need macOS 14+ and the Xcode Command Line Tools (Swift 5.9+). Full Xcode is not needed.

```bash
git clone https://github.com/<you>/OpenPad.git
cd OpenPad
swift build -c release
.build/release/openpad-test        # headless engine tests
node tools/search-test.js          # search rules (needs the test library, below)
bash tools/build-app.sh            # builds, tests and makes dist/OpenPad.app
```

Test sound library: `python3 tools/make-fixtures.py` (needs the `mutagen` package and `ffmpeg`). It writes to `fixtures/OpenPad Sounds`, which is not committed.

### How the code is laid out

- `Sources/OpenPadCore` is the engine. It has no AppKit or WebKit, so it runs headless in tests.
- `Sources/OpenPad` is a thin app: a window with a web view.
- `ui/` is the interface: plain HTML, CSS and JavaScript, no build step and no frameworks.
- Anything controller-specific belongs in a profile, not in code.

### Pull requests

- Keep each pull request to one change.
- Run `.build/release/openpad-test` and `node tools/search-test.js` before you send it, and say in the PR that they pass.
- For UI changes, add a before and after screenshot.
- Never write to a user's sound files except through the tag writer (it checks every write). Audio edits stay non-destructive.
- No paid services, tracking or network calls that are on by default. Anything that leaves the Mac must be opt-in.
- Don't add copyrighted audio. The only sounds in the repo are the synth placeholders from `tools/make_placeholders.py`.

## License

OpenPad is GPL-3.0-or-later. By sending a pull request you agree your work is shared under the same license.

The vendored libraries in `Vendor/` keep their own licenses. Please send fixes for them upstream.
