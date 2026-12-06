#!/usr/bin/env bash
# tools/swipe.sh x1 y1 x2 y2 [duration_s] — drag between window coordinates
export DISPLAY=":${DISPLAY_NUM:-55}"
WID=$(xdotool search --name "KOReader" | head -1)
eval "$(xdotool getwindowgeometry --shell "$WID")"
D=${5:-0.15}
xdotool mousemove $((X + $1)) $((Y + $2)) mousedown 1
STEPS=8
for i in $(seq 1 $STEPS); do
  xdotool mousemove $((X + $1 + ($3 - $1) * i / STEPS)) $((Y + $2 + ($4 - $2) * i / STEPS))
  sleep $(echo "$D / $STEPS" | bc -l)
done
xdotool mouseup 1
