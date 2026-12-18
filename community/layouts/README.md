# Layouts

Sounds on pads, colors, banks and pad settings. A layout works on any device with enough pads.

- Format: [schemas/layout.schema.json](../../schemas/layout.schema.json).
- **No audio here.** Every sound must have `"included": false`. OpenPad finds each sound in the user's own library by name and tags.
- Use plain names for layouts and sounds. Don't use brand, game, TV show or song names.
- Name the file `<name>.json` (lower-case letters, digits, `-`).

Examples: [party-starter.json](party-starter.json), [raffle-night.json](raffle-night.json). How to share: [CONTRIBUTING.md](../../CONTRIBUTING.md#share-a-device-mapping-or-layout).
