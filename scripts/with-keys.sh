#!/bin/sh
# Run one command with the Versailles-only keys from ~/.config/versailles/keys.env.
set -eu

if [ "$#" -eq 0 ]; then
    printf '%s\n' 'usage: scripts/with-keys.sh <command> [argument ...]' >&2
    exit 64
fi

KEYS_FILE="$HOME/.config/versailles/keys.env"
if [ ! -f "$KEYS_FILE" ]; then
    printf '%s\n' 'with-keys: keys file not found; create ~/.config/versailles/keys.env from docs/keys.env.exemplo' >&2
    exit 66
fi

mode=$(stat -f '%Lp' "$KEYS_FILE" 2>/dev/null || stat -c '%a' "$KEYS_FILE" 2>/dev/null) || {
    printf '%s\n' 'with-keys: could not inspect keys file permissions' >&2
    exit 77
}
if [ "$mode" != '600' ]; then
    printf '%s\n' 'with-keys: refusing keys file without permission 600; run chmod 600 ~/.config/versailles/keys.env' >&2
    exit 77
fi

set -a
# shellcheck disable=SC1090
. "$KEYS_FILE"
set +a
unset TYPESAFE_API_KEY GEMINI_API_KEY OPENROUTER_API_KEY QUEBRAGALHO_API_KEY OPENCODE_API_KEY

exec "$@"
