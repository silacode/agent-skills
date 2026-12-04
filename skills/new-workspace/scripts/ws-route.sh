#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd -P)
if [ "${HERDR_ENV:-}" = 1 ]; then
  exec "$scripts/ws.sh" "$@"
elif [ -n "${HC_TERMINAL_ID:-}" ]; then
  exec "$scripts/ws-app.sh" "$@"
else
  echo 'error: not inside a Herdr TUI or herdr-core terminal' >&2
  exit 1
fi
