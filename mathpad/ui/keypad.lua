--[[
The calculator keypad: a row of page tabs and a grid of keys.

Keys are tables:
  { "7" }                                  types "7"
  { "sin", insert = "sin()", back = 1 }    types "sin()" and moves the cursor 1 left
  { "√", hold = { "∛", insert = "root(, 3)", back = 4 } }  a second key on hold
  { "⌫", action = "backspace", hold = { "clear", action = "clear" } }
  { "diff", template = "diff(@, x)" }      wraps the line or inserts with the cursor at @

The keypad paints itself (no child widgets) so a key press only redraws
that key. Taps call onKey(key), holds onKey(key.hold).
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

local Keypad = InputContainer:extend{
    width = nil,
    height = nil,
    pages = nil,      -- { {name = "123", rows = {{key, ...}, ...}}, ... }
    page = 1,
    onKey = nil,      -- function(key)
    onPage = nil,     -- function(index)
    tab_height = nil,
}

local function textW(face, s)
    return RenderText:sizeUtf8Text(0, Screen:getWidth(), face, s, true, false).x
end

function Keypad:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.tab_height = self.tab_height or math.floor(self.height / 7)
    self.label_face = Font:getFace("cfont", 22)
    self.small_label_face = Font:getFace("cfont", 17)
    self.corner_face = Font:getFace("cfont", 12)
    self.tab_face = Font:getFace("cfont", 17)
    self.tab_bold_face = Font:getFace("NotoSans-Bold.ttf", 17)
    self.ges_events = {
        TapKey = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldKey = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
        HoldReleaseKey = { GestureRange:new{ ges = "hold_release", range = function() return self.dimen end } },
    }
end

function Keypad:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

-- Geometry of the grid for the current page.
function Keypad:grid()
    local rows = self.pages[self.page].rows
    local nrows = #rows
    local gridH = self.height - self.tab_height
    local rowH = math.floor(gridH / nrows)
    return rows, rowH
end

-- Rectangle of key (r, c) relative to the keypad, with column spans.
function Keypad:keyRect(r, c)
    local rows, rowH = self:grid()
    local row = rows[r]
    local units = 0
    for _, k in ipairs(row) do units = units + (k.span or 1) end
    local unitW = self.width / units
    local x = 0
    for i = 1, c - 1 do x = x + (row[i].span or 1) * unitW end
    local w = (row[c].span or 1) * unitW
    return math.floor(x), self.tab_height + (r - 1) * rowH, math.floor(x + w) - math.floor(x), rowH
end

function Keypad:tabRect(i)
    local n = #self.pages
    local w = self.width / n
    return math.floor((i - 1) * w), 0, math.floor(i * w) - math.floor((i - 1) * w), self.tab_height
end

function Keypad:hit(px, py)
    local x, y = px - self.dimen.x, py - self.dimen.y
    if x < 0 or y < 0 or x >= self.width or y >= self.height then return nil end
    if y < self.tab_height then
        for i = 1, #self.pages do
            local tx, _, tw = self:tabRect(i)
            if x >= tx and x < tx + tw then return "tab", i end
        end
        return nil
    end
    local rows = self:grid()
    for r = 1, #rows do
        for c = 1, #rows[r] do
            local kx, ky, kw, kh = self:keyRect(r, c)
            if x >= kx and x < kx + kw and y >= ky and y < ky + kh then
                return "key", rows[r][c], r, c
            end
        end
    end
    return nil
end

local function centerText(bb, face, s, x, y, w, h, color)
    local tw = textW(face, s)
    local fh, fasc = face.ftsize:getHeightAndAscender()
    local tx = x + math.floor((w - tw) / 2)
    local baseline = y + math.floor((h - fh) / 2 + fasc)
    RenderText:renderUtf8Text(bb, tx, baseline, face, s, true, false, color)
end

function Keypad:paintKey(bb, ox, oy, key, r, c, pressed)
    local kx, ky, kw, kh = self:keyRect(r, c)
    kx, ky = ox + kx, oy + ky
    local gap = math.max(2, math.floor(Screen:scaleBySize(2)))
    local x, y, w, h = kx + gap, ky + gap, kw - 2 * gap, kh - 2 * gap
    local bg = Blitbuffer.COLOR_WHITE
    if key.style == "dark" then bg = Blitbuffer.COLOR_GRAY_D end
    if key.style == "accent" then bg = Blitbuffer.COLOR_BLACK end
    local fg = key.style == "accent" and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
    if pressed then
        bg, fg = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    end
    bb:paintRect(kx, ky, kw, kh, Blitbuffer.COLOR_WHITE)
    local radius = math.floor(Screen:scaleBySize(6))
    bb:paintRoundedRect(x, y, w, h, bg, radius)
    bb:paintBorder(x, y, w, h, math.max(1, math.floor(Screen:scaleBySize(1))), Blitbuffer.COLOR_DARK_GRAY, radius)
    local label = key.label or key[1]
    local face = self.label_face
    if textW(face, label) > w * 0.9 then face = self.small_label_face end
    centerText(bb, face, label, x, y, w, h, fg)
    if key.hold then
        local hl = key.hold.label or key.hold[1]
        local cw = textW(self.corner_face, hl)
        local _, casc = self.corner_face.ftsize:getHeightAndAscender()
        local pad = math.floor(Screen:scaleBySize(4))
        RenderText:renderUtf8Text(bb, x + w - cw - pad, y + pad + casc, self.corner_face, hl, true, false,
            pressed and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_DARK_GRAY)
    end
end

function Keypad:paintTabs(bb, ox, oy)
    for i, page in ipairs(self.pages) do
        local tx, ty, tw, th = self:tabRect(i)
        tx, ty = ox + tx, oy + ty
        local selected = i == self.page
        bb:paintRect(tx, ty, tw, th, Blitbuffer.COLOR_WHITE)
        centerText(bb, selected and self.tab_bold_face or self.tab_face, page.name, tx, ty, tw, th - 4,
            selected and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY)
        if selected then
            local barH = math.max(2, math.floor(Screen:scaleBySize(3)))
            bb:paintRect(tx + math.floor(tw * 0.15), ty + th - barH - 1, math.floor(tw * 0.7), barH, Blitbuffer.COLOR_BLACK)
        end
    end
    bb:paintRect(ox, oy + self.tab_height - 1, self.width, 1, Blitbuffer.COLOR_GRAY)
end

function Keypad:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)
    self:paintTabs(bb, x, y)
    local rows = self:grid()
    for r, row in ipairs(rows) do
        for c, key in ipairs(row) do
            self:paintKey(bb, x, y, key, r, c, self.pressed and self.pressed[1] == r and self.pressed[2] == c)
        end
    end
end
Safe.guardPaint(Keypad)

-- Redraw one key on screen (fast refresh of its rectangle only).
function Keypad:refreshKey(r, c, refresh)
    local kx, ky, kw, kh = self:keyRect(r, c)
    local rect = Geom:new{ x = self.dimen.x + kx, y = self.dimen.y + ky, w = kw, h = kh }
    self:paintKey(Screen.bb, self.dimen.x, self.dimen.y, self.pages[self.page].rows[r][c], r, c,
        self.pressed and self.pressed[1] == r and self.pressed[2] == c)
    UIManager:setDirty(nil, refresh or "fast", rect)
end

function Keypad:refresh(refresh)
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, refresh or "ui", self.dimen)
end

function Keypad:setPage(i)
    if i == self.page then return end
    self.page = i
    if self.onPage then self.onPage(i) end
    self:refresh("ui")
end

-- Brief inverted flash of a key, then run the action.
function Keypad:press(r, c, key)
    self.pressed = { r, c }
    self:refreshKey(r, c, "fast")
    UIManager:forceRePaint()
    self.pressed = nil
    self:refreshKey(r, c, "fast")
    if self.onKey then require("mathpad.ui.safe").call(self.onKey, key) end
end

function Keypad:onTapKey(_, ges)
    local kind, a, r, c = self:hit(ges.pos.x, ges.pos.y)
    if kind == "tab" then
        self:setPage(a)
        return true
    end
    if kind == "key" then
        self:press(r, c, a)
        return true
    end
    return false
end

function Keypad:onHoldKey(_, ges)
    local kind, a, r, c = self:hit(ges.pos.x, ges.pos.y)
    if kind == "key" then
        self.hold_handled = true
        self:press(r, c, a.hold or a)
        return true
    end
    return kind ~= nil
end

function Keypad:onHoldReleaseKey()
    if self.hold_handled then
        self.hold_handled = nil
        return true
    end
    return false
end

return Keypad
