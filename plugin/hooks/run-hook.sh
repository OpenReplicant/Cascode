#!/bin/sh
# Runs `cascode hook` from the first place it is found: $CASCODE_BIN, `cascode` on PATH, then the checkout's venv
# (<plugin>/../.venv/bin/cascode). Nothing found: exit 0 silently, so a user's session is never broken.
root=$(dirname "$0")/..
if [ -n "${CASCODE_BIN:-}" ] && [ -x "$CASCODE_BIN" ]; then exec "$CASCODE_BIN" hook
elif command -v cascode >/dev/null 2>&1; then exec cascode hook
elif [ -x "$root/../.venv/bin/cascode" ]; then exec "$root/../.venv/bin/cascode" hook
fi
exit 0
