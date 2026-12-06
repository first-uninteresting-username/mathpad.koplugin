--[[
Typesetting of the 2-D boxes from cas.printer onto a BlitBuffer.

  local MathView = require("ui/mathview")
  local laid = MathView.layout(boxes, 22)    -- font size (KOReader units)
  laid.w, laid.h, laid.asc                   -- size and baseline (pixels)
  MathView.draw(bb, laid, x, y, color)       -- top-left corner

  MathWidget:new{ expr = e, size = 22, max_width = w }  -- a widget

Variables are set in the italic serif face, everything else upright.
Fraction bars, radicals and matrix brackets are drawn as lines.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local RenderText = require("ui/rendertext")
local Widget = require("ui/widget/widget")
local Screen = Device.screen

local Printer = require("mathpad.cas.printer")

local REGULAR = "NotoSerif-Regular.ttf"
local ITALIC = "NotoSerif-Italic.ttf"
local MIN_SIZE = 9

local MathView = {}

local faceCache = {}
local function face(italic, size)
    size = math.max(MIN_SIZE, math.floor(size + 0.5))
    local k = (italic and "i" or "r") .. size
    local f = faceCache[k]
    if not f then
        f = Font:getFace(italic and ITALIC or REGULAR, size)
        faceCache[k] = f
    end
    return f
end

local function metrics(f)
    local h, asc = f.ftsize:getHeightAndAscender()
    return math.ceil(h), math.ceil(asc)
end

local function textWidth(f, s)
    if s == "" then return 0 end
    return math.ceil(RenderText:sizeUtf8Text(0, Screen:getWidth() * 4, f, s, true, false).x)
end

-- Pixel size of a font size (for drawing proportions).
local function px(size) return Screen:scaleBySize(size) end

local layout

local function layoutText(b, size)
    local f = face(b.italic, size)
    local h, asc = metrics(f)
    local w = textWidth(f, b.s)
    -- a little room after italic letters so they do not touch what follows
    if b.italic then w = w + math.floor(px(size) * 0.05) end
    return { kind = "text", w = w, h = h, asc = asc, face = f, s = b.s }
end

layout = function(b, size)
    local t = b.t
    if t == "text" then return layoutText(b, size) end
    if t == "row" then
        local items, x, asc, desc = {}, 0, 0, 0
        for i, child in ipairs(b.items) do
            local l = layout(child, size)
            l.dx = x
            items[i] = l
            x = x + l.w
            asc = math.max(asc, l.asc)
            desc = math.max(desc, l.h - l.asc)
        end
        return { kind = "row", w = x, h = asc + desc, asc = asc, items = items }
    end
    if t == "frac" then
        local s2 = math.max(MIN_SIZE, size * 0.85)
        local n, d = layout(b.num, s2), layout(b.den, s2)
        local p = px(size)
        local thick = math.max(1, math.floor(p / 16))
        local gap = math.max(1, math.floor(p * 0.12))
        local pad = math.floor(p * 0.12)
        local w = math.max(n.w, d.w) + 2 * pad
        local barY = n.h + gap
        local axis = math.floor(metrics(face(false, size)) * 0.25)
        local asc = barY + math.floor(thick / 2) + axis
        local h = barY + thick + gap + d.h
        return { kind = "frac", w = w, h = h, asc = asc, num = n, den = d, barY = barY, thick = thick,
            gap = gap, numX = math.floor((w - n.w) / 2), denX = math.floor((w - d.w) / 2) }
    end
    if t == "sup" then
        local base = layout(b.base, size)
        local e = layout(b.exp, math.max(MIN_SIZE, size * 0.7))
        local _, baseAsc = metrics(face(false, size))
        local raise = math.floor(baseAsc * 0.5)
        -- exponent baseline sits `raise` above the base baseline, or higher if the base is tall
        if base.asc > baseAsc then raise = raise + (base.asc - baseAsc) end
        local asc = math.max(base.asc, raise + e.asc)
        local desc = math.max(base.h - base.asc, e.h - e.asc - raise)
        local gap = math.floor(px(size) * 0.04)
        return { kind = "sup", w = base.w + gap + e.w, h = asc + desc, asc = asc, base = base, exp = e,
            expX = base.w + gap, expBaseline = asc - raise }
    end
    if t == "sqrt" then
        local body = layout(b.body, size)
        local p = px(size)
        local thick = math.max(1, math.floor(p / 16))
        local gap = math.max(2, math.floor(p * 0.12))
        local signW = math.floor(p * 0.55)
        local index = b.index and layout(b.index, math.max(MIN_SIZE, size * 0.55)) or nil
        local indexW = index and math.max(0, index.w - math.floor(signW * 0.4)) or 0
        local asc = body.asc + gap + thick
        local desc = body.h - body.asc + math.floor(gap / 2)
        local pad = math.floor(p * 0.08)
        return { kind = "sqrt", w = indexW + signW + body.w + pad, h = asc + desc, asc = asc, body = body,
            thick = thick, gap = gap, signW = signW, index = index, indexW = indexW, pad = pad }
    end
    if t == "paren" then
        local body = layout(b.body, size)
        local lineH, lineAsc = metrics(face(false, size))
        local p = px(size)
        local tall = body.h > lineH * 1.15
        local glyphSize = size
        if tall then glyphSize = size * body.h / lineH * 1.05 end
        local fo = face(false, glyphSize)
        local gh, gasc = metrics(fo)
        local lw = textWidth(fo, b.open)
        local rw = textWidth(fo, b.close)
        if b.open == "|" then lw = math.max(lw, math.floor(p * 0.3)) end
        if b.close == "|" then rw = math.max(rw, math.floor(p * 0.3)) end
        -- centre the bracket glyphs on the body
        local bodyMid = body.asc - math.floor(body.h / 2)
        local glyphMid = gasc - math.floor(gh / 2)
        local shift = glyphMid - bodyMid -- glyph baseline offset relative to body baseline
        local asc = math.max(body.asc, gasc - shift, lineAsc)
        local desc = math.max(body.h - body.asc, gh - gasc + shift, lineH - lineAsc)
        return { kind = "paren", w = lw + body.w + rw, h = asc + desc, asc = asc, body = body, face = fo,
            open = b.open, close = b.close, lw = lw, rw = rw, shift = shift, tall = tall,
            gh = gh, gasc = gasc, thick = math.max(1, math.floor(p / 16)) }
    end
    if t == "matrix" then
        local s2 = math.max(MIN_SIZE, size * 0.9)
        local p = px(size)
        local colW, rowAsc, rowDesc = {}, {}, {}
        local cells = {}
        for r, row in ipairs(b.rows) do
            cells[r] = {}
            rowAsc[r], rowDesc[r] = 0, 0
            for c, cell in ipairs(row) do
                local l = layout(cell, s2)
                cells[r][c] = l
                colW[c] = math.max(colW[c] or 0, l.w)
                rowAsc[r] = math.max(rowAsc[r], l.asc)
                rowDesc[r] = math.max(rowDesc[r], l.h - l.asc)
            end
        end
        local hgap, vgap = math.floor(p * 0.8), math.floor(p * 0.25)
        local bracket = math.floor(p * 0.35)
        local w = bracket * 2
        for c = 1, #colW do w = w + colW[c] + (c > 1 and hgap or 0) end
        w = w + math.floor(p * 0.3)
        local h = 0
        local rowY = {}
        for r = 1, #cells do
            rowY[r] = h
            h = h + rowAsc[r] + rowDesc[r] + (r < #cells and vgap or 0)
        end
        local axis = math.floor(metrics(face(false, size)) * 0.25)
        local asc = math.floor(h / 2) + axis
        return { kind = "matrix", w = w, h = h, asc = asc, cells = cells, colW = colW, rowY = rowY,
            rowAsc = rowAsc, hgap = hgap, bracket = bracket, thick = math.max(1, math.floor(p / 16)) }
    end
    return layoutText({ s = "?" }, size)
end
MathView.layout = layout

-- Lines ---------------------------------------------------------------------------

-- A line of the given thickness (square brush).
local function line(bb, x0, y0, x1, y1, thick, color)
    x0, y0, x1, y1 = math.floor(x0 + 0.5), math.floor(y0 + 0.5), math.floor(x1 + 0.5), math.floor(y1 + 0.5)
    local dx, dy = math.abs(x1 - x0), -math.abs(y1 - y0)
    local sx = x0 < x1 and 1 or -1
    local sy = y0 < y1 and 1 or -1
    local err = dx + dy
    local half = math.floor(thick / 2)
    while true do
        bb:paintRect(x0 - half, y0 - half, thick, thick, color)
        if x0 == x1 and y0 == y1 then break end
        local e2 = 2 * err
        if e2 >= dy then
            err = err + dy
            x0 = x0 + sx
        end
        if e2 <= dx then
            err = err + dx
            y0 = y0 + sy
        end
    end
end
MathView.line = line

-- Drawing ------------------------------------------------------------------------------

local draw
draw = function(bb, l, x, y, color)
    local k = l.kind
    if k == "text" then
        if l.s ~= "" then
            RenderText:renderUtf8Text(bb, x, y + l.asc, l.face, l.s, true, false, color)
        end
    elseif k == "row" then
        for _, item in ipairs(l.items) do
            draw(bb, item, x + item.dx, y + l.asc - item.asc, color)
        end
    elseif k == "frac" then
        draw(bb, l.num, x + l.numX, y, color)
        bb:paintRect(x + math.floor(l.thick), y + l.barY, l.w - 2 * math.floor(l.thick), l.thick, color)
        draw(bb, l.den, x + l.denX, y + l.barY + l.thick + l.gap, color)
    elseif k == "sup" then
        draw(bb, l.base, x, y + l.asc - l.base.asc, color)
        draw(bb, l.exp, x + l.expX, y + l.expBaseline - l.exp.asc, color)
    elseif k == "sqrt" then
        local bx = x + l.indexW
        local top = y + math.floor(l.thick / 2)
        local bottom = y + l.h - 1
        local signW = l.signW
        local midY = y + l.asc + math.floor((l.h - l.asc) * 0.0) - math.floor(l.body.asc * 0.35)
        local t = l.thick
        -- tick, down-stroke, up-stroke, bar
        line(bb, bx, midY, bx + signW * 0.25, midY - t, t, color)
        line(bb, bx + signW * 0.25, midY - t, bx + signW * 0.5, bottom - t, t + 1, color)
        line(bb, bx + signW * 0.5, bottom - t, bx + signW - 1, top, t, color)
        line(bb, bx + signW - 1, top, bx + signW + l.body.w + l.pad, top, t, color)
        if l.index then
            draw(bb, l.index, x, midY - l.index.h - math.floor(t / 2), color)
        end
        draw(bb, l.body, bx + signW, y + l.asc - l.body.asc, color)
    elseif k == "paren" then
        local baseline = y + l.asc
        local glyphBaseline = baseline + l.shift
        local function bracket(ch, bx, w)
            if ch == "|" then
                local top = y + math.max(0, l.asc - l.body.asc - 2)
                local bottom = y + l.asc + (l.body.h - l.body.asc) + 2
                if not l.tall then
                    top = glyphBaseline - l.gasc + math.floor(l.gh * 0.15)
                    bottom = glyphBaseline - l.gasc + math.floor(l.gh * 0.95)
                end
                local cx = bx + math.floor(w / 2)
                bb:paintRect(cx, top, l.thick, bottom - top, color)
            else
                RenderText:renderUtf8Text(bb, bx, glyphBaseline, l.face, ch, true, false, color)
            end
        end
        bracket(l.open, x, l.lw)
        draw(bb, l.body, x + l.lw, baseline - l.body.asc, color)
        bracket(l.close, x + l.lw + l.body.w, l.rw)
    elseif k == "matrix" then
        local t = l.thick
        local br = l.bracket
        -- brackets
        bb:paintRect(x + t, y, t, l.h, color)
        bb:paintRect(x + t, y, br - t, t, color)
        bb:paintRect(x + t, y + l.h - t, br - t, t, color)
        local rx = x + l.w - 2 * t
        bb:paintRect(rx, y, t, l.h, color)
        bb:paintRect(rx - br + 2 * t, y, br - t, t, color)
        bb:paintRect(rx - br + 2 * t, y + l.h - t, br - t, t, color)
        local cx = x + br
        for c = 1, #l.colW do
            for r = 1, #l.cells do
                local cell = l.cells[r][c]
                if cell then
                    -- right-align numbers in a column
                    local ox = cx + l.colW[c] - cell.w
                    draw(bb, cell, ox, y + l.rowY[r] + l.rowAsc[r] - cell.asc, color)
                end
            end
            cx = cx + l.colW[c] + l.hgap
        end
    end
end
MathView.draw = draw

-- Lay out an expression, shrinking the font until it fits max_width (down to
-- min_size). Returns the layout, or nil if it does not fit.
function MathView.fit(e, size, maxWidth, minSize, opts)
    local boxes = Printer.boxes(e, opts)
    local s = size
    minSize = minSize or math.max(MIN_SIZE, math.floor(size * 0.7))
    while true do
        local l = layout(boxes, s)
        if not maxWidth or l.w <= maxWidth then return l, s end
        if s <= minSize then return nil end
        s = math.max(minSize, s - 2)
    end
end

-- Widget ------------------------------------------------------------------------------

local MathWidget = Widget:extend{
    expr = nil,
    size = 22,
    max_width = nil,
    color = nil,
    opts = nil,
}

function MathWidget:init()
    local l = MathView.fit(self.expr, self.size, self.max_width, nil, self.opts)
    if not l then
        -- too wide even when shrunk: linear text
        l = layout({ t = "text", s = Printer.linear(self.expr, self.opts) }, self.size * 0.8)
    end
    self.laid = l
    self.dimen = Geom:new{ w = l.w, h = l.h }
end

function MathWidget:getSize()
    return self.dimen
end

function MathWidget:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    draw(bb, self.laid, x, y, self.color or Blitbuffer.COLOR_BLACK)
end

MathView.MathWidget = MathWidget
MathView.face = face
MathView.metrics = metrics
MathView.textWidth = textWidth

return MathView
