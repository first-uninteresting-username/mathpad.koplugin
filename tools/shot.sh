#!/usr/bin/env bash
# Screenshot of the emulator window: tools/shot.sh out.png
DISPLAY=":${DISPLAY_NUM:-55}" import -window root "${1:-shot.png}"
