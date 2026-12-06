#!/usr/bin/env bash
# Coordinates (window pixels, 1264×1680) of calculator keys on the current page.
# usage: tools/keys.sh LABEL...   taps each key in turn; labels: row,col pairs like 2,1
DIR=$(dirname "$0")
# keypad geometry: measured from the layout (tab row then 5 rows x 6 cols)
KTOP=${KTOP:-1105}; ROWH=${ROWH:-117}; COLW=${COLW:-210}
for rc in "$@"; do
  r=${rc%,*}; c=${rc#*,}
  "$DIR/tap.sh" $(( (c - 1) * COLW + COLW / 2 )) $(( KTOP + (r - 1) * ROWH + ROWH / 2 ))
  sleep 0.35
done
