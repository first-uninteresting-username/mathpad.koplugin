#!/usr/bin/env bash
# tools/tap.sh x y [hold_seconds]  — tap (or hold) at window coordinates of the emulator
export DISPLAY=":${DISPLAY_NUM:-55}"
WID=$(xdotool search --name "KOReader" | head -1)
eval "$(xdotool getwindowgeometry --shell "$WID")"
xdotool mousemove $((X + $1)) $((Y + $2))
if [ -n "$3" ]; then
  xdotool mousedown 1; sleep "$3"; xdotool mouseup 1
else
  xdotool mousedown 1; sleep 0.05; xdotool mouseup 1
fi
