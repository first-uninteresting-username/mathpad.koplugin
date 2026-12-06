--[[
The plot area of the Graph tab.

curves: list of { kind = "fx" | "param" | "polar", f = function, g = function
(param only), style = index, tmin, tmax }. Functions take and return Lua
numbers (NaN where undefined).

Sampling is adaptive: segments are subdivided where the curve bends or
jumps; a jump whose midpoint does not lie between its ends is treated as a
discontinuity (an asymptote) and not connected.

Gestures: drag to pan, pinch/spread to zoom, tap to trace.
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

local Printer = require("mathpad.cas.printer")
local Safe = require("mathpad.ui.safe")

local Plot = InputContainer:extend{
    width = nil,
    height = nil,
    xmin = -10, xmax = 10, ymin = -10, ymax = 10,
    curves = nil,
    points = nil,     -- { {x, y, label}, ... } from programs
    markers = nil,    -- { {x, y, label}, ... } from analysis
    shade = nil,      -- { curve, a, b }
    trace = nil,      -- { curve index, x, y }
    on_change = nil,  -- view changed (to save it)
    on_tap = nil,     -- function(x, y) in graph coordinates
}

-- Line styles: dash pattern (pixels on, off; nil = solid) and thickness
-- factor; colours for colour screens.
Plot.STYLES = {
    { name = "solid", dash = nil, width = 1.0, rgb = { 0x00, 0x00, 0x00 } },
    { name = "dashed", dash = { 14, 8 }, width = 1.0, rgb = { 0xD0, 0x20, 0x20 } },
    { name = "dotted", dash = { 3, 6 }, width = 1.3, rgb = { 0x20, 0x40, 0xD0 } },
    { name = "thick", dash = nil, width = 1.9, rgb = { 0x10, 0x90, 0x30 } },
    { name = "dash-dot", dash = { 14, 6, 3, 6 }, width = 1.0, rgb = { 0xA0, 0x30, 0xB0 } },
    { name = "long dash", dash = { 24, 10 }, width = 1.4, rgb = { 0xE0, 0x80, 0x00 } },
}

function Plot:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.curves = self.curves or {}
    self.points = self.points or {}
    self.markers = self.markers or {}
    self.label_face = Font:getFace("x_smallinfofont", 12)
    self.line_w = math.max(2, math.floor(Screen:scaleBySize(2)))
    self.color = Screen.isColorEnabled and Screen:isColorEnabled() or false
    local range = function() return self.dimen end
    self.ges_events = {
        TapPlot = { GestureRange:new{ ges = "tap", range = range } },
        PanPlot = { GestureRange:new{ ges = "pan", range = range } },
        PanReleasePlot = { GestureRange:new{ ges = "pan_release", range = range } },
        SwipePlot = { GestureRange:new{ ges = "swipe", range = range } },
        SpreadPlot = { GestureRange:new{ ges = "spread", range = range } },
        PinchPlot = { GestureRange:new{ ges = "pinch", range = range } },
        HoldPlot = { GestureRange:new{ ges = "hold", range = range } },
    }
end

function Plot:getSize() return Geom:new{ w = self.width, h = self.height } end

-- Coordinates ---------------------------------------------------------------------------

function Plot:toPx(x, y)
    local px = (x - self.xmin) / (self.xmax - self.xmin) * (self.width - 1)
    local py = (self.ymax - y) / (self.ymax - self.ymin) * (self.height - 1)
    return px, py
end

function Plot:fromPx(px, py)
    local x = self.xmin + px / (self.width - 1) * (self.xmax - self.xmin)
    local y = self.ymax - py / (self.height - 1) * (self.ymax - self.ymin)
    return x, y
end

-- "Nice" tick step: 1, 2 or 5 × 10^k giving about `target` ticks.
function Plot.niceStep(range, target)
    local raw = range / (target or 8)
    local p = 10 ^ math.floor(math.log10(raw))
    local m = raw / p
    local step
    if m < 1.5 then step = 1 elseif m < 3.5 then step = 2 elseif m < 7.5 then step = 5 else step = 10 end
    return step * p
end

function Plot:setWindow(xmin, xmax, ymin, ymax)
    if not (xmin < xmax and ymin < ymax) then return false end
    if xmax - xmin < 1e-12 or ymax - ymin < 1e-12 or xmax - xmin > 1e12 or ymax - ymin > 1e12 then return false end
    self.xmin, self.xmax, self.ymin, self.ymax = xmin, xmax, ymin, ymax
    if self.on_change then self.on_change() end
    return true
end

function Plot:zoom(factor, cx, cy)
    cx = cx or (self.xmin + self.xmax) / 2
    cy = cy or (self.ymin + self.ymax) / 2
    return self:setWindow(cx - (cx - self.xmin) / factor, cx + (self.xmax - cx) / factor,
        cy - (cy - self.ymin) / factor, cy + (self.ymax - cy) / factor)
end

-- Move the view by a pixel offset (content follows the finger).
function Plot:panBy(dxPx, dyPx)
    local dx = -dxPx / (self.width - 1) * (self.xmax - self.xmin)
    local dy = dyPx / (self.height - 1) * (self.ymax - self.ymin)
    return self:setWindow(self.xmin + dx, self.xmax + dx, self.ymin + dy, self.ymax + dy)
end

-- Sampling -------------------------------------------------------------------------------

local function finite(v) return v == v and v ~= math.huge and v ~= -math.huge end

local function safeCall(f, x)
    local ok, v = pcall(f, x)
    if not ok or type(v) ~= "number" then return 0 / 0 end
    return v
end

-- Polyline pieces (arrays of px, py) for y = f(x).
--
-- Between neighbouring samples the segment is subdivided while it jumps more
-- than a few pixels on screen. Segments entirely above or below the view are
-- not refined. A jump still visible after MAX_DEPTH halvings (a segment far
-- narrower than a pixel) is a discontinuity: a pole like tan's or a step like
-- floor's, and the pieces are not connected there.
local MAX_DEPTH = 18

function Plot:sampleFx(f)
    local pieces = {}
    local current = nil
    local H = self.height
    local ylimit = H * 4
    local function pxOf(x, y)
        local px, py = self:toPx(x, y)
        if py > ylimit then py = ylimit elseif py < -ylimit + H then py = -ylimit + H end
        return px, py
    end
    local function startPiece() current = {}; pieces[#pieces + 1] = current end
    local function addPoint(px, py)
        if not current then startPiece() end
        current[#current + 1] = px
        current[#current + 1] = py
    end
    local function endPiece() current = nil end
    local budget
    -- the point nearest to `bad` (where f is undefined) at which f is still
    -- defined, starting from `good`
    local function boundary(good, bad)
        for _ = 1, 30 do
            local m = (good + bad) / 2
            if finite(safeCall(f, m)) then good = m else bad = m end
        end
        return good
    end
    -- refine between (x0, y0) and (x1, y1), both finite; adds the end point
    local function refine(x0, y0, x1, y1, depth)
        budget = budget - 1
        local _, py0 = self:toPx(x0, y0)
        local _, py1 = self:toPx(x1, y1)
        -- off screen on the same side: a straight (clamped) line is fine
        if (py0 < 0 and py1 < 0) or (py0 > H and py1 > H) then
            addPoint(pxOf(x1, y1))
            return
        end
        local jump = math.abs(py1 - py0)
        if jump <= 3 or budget <= 0 then
            addPoint(pxOf(x1, y1))
            return
        end
        if depth >= MAX_DEPTH then
            -- still jumping across a sub-pixel width. Between two visible
            -- points that is a step (floor); from above the view to below it
            -- a pole (tan). One end off screen on one side only is just a
            -- steep curve leaving the view (ln near 0): connect it.
            local vis0 = py0 >= 0 and py0 <= H
            local vis1 = py1 >= 0 and py1 <= H
            local opposite = (py0 < 0 and py1 > H) or (py1 < 0 and py0 > H)
            if (vis0 and vis1) or opposite then endPiece() end
            addPoint(pxOf(x1, y1))
            return
        end
        local xm = (x0 + x1) / 2
        local ym = safeCall(f, xm)
        if not finite(ym) then
            -- undefined in between: draw up to the edges of the gap
            local xl = boundary(x0, xm)
            refine(x0, y0, xl, safeCall(f, xl), depth + 1)
            endPiece()
            local xr = boundary(x1, xm)
            addPoint(pxOf(xr, safeCall(f, xr)))
            refine(xr, safeCall(f, xr), x1, y1, depth + 1)
            return
        end
        refine(x0, y0, xm, ym, depth + 1)
        refine(xm, ym, x1, y1, depth + 1)
    end
    local n = math.max(100, math.floor(self.width / 2))
    local prevX, prevY = nil, nil
    for i = 0, n do
        local x = self.xmin + (self.xmax - self.xmin) * i / n
        local y = safeCall(f, x)
        if finite(y) then
            if prevX and finite(prevY) then
                budget = 400
                refine(prevX, prevY, x, y, 0)
            elseif prevX then
                -- coming out of an undefined stretch: start at its edge
                endPiece()
                local xs = boundary(x, prevX)
                addPoint(pxOf(xs, safeCall(f, xs)))
                budget = 400
                refine(xs, safeCall(f, xs), x, y, 0)
            else
                endPiece()
                addPoint(pxOf(x, y))
            end
        else
            if prevX and finite(prevY) then
                -- going into an undefined stretch: end at its edge
                local xe = boundary(prevX, x)
                budget = 400
                refine(prevX, prevY, xe, safeCall(f, xe), 0)
            end
            endPiece()
        end
        prevX, prevY = x, y
    end
    return pieces
end

-- Parametric / polar curves: points along t.
function Plot:sampleParam(fx, fy, tmin, tmax)
    local pieces, current = {}, nil
    local n = 1500
    local prevPx, prevPy
    local W, H = self.width, self.height
    for i = 0, n do
        local t = tmin + (tmax - tmin) * i / n
        local x, y = safeCall(fx, t), safeCall(fy, t)
        if finite(x) and finite(y) then
            local px, py = self:toPx(x, y)
            px = math.max(-W * 4, math.min(W * 5, px))
            py = math.max(-H * 4, math.min(H * 5, py))
            if current and prevPx and (math.abs(px - prevPx) > W or math.abs(py - prevPy) > H) then
                current = nil -- a jump: do not connect
            end
            if not current then current = {}; pieces[#pieces + 1] = current end
            current[#current + 1] = px
            current[#current + 1] = py
            prevPx, prevPy = px, py
        else
            current = nil
        end
    end
    return pieces
end

function Plot:sampleCurve(c)
    if c.kind == "fx" then return self:sampleFx(c.f) end
    if c.kind == "param" then return self:sampleParam(c.f, c.g, c.tmin or 0, c.tmax or 2 * math.pi) end
    if c.kind == "polar" then
        local r = c.f
        return self:sampleParam(function(t) return safeCall(r, t) * math.cos(t) end,
            function(t) return safeCall(r, t) * math.sin(t) end, c.tmin or 0, c.tmax or 2 * math.pi)
    end
    return {}
end

-- Drawing -----------------------------------------------------------------------------------

function Plot:painter(bb, style)
    local thick = math.max(2, math.floor(self.line_w * style.width + 0.5))
    if self.color and style.rgb then
        local c = Blitbuffer.ColorRGB32(style.rgb[1], style.rgb[2], style.rgb[3], 0xFF)
        return function(x, y) bb:paintRectRGB32(x, y, thick, thick, c) end, thick
    end
    return function(x, y) bb:paintRect(x, y, thick, thick, Blitbuffer.COLOR_BLACK) end, thick
end

-- Polyline with a dash pattern (state carries along the whole curve).
local function drawPolyline(pts, put, thick, dash, ox, oy, W, H)
    local half = math.floor(thick / 2)
    local pattern = dash
    local pi, run, on = 1, 0, true
    local function stepDash(len)
        if not pattern then return end
        run = run + len
        while run >= pattern[pi] do
            run = run - pattern[pi]
            pi = pi % #pattern + 1
            on = (pi % 2 == 1)
        end
    end
    for i = 1, #pts - 2, 2 do
        local x0, y0, x1, y1 = pts[i], pts[i + 1], pts[i + 2], pts[i + 3]
        -- skip segments fully outside
        if not ((x0 < 0 and x1 < 0) or (x0 > W and x1 > W) or (y0 < 0 and y1 < 0) or (y0 > H and y1 > H)) then
            local dx, dy = x1 - x0, y1 - y0
            local steps = math.max(1, math.ceil(math.max(math.abs(dx), math.abs(dy))))
            for s = 0, steps - 1 do
                local x = x0 + dx * s / steps
                local y = y0 + dy * s / steps
                if on and x >= 0 and x < W and y >= 0 and y < H then
                    put(ox + math.floor(x) - half, oy + math.floor(y) - half)
                end
                stepDash(1)
            end
        else
            stepDash(math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2))
        end
    end
    if #pts == 2 then
        local x, y = pts[1], pts[2]
        if x >= 0 and x < W and y >= 0 and y < H then put(ox + math.floor(x) - half, oy + math.floor(y) - half) end
    end
end
Plot.drawPolyline = drawPolyline

function Plot:drawLabel(bb, text, x, y, align)
    local face = self.label_face
    local w = RenderText:sizeUtf8Text(0, self.width, face, text, true, false).x
    local h, asc = face.ftsize:getHeightAndAscender()
    local lx = x
    if align == "center" then lx = x - math.floor(w / 2) elseif align == "right" then lx = x - w end
    lx = math.max(self.dimen.x + 2, math.min(self.dimen.x + self.width - w - 2, lx))
    bb:paintRect(lx - 1, y, w + 2, math.ceil(h), Blitbuffer.COLOR_WHITE)
    RenderText:renderUtf8Text(bb, lx, y + asc, face, text, true, false, Blitbuffer.COLOR_DARK_GRAY)
    return math.ceil(h)
end

local function fmtTick(v, step)
    if math.abs(v) < step * 1e-6 then return "0" end
    if math.abs(v) >= 1e6 or math.abs(v) < 1e-4 then return Printer.formatFloat(v, 3) end
    -- decimals needed for the step: 2 → 0, 0.5 → 1, 0.05 → 2
    local digits = math.ceil(-math.log10(step) - 1e-9)
    if not (digits > 0) then digits = 0 end
    return Printer.formatFloat(tonumber(string.format("%." .. string.format("%d", digits) .. "f", v)), 8)
end

function Plot:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local W, H = self.width, self.height
    bb:paintRect(x, y, W, H, Blitbuffer.COLOR_WHITE)
    -- grid and ticks
    local xs = Plot.niceStep(self.xmax - self.xmin, W / Screen:scaleBySize(70))
    local ys = Plot.niceStep(self.ymax - self.ymin, H / Screen:scaleBySize(60))
    local ax, ay = self:toPx(0, 0)
    ax, ay = math.floor(ax + 0.5), math.floor(ay + 0.5)
    for gx = math.ceil(self.xmin / xs) * xs, self.xmax, xs do
        local px = math.floor(self:toPx(gx, 0) + 0.5)
        bb:paintRect(x + px, y, 1, H, Blitbuffer.COLOR_GRAY_E)
    end
    for gy = math.ceil(self.ymin / ys) * ys, self.ymax, ys do
        local _, py = self:toPx(0, gy)
        py = math.floor(py + 0.5)
        bb:paintRect(x, y + py, W, 1, Blitbuffer.COLOR_GRAY_E)
    end
    -- axes
    local axisInX = ay >= 0 and ay < H
    local axisInY = ax >= 0 and ax < W
    if axisInX then bb:paintRect(x, y + ay, W, 2, Blitbuffer.COLOR_BLACK) end
    if axisInY then bb:paintRect(x + ax, y, 2, H, Blitbuffer.COLOR_BLACK) end
    -- tick labels along the axes (or the edges when the axis is out of view)
    local labelY = axisInX and (y + ay + 4) or (y + H - Screen:scaleBySize(16))
    for gx = math.ceil(self.xmin / xs) * xs, self.xmax, xs do
        if math.abs(gx) > xs * 1e-6 then
            local px = math.floor(self:toPx(gx, 0) + 0.5)
            if axisInX then bb:paintRect(x + px, y + ay - 4, 1, 9, Blitbuffer.COLOR_BLACK) end
            if px > 20 and px < W - 20 then self:drawLabel(bb, fmtTick(gx, xs), x + px, labelY, "center") end
        end
    end
    local labelX = axisInY and (x + ax - 6) or (x + Screen:scaleBySize(30))
    for gy = math.ceil(self.ymin / ys) * ys, self.ymax, ys do
        if math.abs(gy) > ys * 1e-6 then
            local _, py = self:toPx(0, gy)
            py = math.floor(py + 0.5)
            if axisInY then bb:paintRect(x + ax - 4, y + py, 9, 1, Blitbuffer.COLOR_BLACK) end
            if py > 12 and py < H - 24 then
                self:drawLabel(bb, fmtTick(gy, ys), labelX, y + py - Screen:scaleBySize(8), "right")
            end
        end
    end
    -- shaded integral
    if self.shade then
        local c = self.curves[self.shade.curve]
        if c and c.kind == "fx" then
            local pa = math.max(0, math.floor(self:toPx(math.min(self.shade.a, self.shade.b), 0)))
            local pb = math.min(W - 1, math.ceil(self:toPx(math.max(self.shade.a, self.shade.b), 0)))
            local base = math.max(0, math.min(H - 1, ay))
            for px = pa, pb, 3 do
                local gx = self:fromPx(px, 0)
                local v = safeCall(c.f, gx)
                if finite(v) then
                    local _, py = self:toPx(gx, v)
                    py = math.max(0, math.min(H - 1, math.floor(py)))
                    local top, bottom = math.min(py, base), math.max(py, base)
                    bb:paintRect(x + px, y + top, 1, bottom - top, Blitbuffer.COLOR_GRAY)
                end
            end
        end
    end
    -- curves
    for _, c in ipairs(self.curves) do
        if c.enabled ~= false then
            local style = Plot.STYLES[(c.style - 1) % #Plot.STYLES + 1]
            local put, thick = self:painter(bb, style)
            local okS, pieces = pcall(self.sampleCurve, self, c)
            if okS then
                for _, pts in ipairs(pieces) do
                    drawPolyline(pts, put, thick, style.dash, x, y, W, H)
                end
            end
        end
    end
    -- points from programs and analysis markers
    local r = math.max(4, math.floor(Screen:scaleBySize(4)))
    local function dot(px, py, filled, label)
        if px < 0 or px >= W or py < 0 or py >= H then return end
        bb:paintCircle(x + math.floor(px), y + math.floor(py), r, Blitbuffer.COLOR_BLACK, filled and r or 2)
        if label then self:drawLabel(bb, label, x + math.floor(px) + r + 3, y + math.floor(py) - r * 3, "left") end
    end
    for _, p in ipairs(self.points) do
        local px, py = self:toPx(p.x, p.y)
        dot(px, py, true, p.label)
    end
    for _, m in ipairs(self.markers) do
        local px, py = self:toPx(m.x, m.y)
        dot(px, py, false, m.label)
    end
    -- trace crosshair
    if self.trace and self.trace.x and self.trace.y and finite(self.trace.y) then
        local px, py = self:toPx(self.trace.x, self.trace.y)
        px, py = math.floor(px), math.floor(py)
        if px >= 0 and px < W then bb:paintRect(x + px, y, 1, H, Blitbuffer.COLOR_DARK_GRAY) end
        if py >= 0 and py < H then bb:paintRect(x, y + py, W, 1, Blitbuffer.COLOR_DARK_GRAY) end
        dot(px, py, true)
    end
    -- frame
    bb:paintBorder(x, y, W, H, 1, Blitbuffer.COLOR_DARK_GRAY)
end
Safe.guardPaint(Plot)

function Plot:refresh(kind)
    if not self.dimen.x then return end
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, kind or "ui", self.dimen)
end

-- Gestures ----------------------------------------------------------------------------------

function Plot:onTapPlot(_, ges)
    local gx, gy = self:fromPx(ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y)
    if self.on_tap then Safe.call(self.on_tap, gx, gy) end
    return true
end

function Plot:onHoldPlot()
    return true
end

function Plot:onPanPlot(_, ges)
    -- remember the total offset; redraw only on release (e-ink)
    self.pan_dx, self.pan_dy = ges.relative.x, ges.relative.y
    return true
end

function Plot:onPanReleasePlot()
    if self.pan_dx then
        self:panBy(self.pan_dx, self.pan_dy)
        self.pan_dx, self.pan_dy = nil, nil
        self:refresh()
    end
    return true
end

function Plot:onSwipePlot(_, ges)
    local d = ges.distance
    local dir = ges.direction
    local dx, dy = 0, 0
    if dir:find("east") then dx = d elseif dir:find("west") then dx = -d end
    if dir:find("south") then dy = d elseif dir:find("north") then dy = -d end
    if dir == "northeast" or dir == "northwest" or dir == "southeast" or dir == "southwest" then
        dx, dy = dx * 0.707, dy * 0.707
    end
    self:panBy(dx, dy)
    self:refresh()
    return true
end

function Plot:zoomAtGesture(ges, zoomIn)
    local cx, cy = self:fromPx(ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y)
    local span = math.max(self.width, self.height)
    local f = 1 + math.min(3, (ges.distance or span / 4) / span * 2)
    self:zoom(zoomIn and f or 1 / f, cx, cy)
    self:refresh()
end

function Plot:onSpreadPlot(_, ges)
    self:zoomAtGesture(ges, true)
    return true
end

function Plot:onPinchPlot(_, ges)
    self:zoomAtGesture(ges, false)
    return true
end

return Plot
