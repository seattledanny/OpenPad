# Devices

One file per controller model: which notes and CCs its pads, buttons, knobs and faders send, and how to light it.

- Format: [schemas/device.schema.json](../../schemas/device.schema.json) and [Resources/profiles/SCHEMA.md](../../Resources/profiles/SCHEMA.md).
- Name the file `<id>.json` (lower-case letters, digits, `-`).
- List where the numbers came from in `sources` (the maker's MIDI chart or manual).
- Set `"verified": true` only after you tested every pad and button on the real device.

Example: [synido-tempopad.json](synido-tempopad.json). How to share: [CONTRIBUTING.md](../../CONTRIBUTING.md#share-a-device-mapping-or-layout).
