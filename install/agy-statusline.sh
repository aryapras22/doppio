#!/bin/sh
input=$(cat)
printf '%s' "$input" | island-bridge agy StatusLine >/dev/null 2>&1 || true
if [ -n "${1:-}" ]; then
  printf '%s' "$input" | sh -c "$1"
fi
