# openpad-tagger (optional)

A small service you can run on your own Mac to auto-tag the sounds in your OpenPad library.
OpenPad works fine without it: auto-tag is **off** by default, and the app still names and sorts sounds
from file names, folders and the files' own tags.

When it is on, the app sends each new sound (the first 30 s as a 16 kHz WAV, plus its file name, folder and
known tags) to this service. The service:

1. transcribes the audio with **your local Whisper** (what is said in the clip), and
2. asks **Claude** (once per batch) for a clean name, source, publisher, type, use and search tags.

Python 3 standard library only. One file (`tagger.py`), no packages to install.

## Pick a brain

| Brain | What it uses | Cost |
|---|---|---|
| `api` (**default**) | The Anthropic Messages API with **your own** API key | Billed to your Anthropic account per token. |
| `claude-cli` (opt-in) | Your own [Claude Code](https://docs.claude.com/en/docs/claude-code) CLI (`claude -p`), logged in to your own Claude subscription. **For your own personal use, under your plan's terms.** | Counts toward your subscription's usage limits. No API billing: `ANTHROPIC_*` env vars are removed before the CLI runs. |

The default is `OPENPAD_TAGGER_BRAIN=api`. With no key the service has no brain: tag requests answer 503 and the
app keeps its local tags. The CLI is only used when you set `OPENPAD_TAGGER_BRAIN=claude-cli` yourself; nothing
falls back to it, and it never falls back to a paid key. (The old setting `auto` still works and means `api`.)

- API (default): run the installer with `ANTHROPIC_API_KEY=... bash install.sh`. It saves the key to
  `~/.config/openpad-tagger/anthropic-api-key` (chmod 600) so the background service can read it. The key is never
  written into the LaunchAgent, the log, or this folder. Default model `claude-sonnet-5-5`
  (`OPENPAD_TAGGER_API_MODEL` to change, `OPENPAD_TAGGER_API_EFFORT` = `low` by default; set it empty for
  models without effort).
- CLI (opt-in, personal use): install Claude Code, run `claude` once to log in, check `claude -p hi` answers,
  then `OPENPAD_TAGGER_BRAIN=claude-cli bash install.sh`.

Nothing is billed to anyone but you: the API brain uses only the key you put in.

## Whisper (speech to text)

Bring your own local Whisper. Two ways, tried in this order:

1. **A whisper.cpp server** (default `http://127.0.0.1:8179/inference`):
   ```
   whisper-server -m ~/models/ggml-base.en.bin --host 127.0.0.1 --port 8179
   ```
   It is the default only when no command is set. `OPENPAD_TAGGER_WHISPER_URL` changes it (a comma list = try each in order; one that fails is skipped for 60 s).
2. **A command** (`OPENPAD_TAGGER_WHISPER_CMD`). `{wav}` is the clip, `{outdir}` an empty temp folder. The text is
   the command's stdout, or the first `.txt` it writes into `{outdir}`. Examples:
   ```
   whisper-cli -m ~/models/ggml-base.en.bin -nt -np -f {wav}                        # whisper.cpp
   mlx_whisper {wav} --model mlx-community/whisper-base.en-mlx --output-format txt --output-dir {outdir}
   whisper {wav} --model base.en --output_format txt --output_dir {outdir}          # openai-whisper
   ```
   Set both to try the server first, then the command.

No Whisper? Tagging still works from names and folders; the "said" field just stays empty.

## Install

```
cd tools/openpad-tagger
bash install.sh
```

It prints `Step X of 7`, runs the unit tests, makes a random token in `~/.config/openpad-tagger/token`,
copies `tagger.py` to `~/Library/Application Support/openpad-tagger/`, and loads the LaunchAgent
`org.openpad.tagger` (starts at login, restarts if it stops). Rerun it after changing any setting, and pass
**all** your `OPENPAD_TAGGER_*` settings each time: the LaunchAgent is rewritten from that run's env.

Settings are env vars read at install time (all optional):

| Variable | Default | Meaning |
|---|---|---|
| `OPENPAD_TAGGER_HOST` | `127.0.0.1` | Address to bind (`--host` when run by hand) |
| `OPENPAD_TAGGER_PORT` | `8187` | Port (`--port`) |
| `OPENPAD_TAGGER_ALLOW` | empty | Extra client IPs allowed besides this Mac (comma list), or `*` for any (the token is still required) |
| `OPENPAD_TAGGER_BRAIN` | `api` | `api` (your own key) or `claude-cli` (opt-in, your subscription, personal use) |
| `OPENPAD_TAGGER_CLAUDE` | `claude` on PATH | Path to the claude CLI |
| `OPENPAD_TAGGER_CLAUDE_MODEL` | `sonnet` | Model name passed to `claude -p --model` |
| `OPENPAD_TAGGER_API_MODEL` | `claude-sonnet-5-5` | Model for the API brain |
| `OPENPAD_TAGGER_WHISPER_URL` | `http://127.0.0.1:8179/inference` (none if a command is set) | whisper.cpp server(s) |
| `OPENPAD_TAGGER_WHISPER_CMD` | empty | Whisper command (see above) |
| `OPENPAD_TAGGER_LOG` | `~/Library/Logs/openpad-tagger.log` | Log file |

Example: `OPENPAD_TAGGER_WHISPER_CMD="whisper-cli -m ~/models/ggml-base.en.bin -nt -np -f {wav}" bash install.sh`

Check what it will use: `python3 tagger.py --check`.

### Uninstall

```
bash install.sh --uninstall           # stops it, removes the LaunchAgent and the service copy
bash install.sh --uninstall --purge   # also deletes ~/.config/openpad-tagger (token AND saved API key)
```

Then turn Auto-tag off in OpenPad.

## Point OpenPad at it

In OpenPad's settings, turn **Auto-tag** on and set:

- **URL**: `http://127.0.0.1:8187` (or the host/port you chose)
- **Token**: the 32-character line in `~/.config/openpad-tagger/token`

The app sends it as the `X-OpenPad-Token` header. A wrong or missing token gets 401 and the app shows
"tagger refused the app (token)".

Running the service on another Mac on your network: install it there with `OPENPAD_TAGGER_HOST` set to that Mac's
LAN address and `OPENPAD_TAGGER_ALLOW` set to the IP of the Mac running OpenPad, then use that URL in the app.
Never put it behind a public proxy, tunnel or port forward. Prefer a list of IPs over `*`: with `*`, anyone on
your network who learns the token can use your API key and its bill (or your subscription, if you opted in).

## Privacy

- Audio and file names stay on your Mac (or the Mac you run the service on). Whisper runs locally.
- What goes to Claude is text only: file name, folder, known tags and the transcript. No audio.
  With the API brain (default) it goes through your API key; with the opt-in CLI brain through your Claude Code login.
- The log has one line per request (counts, timings, short error text). Never audio, the token or the key.
- The service binds `127.0.0.1` only unless you change it, and only this Mac may connect unless you allow more.

## API (for developers)

- `GET /health` (no token) -> `{"ok":true,"v":1,"whisper":"up"|"down","claude":true|false,"brain":"claude-cli"|"api"|"none"}`
- `POST /tag` (header `X-OpenPad-Token`, body ≤ 25 MB, ≤ 20 items):
  `{"items":[{"id","name","file","folder","kind","dur","bpm","key","known":{...},"audio_b64","want":["said","ai"]}]}`
  -> `{"items":[{"id","said","saidFrom","music","ai":{"name","source","publisher","type","use","tags"},"error"}]}`.
  `saidFrom` is the Whisper backend used (`server`, `server2`, `cmd`), `none`, or `skip`.
  Claude busy / usage limit / no brain -> 503 with `error` and `code` (`busy`, `limit`, `failed`).
- Item text is fenced as data in the prompt (`<`/`>` escaped so it can't close the fence). Output is checked:
  type/use from fixed lists (unknown type -> `sfx`), ≤ 12 lowercase tags of ≤ 40 chars, strings ≤ 80, unknown ids dropped.
- One Claude call at a time; 2 `/tag` requests at once.

## Tests

- `python3 test_tagger.py` unit tests (no network, no Claude, no Whisper).
- `python3 test_tagger.py --http` checks the running service (health, 401, 400, 413, bind address).
- `python3 test_tagger.py --live` real Whisper on macOS `say` clips, and ONE real Claude call with your brain (your API key by default).
  Set the same `OPENPAD_TAGGER_*` variables as the service first.
