#!/usr/bin/env bash
# Run KOReader (nixpkgs build) under Xvfb with this plugin, at the Kobo Libra
# Colour's resolution, opening MathPad at start. Screenshots: tools/shot.sh.
# usage: tools/emulator.sh [W H DPI]   (env EMU_DIR: state dir)
set -euo pipefail
W=${1:-1264}; H=${2:-1680}; DPI=${3:-300}
REPO=$(cd "$(dirname "$0")/.." && pwd)
EMU_DIR=${EMU_DIR:-/tmp/mathpad-emu}
DISPLAY_NUM=${DISPLAY_NUM:-55}
mkdir -p "$EMU_DIR/home/.config/koreader/plugins" "$EMU_DIR/home/.config/koreader/patches" "$EMU_DIR/home/books"
ln -sfn "$REPO" "$EMU_DIR/home/.config/koreader/plugins/mathpad.koplugin"
cat > "$EMU_DIR/home/.config/koreader/patches/2-open-mathpad.lua" <<'LUA'
local UIManager = require("ui/uimanager")
UIManager:scheduleIn(2, function()
    local ok, err = pcall(function()
        local View = require("mathpad.ui.view")
        local dir = os.getenv("HOME") .. "/.config/koreader/plugins/mathpad.koplugin"
        UIManager:show(View:new{ plugin_dir = dir })
    end)
    if not ok then require("logger").err("MATHPAD OPEN FAILED", err) end
end)
LUA
SETTINGS="$EMU_DIR/home/.config/koreader/settings.reader.lua"
if [ ! -f "$SETTINGS" ]; then
cat > "$SETTINGS" <<LUA
return {
    ["home_dir"] = "$EMU_DIR/home/books",
    ["lastdir"] = "$EMU_DIR/home/books",
    ["start_with"] = "filemanager",
    ["quickstart_shown_version"] = 999999999,
    ["virtual_keyboard_enabled"] = true,
}
LUA
fi
if ! pgrep -f "Xvfb :$DISPLAY_NUM" >/dev/null; then
    Xvfb ":$DISPLAY_NUM" -screen 0 "$((W+20))x$((H+20))x24" >/dev/null 2>&1 &
    sleep 1
fi
unset WAYLAND_DISPLAY
export DISPLAY=":$DISPLAY_NUM" SDL_VIDEODRIVER=x11 HOME="$EMU_DIR/home" XDG_CONFIG_HOME="$EMU_DIR/home/.config" XDG_DOCUMENTS_DIR="$EMU_DIR/home/books"
export EMULATE_READER_W=$W EMULATE_READER_H=$H EMULATE_READER_DPI=$DPI
exec koreader > "$EMU_DIR/koreader.log" 2>&1
