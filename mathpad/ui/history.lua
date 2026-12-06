--[[
The calculator history: entries stacked from the bottom up (newest at the
bottom, like a console). Each entry shows its input (small, grey), the
result typeset in 2-D (right-aligned), the decimal value when it adds
something, and notes. Errors show the message with a mark under the place
in the input where it happened.

Tap an entry → on_tap(entry); hold → on_hold(entry); swipe up/down scrolls.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen
local Safe = require("mathpad.ui.safe")

local MathView = require("mathpad.ui.mathview")
local E = require("mathpad.cas.expr")
local Printer = require("mathpad.cas.printer")
local Pc = require("mathpad.cas.parser")

local HistoryView = InputContainer:extend{
    width = nil,
    height = nil,
    entries = nil,
    digits = 10,
    font_size = 22,
    on_tap = nil,
    on_hold = nil,
}

function HistoryView:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.entries = self.entries or {}
    self.bottom = #self.entries -- index of the entry at the bottom of the view
    self.input_face = Font:getFace("x_smallinfofont", 15)
    self.small_face = Font:getFace("x_smallinfofont", 15)
    self.note_face = Font:getFace("NotoSans-Italic.ttf", 13)
    self.error_face = Font:getFace("x_smallinfofont", 16)
    self.more_face = Font:getFace("x_smallinfofont", 12)
    self.pad = math.floor(Screen:scaleBySize(10))
    local range = function() return self.dimen end
    self.ges_events = {
        TapEntry = { GestureRange:new{ ges = "tap", range = range } },
        HoldEntry = { GestureRange:new{ ges = "hold", range = range } },
        HoldReleaseEntry = { GestureRange:new{ ges = "hold_release", range = range } },
        SwipeHistory = { GestureRange:new{ ges = "swipe", range = range } },
    }
end

function HistoryView:getSize() return Geom:new{ w = self.width, h = self.height } end

-- Layout of one entry (cached) ----------------------------------------------------------

local function textHeight(face)
    local h = face.ftsize:getHeightAndAscender()
    return math.ceil(h)
end

local function wrapped(text, face, width, color)
    return TextBoxWidget:new{
        text = text,
        face = face,
        width = width,
        fgcolor = color,
        alignment = "left",
    }
end

-- The expression shown as the result of an entry.
local function displayExpr(entry)
    local e = entry.display
    if entry.kind == "assign" then
        return E.eq(E.sym(entry.name), e), "≔"
    end
    if entry.kind == "define" then
        local params = {}
        for i, p in ipairs(entry.params or {}) do params[i] = E.sym(p) end
        return E.eq(E.fn(entry.name, params), e), "≔"
    end
    return e
end

function HistoryView:layoutEntry(entry)
    local key = self.width .. ":" .. self.font_size .. ":" .. self.digits
    if entry._layout and entry._layout.key == key then return entry._layout end
    local pad = self.pad
    local inner = self.width - 2 * pad
    local L = { key = key, parts = {} }
    local y = math.floor(pad / 2)
    local function add(part, h)
        part.y = y
        L.parts[#L.parts + 1] = part
        y = y + h
    end
    -- input
    local ih = textHeight(self.input_face)
    add({ kind = "input", text = entry.input }, ih)
    if entry.error then
        local box = wrapped("⚠ " .. entry.error, self.error_face, inner, Blitbuffer.COLOR_BLACK)
        add({ kind = "box", box = box, x = pad }, box:getSize().h)
    else
        local e, assignSign = displayExpr(entry)
        local opts = { digits = self.digits, bareList = true }
        local l = e and MathView.fit(e, self.font_size, inner, math.max(12, self.font_size - 8), opts)
        if l then
            if assignSign then
                -- show ≔ instead of = for assignments and definitions
                l = MathView.layout({ t = "row", items = { Printer.boxes(e.args[1], opts), { t = "text", s = " ≔ " },
                    Printer.boxes(e.args[2], opts) } }, self.font_size)
                if l.w > inner then l = nil end
            end
        end
        if l then
            add({ kind = "math", laid = l, x = self.width - pad - l.w }, l.h + math.floor(pad / 3))
        elseif e then
            local text = Printer.linear(e, { digits = self.digits })
            if assignSign then text = text:gsub(" = ", " ≔ ", 1) end
            local box = wrapped(text, Font:getFace("NotoSans-Regular.ttf", math.max(14, self.font_size - 4)), inner)
            add({ kind = "box", box = box, x = pad }, box:getSize().h)
        end
        if entry.approx then
            local text = "≈ " .. HistoryView.approxText(entry.approx, self.digits)
            local w = RenderText:sizeUtf8Text(0, Screen:getWidth() * 2, self.small_face, text, true, false).x
            if w <= inner then
                add({ kind = "text", text = text, face = self.small_face, x = self.width - pad - w,
                    color = Blitbuffer.COLOR_DARK_GRAY }, textHeight(self.small_face))
            else
                local box = wrapped(text, self.small_face, inner, Blitbuffer.COLOR_DARK_GRAY)
                add({ kind = "box", box = box, x = pad }, box:getSize().h)
            end
        end
    end
    for _, note in ipairs(entry.notes or {}) do
        local box = wrapped(note, self.note_face, inner, Blitbuffer.COLOR_DARK_GRAY)
        add({ kind = "box", box = box, x = pad }, box:getSize().h)
    end
    L.h = y + math.floor(pad / 2)
    entry._layout = L
    return L
end

-- Decimal value as text: solutions as a plain list of values, real minus signs.
function HistoryView.approxText(e, digits)
    local text
    if e.k == "list" and #e.args > 0 and e.args[1].k == "eq" then
        local parts = {}
        for i, eq in ipairs(e.args) do parts[i] = Printer.linear(eq.args[2], { digits = digits }) end
        text = table.concat(parts, ",  ")
    elseif e.k == "eq" then
        text = Printer.linear(e.args[2], { digits = digits })
    else
        text = Printer.linear(e, { digits = digits })
    end
    return (text:gsub("%-", "−"))
end

-- Painting -------------------------------------------------------------------------------

function HistoryView:paintEntry(bb, entry, L, x, y)
    local pad = self.pad
    for _, part in ipairs(L.parts) do
        local py = y + part.y
        if part.kind == "input" then
            local h, asc = self.input_face.ftsize:getHeightAndAscender()
            local text = part.text
            RenderText:renderUtf8Text(bb, x + pad, py + asc, self.input_face, text, true, false,
                Blitbuffer.COLOR_DARK_GRAY, self.width - 2 * pad)
            if entry.error and entry.errorPos then
                -- underline the character where the error is
                local chars = Pc.chars(text)
                local before = table.concat(chars, "", 1, math.min(#chars, entry.errorPos - 1))
                local cx = RenderText:sizeUtf8Text(0, Screen:getWidth() * 2, self.input_face, before, true, false).x
                local ch = chars[entry.errorPos] or " "
                local cw = math.max(Screen:scaleBySize(6),
                    RenderText:sizeUtf8Text(0, Screen:getWidth(), self.input_face, ch, true, false).x)
                if cx + cw <= self.width - 2 * pad then
                    bb:paintRect(x + pad + cx, py + math.ceil(h) - 2, cw, 2, Blitbuffer.COLOR_BLACK)
                end
            end
        elseif part.kind == "math" then
            MathView.draw(bb, part.laid, x + part.x, py, Blitbuffer.COLOR_BLACK)
        elseif part.kind == "text" then
            local _, asc = part.face.ftsize:getHeightAndAscender()
            RenderText:renderUtf8Text(bb, x + part.x, py + asc, part.face, part.text, true, false, part.color)
        elseif part.kind == "box" then
            part.box:paintTo(bb, x + part.x, py)
        end
    end
end

function HistoryView:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)
    self.visible = {}
    local n = #self.entries
    if self.bottom > n then self.bottom = n end
    if n == 0 then
        local box = wrapped(_("Type an expression and press EXE.\n\nTap a result to use it again; hold it for more.\nSwipe up or down to scroll."),
            self.small_face, self.width - 4 * self.pad, Blitbuffer.COLOR_DARK_GRAY)
        local s = box:getSize()
        box:paintTo(bb, x + 2 * self.pad, y + math.floor((self.height - s.h) / 2))
        return
    end
    -- paint into a viewport so entries cut at the top do not spill out
    local view = bb:viewport(x, y, self.width, self.height)
    local cy = self.height
    local i = self.bottom
    local topIndex = i
    while i >= 1 and cy > 0 do
        local entry = self.entries[i]
        local L = self:layoutEntry(entry)
        cy = cy - L.h
        self:paintEntry(view, entry, L, 0, cy)
        self.visible[#self.visible + 1] = { entry = entry, index = i, y = y + math.max(cy, 0),
            h = L.h + math.min(cy, 0) }
        -- separator above the entry
        if cy > 0 then
            view:paintRect(self.pad, cy, self.width - 2 * self.pad, 1, Blitbuffer.COLOR_LIGHT_GRAY)
        end
        topIndex = i
        i = i - 1
    end
    -- "more" markers
    local function marker(text, atTop)
        local w = RenderText:sizeUtf8Text(0, self.width, self.more_face, text, true, false).x
        local h, asc = self.more_face.ftsize:getHeightAndAscender()
        -- top marker on the right (entries start with their input on the left),
        -- bottom marker on the left (entries end with right-aligned results)
        local mx = atTop and (self.width - self.pad - w) or self.pad
        local my = atTop and 2 or (self.height - math.ceil(h) - 2)
        view:paintRect(mx - 4, my, w + 8, math.ceil(h), Blitbuffer.COLOR_WHITE)
        RenderText:renderUtf8Text(view, mx, my + asc, self.more_face, text, true, false, Blitbuffer.COLOR_DARK_GRAY)
    end
    local hiddenAbove = topIndex - 1
    if cy < 0 then hiddenAbove = hiddenAbove + 1 end
    if hiddenAbove > 0 then marker(T(_("▲ %1 earlier"), hiddenAbove), true) end
    if self.bottom < n then marker(T(_("▼ %1 newer"), n - self.bottom), false) end
end
Safe.guardPaint(HistoryView)

function HistoryView:refresh()
    if not self.dimen.x then return end
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, "ui", self.dimen)
end

-- Content -----------------------------------------------------------------------------------

function HistoryView:add(entry)
    self.entries[#self.entries + 1] = entry
    self.bottom = #self.entries
end

function HistoryView:invalidate()
    for _, e in ipairs(self.entries) do e._layout = nil end
end

function HistoryView:scroll(delta)
    local n = #self.entries
    local b = math.max(1, math.min(n, self.bottom + delta))
    if b ~= self.bottom then
        self.bottom = b
        self:refresh()
    end
end

-- Number of entries that fit on one screen at the current position.
function HistoryView:pageSize()
    return math.max(1, #(self.visible or {}) - 1)
end

function HistoryView:entryAt(pos)
    for _, v in ipairs(self.visible or {}) do
        if pos.y >= v.y and pos.y < v.y + v.h then return v.entry, v.index end
    end
    return nil
end

function HistoryView:onTapEntry(_, ges)
    local entry, index = self:entryAt(ges.pos)
    if entry and self.on_tap then Safe.call(self.on_tap, entry, index) end
    return true
end

function HistoryView:onHoldEntry(_, ges)
    local entry, index = self:entryAt(ges.pos)
    if entry and self.on_hold then
        self.hold_handled = true
        Safe.call(self.on_hold, entry, index)
    end
    return true
end

function HistoryView:onHoldReleaseEntry()
    if self.hold_handled then
        self.hold_handled = nil
        return true
    end
    return false
end

function HistoryView:onSwipeHistory(_, ges)
    if ges.direction == "south" then
        self:scroll(-self:pageSize())
        return true
    elseif ges.direction == "north" then
        self:scroll(self:pageSize())
        return true
    end
    return false
end

return HistoryView
