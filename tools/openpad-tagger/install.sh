#!/bin/bash
# Install (or remove) the optional OpenPad tagger service as a per-user LaunchAgent (macOS).
#   bash install.sh               install or update. Rerun with ALL your OPENPAD_TAGGER_* settings each time:
#                                 the LaunchAgent is rewritten from the env of this run.
#   bash install.sh --uninstall   stop it and remove the LaunchAgent + service copy (keeps ~/.config/openpad-tagger)
#   bash install.sh --uninstall --purge   ... and also delete ~/.config/openpad-tagger (token AND saved API key)
# Settings come from OPENPAD_TAGGER_* env vars at install time (see README.md), e.g.
#   OPENPAD_TAGGER_WHISPER_CMD="whisper-cli -m ~/models/ggml-base.en.bin -nt -np -f {wav}" bash install.sh
set -u
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/Library/Application Support/openpad-tagger"
CONF="$HOME/.config/openpad-tagger"
LABEL="org.openpad.tagger"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
UNDO="bash \"$SRC/install.sh\" --uninstall"

uninstall() {
  echo "Step 1 of 2: stop the service"
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null && echo "  stopped" || echo "  was not running"
  echo "Step 2 of 2: remove files"
  rm -f "$PLIST"; rm -rf "$DEST"
  if [ "${1:-}" = "--purge" ]; then rm -rf "$CONF"; echo "  removed $CONF"; else echo "  kept $CONF (token, and API key file if any); add --purge to delete it"; fi
  echo "DONE: openpad-tagger removed. Turn Auto-tag off in OpenPad settings too."
  exit 0
}
[ "${1:-}" = "--uninstall" ] && uninstall "${2:-}"

N=7
fail() { echo "FAILED: $*"; echo "Undo: $UNDO"; exit 1; }

echo "Step 1 of $N: checks"
if [ -x /usr/bin/python3 ] && /usr/bin/python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then
  PY=/usr/bin/python3
else
  PY="$(command -v python3)" || fail "no python3 (install the Xcode Command Line Tools or Homebrew python)"
fi
echo "  python: $PY"
TOUT=$("$PY" -I "$SRC/test_tagger.py" 2>&1) || { echo "$TOUT" | tail -15; fail "unit tests fail (run: $PY $SRC/test_tagger.py)"; }
rm -rf "$SRC/__pycache__"
CLAUDE="${OPENPAD_TAGGER_CLAUDE:-$(command -v claude || echo "$HOME/.local/bin/claude")}"
BRAIN="${OPENPAD_TAGGER_BRAIN:-api}"
case "$BRAIN" in auto|claude-cli|cli|api) ;; *) fail "OPENPAD_TAGGER_BRAIN must be api or claude-cli (got $BRAIN)" ;; esac
[ "$BRAIN" = "auto" ] && BRAIN=api   # old setting: same as api
HAVE_CLI=no; [ -x "$CLAUDE" ] && HAVE_CLI=yes
echo "  brain setting: $BRAIN (claude CLI found: $HAVE_CLI)"

echo "Step 2 of $N: token"
mkdir -p "$CONF" && chmod 700 "$CONF" || fail "can't make $CONF"
if [ ! -s "$CONF/token" ]; then
  (umask 077; "$PY" -c 'import secrets; print(secrets.token_hex(16))' > "$CONF/token") || fail "token"
  echo "  new token made"
else
  echo "  token kept"
fi
chmod 600 "$CONF/token" || fail "chmod token"
grep -Eq '^[0-9a-f]{32}$' "$CONF/token" || fail "token file is not 32 hex characters"

