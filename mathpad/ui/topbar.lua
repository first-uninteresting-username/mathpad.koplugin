--[[
Title bar: a title on the left, optional tabs, and text buttons on the
right ({ text = "✕", callback = fn, bold = bool }). Paints itself; taps are
matched against the drawn regions.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local UIManager = require("ui/uimanager")
local Screen = Device.screen
local Safe = require("mathpad.ui.safe")

local TopBar = InputContainer:extend{
    width = nil,
    height = nil,
    title = "",
    tabs = nil,       -- { "Calc", "Graph", "Program" }
    selected = 1,
    on_tab = nil,
    buttons = nil,
}

function TopBar:init()
    self.height = self.height or math.floor(Screen:scaleBySize(44))
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.title_face = Font:getFace("NotoSans-Bold.ttf", 18)
    self.tab_face = Font:getFace("cfont", 18)
    self.tab_bold_face = Font:getFace("NotoSans-Bold.ttf", 18)
    self.button_face = Font:getFace("cfont", 18)
    self.button_bold_face = Font:getFace("NotoSans-Bold.ttf", 18)
    local range = function() return self.dimen end
    self.ges_events = { TapBar = { GestureRange:new{ ges = "tap", range = range } } }
    self:computeRegions()
end

function TopBar:getSize() return Geom:new{ w = self.width, h = self.height } end

local function tw(face, s) return RenderText:sizeUtf8Text(0, Screen:getWidth(), face, s, true, false).x end

function TopBar:computeRegions()
    local pad = math.floor(Screen:scaleBySize(12))
    self.regions = {}
    -- buttons from the right
    local x = self.width
    for i = #(self.buttons or {}), 1, -1 do
        local b = self.buttons[i]
        local face = b.bold and self.button_bold_face or self.button_face
        local w = math.max(tw(face, b.text) + 2 * pad, math.floor(self.height * 1.1))
        x = x - w
        self.regions[#self.regions + 1] = { kind = "button", index = i, x = x, w = w }
    end
    self.buttons_x = x
    local titleW = (self.title ~= "" and tw(self.title_face, self.title) + 2 * pad) or 0
    self.title_w = titleW
    if self.tabs then
        local avail = self.buttons_x - titleW
        local tabW = math.floor(avail / #self.tabs)
        for i = 1, #self.tabs do
            self.regions[#self.regions + 1] = { kind = "tab", index = i, x = titleW + (i - 1) * tabW, w = tabW }
        end
    end
end

local function center(bb, face, s, x, y, w, h, color)
    local fh, asc = face.ftsize:getHeightAndAscender()
    local textW = tw(face, s)
    RenderText:renderUtf8Text(bb, x + math.floor((w - textW) / 2), y + math.floor((h - fh) / 2 + asc), face, s,
        true, false, color, w)
end

function TopBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local H = self.height
    bb:paintRect(x, y, self.width, H, Blitbuffer.COLOR_WHITE)
    local pad = math.floor(Screen:scaleBySize(12))
    if self.title ~= "" then
        local fh, asc = self.title_face.ftsize:getHeightAndAscender()
        local maxW = (self.tabs and self.title_w or (self.buttons_x - pad)) - pad
        RenderText:renderUtf8Text(bb, x + pad, y + math.floor((H - fh) / 2 + asc), self.title_face, self.title,
            true, false, Blitbuffer.COLOR_BLACK, maxW)
    end
    for _, r in ipairs(self.regions) do
        if r.kind == "tab" then
            local sel = r.index == self.selected
            center(bb, sel and self.tab_bold_face or self.tab_face, self.tabs[r.index], x + r.x, y, r.w, H - 4,
                sel and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY)
            if sel then
                local bh = math.max(3, math.floor(Screen:scaleBySize(3)))
                bb:paintRect(x + r.x + math.floor(r.w * 0.12), y + H - bh - 1, math.floor(r.w * 0.76), bh,
                    Blitbuffer.COLOR_BLACK)
            end
        else
            local b = self.buttons[r.index]
            center(bb, b.bold and self.button_bold_face or self.button_face, b.text, x + r.x, y, r.w, H,
                Blitbuffer.COLOR_BLACK)
        end
    end
    bb:paintRect(x, y + H - 1, self.width, 1, Blitbuffer.COLOR_DARK_GRAY)
end
Safe.guardPaint(TopBar)

function TopBar:refresh()
    if not self.dimen.x then return end
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, "ui", self.dimen)
end

function TopBar:setButtonText(index, text)
    self.buttons[index].text = text
    self:computeRegions()
    self:refresh()
end

function TopBar:onTapBar(_, ges)
    local px = ges.pos.x - self.dimen.x
    for _, r in ipairs(self.regions) do
        if px >= r.x and px < r.x + r.w then
            if r.kind == "tab" then
                if self.on_tab then Safe.call(self.on_tab, r.index) end
            else
                local b = self.buttons[r.index]
                if b.callback then Safe.call(b.callback) end
            end
            return true
        end
    end
    return true
end

return TopBar
