--[[
MathPad: a calculator with a CAS, graphing and programming for KOReader.

The CAS (mathpad/cas) is plain Lua with no KOReader dependencies; the user
interface is in mathpad/ui.
]]

local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local _ = require("gettext")

-- KOReader loads plugins by a path relative to its install dir on devices.
local PLUGIN_DIR = ffiutil.realpath(debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$"))

local MathPad = WidgetContainer:extend{
    name = "mathpad",
    is_doc_only = false,
}

function MathPad:init()
    Dispatcher:registerAction("mathpad_show", {
        category = "none",
        event = "MathPadShow",
        title = _("MathPad"),
        general = true,
    })
    self.ui.menu:registerToMainMenu(self)
end

function MathPad:addToMainMenu(menu_items)
    menu_items.mathpad = {
        text = _("MathPad"),
        sorting_hint = "tools",
        callback = function()
            self:show()
        end,
    }
end

function MathPad:onMathPadShow()
    self:show()
    return true
end

function MathPad:show()
    local MathPadView = require("mathpad.ui.view")
    UIManager:show(MathPadView:new{ plugin_dir = PLUGIN_DIR })
end

return MathPad
