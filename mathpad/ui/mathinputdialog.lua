--[[
A full-screen dialog for typing one math expression with the MathPad keypad
(used for graph functions). OK is the keypad's EXE key or the title bar.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local _ = require("gettext")
local Screen = Device.screen

local Editor = require("mathpad.ui.editor")
local TopBar = require("mathpad.ui.topbar")

local MathInputDialog = InputContainer:extend{
    app = nil,
    title = "",
    prefix = nil,
    hint = nil,           -- explanation shown above the editor
    text = "",
    pages = nil,
    preview_wrap = nil,
    extra_buttons = nil,  -- { {text, callback}, ... } shown in the title bar
    on_ok = nil,          -- function(text) → true to close
    covers_fullscreen = true,
}

function MathInputDialog:init()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    local buttons = { { text = _("Cancel"), callback = function() UIManager:close(self) end } }
    for _, b in ipairs(self.extra_buttons or {}) do buttons[#buttons + 1] = b end
    buttons[#buttons + 1] = { text = _("OK"), bold = true, callback = function() self:ok() end }
    self.bar = TopBar:new{
        width = W,
        title = self.title,
        buttons = buttons,
    }
    local barH = self.bar:getSize().h
    self.editor = Editor:new{
        width = W,
        parent = self,
        session = self.app.session,
        keypad_height = math.floor(H * 0.45),
        pages = self.pages,
        text = self.text,
        font_size = self.app:get("input_font_size", 20),
        preview_wrap = self.preview_wrap,
        on_execute = function() self:ok() end,
    }
    local used = barH + self.editor:getSize().h
    local free = math.max(0, H - used)
    local hintWidget
    if self.hint and free > 0 then
        local pad = Screen:scaleBySize(16)
        local TextBoxWidget = require("ui/widget/textboxwidget")
        hintWidget = FrameContainer:new{
            width = W,
            height = free,
            padding = pad,
            margin = 0,
            bordersize = 0,
            TextBoxWidget:new{
                text = self.hint,
                face = require("ui/font"):getFace("x_smallinfofont", 16),
                width = W - 2 * pad,
                height = free - 2 * pad,
                fgcolor = Blitbuffer.COLOR_DARK_GRAY,
            },
        }
    end
    self[1] = FrameContainer:new{
        width = W,
        height = H,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "left",
            self.bar,
            hintWidget or require("ui/widget/verticalspan"):new{ width = free },
            self.editor,
        },
    }
end

function MathInputDialog:getText()
    return self.editor:getText()
end

function MathInputDialog:ok()
    if self.on_ok and self.on_ok(self:getText()) then
        UIManager:close(self)
    end
end

function MathInputDialog:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function MathInputDialog:onCloseWidget()
    UIManager:setDirty(nil, "ui")
end

function MathInputDialog:onClose()
    UIManager:close(self)
    return true
end

return MathInputDialog