echo "Step 3 of $N: brain"
if [ "$BRAIN" = "api" ]; then
  if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
    (umask 077; printf '%s\n' "$ANTHROPIC_API_KEY" > "$CONF/anthropic-api-key") || fail "save API key"
    chmod 600 "$CONF/anthropic-api-key"
    echo "  saved your API key to $CONF/anthropic-api-key (chmod 600). Calls are billed to your Anthropic account."
  elif [ -s "$CONF/anthropic-api-key" ]; then
    echo "  using the saved API key file"
  else
    fail "no brain: rerun with your own key (ANTHROPIC_API_KEY=... bash install.sh), or opt in to your Claude subscription with OPENPAD_TAGGER_BRAIN=claude-cli (see README)"
  fi
elif [ "$HAVE_CLI" = yes ]; then
  echo "  claude CLI at $CLAUDE (opt-in: your own Claude subscription, for your own personal use under your plan's terms; check you are logged in: claude -p hi)"
else
  fail "OPENPAD_TAGGER_BRAIN=$BRAIN but no claude CLI at $CLAUDE"
fi

echo "Step 4 of $N: copy the service"
mkdir -p "$DEST" "$HOME/Library/Logs" "$HOME/Library/LaunchAgents" || fail "mkdir"
cp "$SRC/tagger.py" "$DEST/tagger.py" && chmod 644 "$DEST/tagger.py" || fail "copy"

echo "Step 5 of $N: LaunchAgent"
LA_PATH="$(dirname "$CLAUDE"):$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
"$PY" -I - "$SRC/$LABEL.plist" "$PLIST" "$PY" "$DEST" "$HOME" "$LA_PATH" <<'PYEOF' || fail "plist"
import os, plistlib, sys
src, dst, py, dest, home, path = sys.argv[1:7]
def fill(v):
    if isinstance(v, str):
        return v.replace("__PYTHON__", py).replace("__DEST__", dest).replace("__HOME__", home).replace("__PATH__", path)
    if isinstance(v, list):
        return [fill(x) for x in v]
    if isinstance(v, dict):
        return {k: fill(x) for k, x in v.items()}
    return v
with open(src, "rb") as f:
    pl = fill(plistlib.load(f))
env = pl.setdefault("EnvironmentVariables", {})
for k, v in os.environ.items():   # your OPENPAD_TAGGER_* settings; never ANTHROPIC_API_KEY
    if k.startswith("OPENPAD_TAGGER_") and v:
        env[k] = v
with open(dst, "wb") as f:
    plistlib.dump(pl, f)
print("  settings: " + (", ".join(sorted(k for k in env if k.startswith("OPENPAD_TAGGER_"))) or "defaults"))
PYEOF
/usr/bin/plutil -lint "$PLIST" >/dev/null || fail "plist lint"

echo "Step 6 of $N: (re)load"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
for i in 1 2 3 4 5 6 7 8 9 10; do launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break; sleep 1; done
launchctl bootstrap "$DOMAIN" "$PLIST" || fail "launchctl bootstrap"

echo "Step 7 of $N: health check"
HOST="${OPENPAD_TAGGER_HOST:-127.0.0.1}"; PORT="${OPENPAD_TAGGER_PORT:-8187}"
case "$HOST" in 0.0.0.0|::) CHECK=127.0.0.1 ;; *:*) CHECK="[$HOST]" ;; *) CHECK="$HOST" ;; esac
H=""
for i in 1 2 3 4 5 6 7 8 9 10; do H=$(curl -s -m 5 "http://$CHECK:$PORT/health") && [ -n "$H" ] && break; sleep 1; done
echo "  $CHECK:$PORT -> ${H:-no answer}"
echo "$H" | grep -q '"brain"' || fail "service not answering (see ~/Library/Logs/openpad-tagger.log)"
echo "$H" | grep -q '"whisper": "up"' || echo "  note: no Whisper answering yet. Tags still come from file names; see README (Whisper)."
echo "DONE: openpad-tagger running."
echo "  In OpenPad settings: turn Auto-tag on, URL http://$CHECK:$PORT, token = the line in $CONF/token"
echo "  Log: ${OPENPAD_TAGGER_LOG:-~/Library/Logs/openpad-tagger.log}"
echo "Undo: $UNDO"
