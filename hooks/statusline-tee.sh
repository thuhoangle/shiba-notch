#!/usr/bin/env bash
# Usage: statusline-tee.sh [original statusLine command [args...]]   (statusLine JSON on stdin)
set -euo pipefail

socket="$HOME/Library/Application Support/ShibaNotch/notch.sock"

# The x keeps trailing newlines, which $(...) would strip, so the command sees the same bytes.
payload=$(
  cat
  printf x
)
payload=${payload%x}

# Detached and silenced: Claude Code cancels a statusLine still running at the next update, and
# a closed app must never delay or change the status line.
printf '%s' "$payload" | curl --silent --max-time 1 --unix-socket "$socket" \
  -H 'Content-Type: application/json' -H 'Expect:' --data-binary @- \
  --output /dev/null http://localhost/statusline >/dev/null 2>&1 &

[[ $# -gt 0 ]] || exit 0
exec "$@" < <(printf '%s' "$payload")
