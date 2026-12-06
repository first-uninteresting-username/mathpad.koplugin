#!/usr/bin/env bash
# Type each argument into the Calc input and press EXE.
DIR=$(dirname "$0")
export DISPLAY=":${DISPLAY_NUM:-55}"
for line in "$@"; do
  WID=$(xdotool search --name "KOReader" | head -1)
  xdotool type --window "$WID" --delay 30 "$line"
  sleep 0.4
  "$DIR/keys.sh" 5,6
  sleep 1.2
done
