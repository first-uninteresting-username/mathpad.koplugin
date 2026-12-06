#!/usr/bin/env bash
# Restart the emulator started by tools/emulator.sh (same EMU_DIR/DISPLAY_NUM).
pkill -f "[l]uajit ./reader[.]lua" ; sleep 1
(nix shell nixpkgs#koreader -c "$(dirname "$0")/emulator.sh" "$@" &)
