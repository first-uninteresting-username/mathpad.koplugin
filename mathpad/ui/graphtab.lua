--[[
The Graph tab: the list of functions, the plot, a status line (trace and
analysis results) and a row of buttons.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local RenderText = require("ui/rendertext")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local Plot = require("mathpad.ui.plot")
local MathView = require("mathpad.ui.mathview")
local MathInputDialog = require("mathpad.ui.mathinputdialog")
local Keys = require("mathpad.ui.keys")
local E = require("mathpad.cas.expr")
local S = require("mathpad.cas.simplify")
local P = require("mathpad.cas.parser")
local N = require("mathpad.cas.numeric")
local C = require("mathpad.cas.calculus")
local Printer = require("mathpad.cas.printer")
local Errors = require("mathpad.cas.errors")
local Safe = require("mathpad.ui.safe")

local MAX_FUNCTIONS = 6
local KIND_LABEL = { fx = "y =", param = "x, y =", polar = "r =" }
local KIND_VAR = { fx = "x", param = "t", polar = "θ" }

local function fmt(v) return Printer.formatFloat(v, 6) end

-- Function list ------------------------------------------------------------------------------

local FunctionList = InputContainer:extend{
    width = nil,
    row_height = nil,
    tab = nil,
}

function FunctionList:init()
    self.face = Font:getFace("x_smallinfofont", 16)
    self.label_face = Font:getFace("NotoSans-Bold.ttf", 14)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self:computeHeight() }
    local range = function() return self.dimen end
    self.ges_events = {
        TapRow = { GestureRange:new{ ges = "tap", range = range } },
        HoldRow = { GestureRange:new{ ges = "hold", range = range } },
        HoldReleaseRow = { GestureRange:new{ ges = "hold_release", range = range } },
    }
end

function FunctionList:rows()
    local defs = self.tab:definitions()
    local rows = {}
    for i, d in ipairs(defs) do rows[#rows + 1] = { def = d, index = i } end
    for _, c in ipairs(self.tab.programCurves or {}) do rows[#rows + 1] = { program = c } end
    if #defs < MAX_FUNCTIONS then rows[#rows + 1] = { add = true } end
    return rows
end

function FunctionList:computeHeight()
    return #self:rows() * self.row_height
end

function FunctionList:getSize() return Geom:new{ w = self.width, h = self.dimen.h } end

function FunctionList:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local rh = self.row_height
    bb:paintRect(x, y, self.width, self.dimen.h, Blitbuffer.COLOR_WHITE)
    local pad = math.floor(Screen:scaleBySize(8))
    local boxSize = math.floor(rh * 0.5)
    local sampleW = math.floor(Screen:scaleBySize(36))
    for i, row in ipairs(self:rows()) do
        local ry = y + (i - 1) * rh
        local h, asc = self.face.ftsize:getHeightAndAscender()
        local baseline = ry + math.floor((rh - h) / 2 + asc)
        if row.add then
            RenderText:renderUtf8Text(bb, x + pad, baseline, self.face, _("＋ Add a function"), true, false,
                Blitbuffer.COLOR_DARK_GRAY)
        else
            local def = row.def or { enabled = true, style = row.program.style, kind = "program" }
            -- checkbox
            local bx, by = x + pad, ry + math.floor((rh - boxSize) / 2)
            bb:paintBorder(bx, by, boxSize, boxSize, 2, Blitbuffer.COLOR_BLACK)
            if def.enabled ~= false then
                bb:paintRect(bx + 5, by + 5, boxSize - 10, boxSize - 10, Blitbuffer.COLOR_BLACK)
            end
            -- style sample
            local style = Plot.STYLES[(def.style - 1) % #Plot.STYLES + 1]
            local sx = bx + boxSize + pad
            local plot = self.tab.plot
            local put, thick = plot:painter(bb, style)
            Plot.drawPolyline({ 0, 0, sampleW, 0 }, put, thick, style.dash, sx, ry + math.floor(rh / 2),
                sampleW + 1, 1 + thick)
            -- label and expression
            local tx = sx + sampleW + pad
            local label
            if row.program then
                label = row.program.label
            else
                label = (def.kind == "fx" and "y" .. row.index or def.kind == "polar" and "r" .. row.index
                    or "p" .. row.index) .. "  " .. KIND_LABEL[def.kind] .. " " .. def.text
            end
            RenderText:renderUtf8Text(bb, tx, baseline, self.face, label, true, false,
                def.enabled ~= false and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY,
                self.width - tx + x - pad)
            if row.def and row.def.error then
                RenderText:renderUtf8Text(bb, x + self.width - pad - Screen:scaleBySize(20), baseline,
                    self.label_face, "⚠", true, false, Blitbuffer.COLOR_BLACK)
            end
        end
        bb:paintRect(x, ry + rh - 1, self.width, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    end
end
Safe.guardPaint(FunctionList)

function FunctionList:rowAt(pos)
    local i = math.floor((pos.y - self.dimen.y) / self.row_height) + 1
    return self:rows()[i], pos.x - self.dimen.x
end

function FunctionList:onTapRow(_, ges)
    Safe.call(self.tapRow, self, ges)
    return true
end

function FunctionList:tapRow(ges)
    local row, px = self:rowAt(ges.pos)
    if not row then return true end
    if row.add then
        self.tab:editFunction(nil)
    elseif row.program then
        row.program.enabled = not (row.program.enabled ~= false)
        self.tab:redraw()
    elseif px < Screen:scaleBySize(8) * 2 + self.row_height * 0.5 then
        row.def.enabled = not (row.def.enabled ~= false)
        self.tab:changed()
    else
        self.tab:editFunction(row.index)
    end
    return true
end

function FunctionList:onHoldRow(_, ges)
    local row = self:rowAt(ges.pos)
    self.hold_handled = true
    if row and row.def then Safe.call(self.tab.functionMenu, self.tab, row.index) end
    if row and row.program then Safe.call(self.tab.programCurveMenu, self.tab, row.program) end
    return true
end

function FunctionList:onHoldReleaseRow()
    if self.hold_handled then
        self.hold_handled = nil
        return true
    end
    return false
end

-- Status line ---------------------------------------------------------------------------------

local Status = InputContainer:extend{
    width = nil,
    height = nil,
    text = "",
    arrows = false,
    tab = nil,
}

function Status:init()
    self.face = Font:getFace("x_smallinfofont", 16)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    local range = function() return self.dimen end
    self.ges_events = { TapStatus = { GestureRange:new{ ges = "tap", range = range } } }
end

function Status:getSize() return Geom:new{ w = self.width, h = self.height } end

function Status:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_GRAY_E)
    local h, asc = self.face.ftsize:getHeightAndAscender()
    local baseline = y + math.floor((self.height - h) / 2 + asc)
    local pad = math.floor(Screen:scaleBySize(10))
    local text = self.text or ""
    local left = x + pad
    local avail = self.width - 2 * pad
    if self.arrows then
        local aw = RenderText:sizeUtf8Text(0, self.width, self.face, "◀ ", true, false).x
        RenderText:renderUtf8Text(bb, x + pad, baseline, self.face, "◀", true, false, Blitbuffer.COLOR_BLACK)
        local rw = RenderText:sizeUtf8Text(0, self.width, self.face, "▶", true, false).x
        RenderText:renderUtf8Text(bb, x + self.width - pad - rw, baseline, self.face, "▶", true, false,
            Blitbuffer.COLOR_BLACK)
        left = x + pad + aw * 2
        avail = self.width - 2 * pad - aw * 4
    end
    local tw = RenderText:sizeUtf8Text(0, self.width * 2, self.face, text, true, false).x
    local tx = self.arrows and (x + math.floor((self.width - math.min(tw, avail)) / 2)) or left
    RenderText:renderUtf8Text(bb, tx, baseline, self.face, text, true, false, Blitbuffer.COLOR_BLACK, avail)
end
Safe.guardPaint(Status)

function Status:set(text, arrows)
    self.text, self.arrows = text, arrows
    if self.dimen.x then
        self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
        UIManager:setDirty(nil, "fast", self.dimen)
    end
end

function Status:onTapStatus(_, ges)
    if not self.arrows then return true end
    local rel = (ges.pos.x - self.dimen.x) / self.width
    if rel < 0.25 then
        Safe.call(self.tab.traceStep, self.tab, -1)
    elseif rel > 0.75 then
        Safe.call(self.tab.traceStep, self.tab, 1)
    else
        Safe.call(self.tab.traceNextCurve, self.tab)
    end
    return true
end

-- Graph tab -------------------------------------------------------------------------------------

local GraphTab = VerticalGroup:extend{
    app = nil,
    width = nil,
    height = nil,
}

function GraphTab:init()
    local app = self.app
    self.programCurves = self.programCurves or {}
    local rowH = math.floor(Screen:scaleBySize(34))
    local statusH = math.floor(Screen:scaleBySize(30))
    self.buttons = ButtonTable:new{
        width = self.width,
        zero_sep = true,
        buttons = { {
            { text = "−", callback = Safe.wrap(function() self:zoom(1 / 2) end) },
            { text = "+", callback = Safe.wrap(function() self:zoom(2) end) },
            { text = _("Fit"), callback = Safe.wrap(function() self:fit() end) },
            { text = _("Std"), callback = Safe.wrap(function() self:standard() end) },
            { text = _("Analyze"), callback = Safe.wrap(function() self:analyzeMenu() end) },
            { text = _("Table"), callback = Safe.wrap(function() self:showTable() end) },
            { text = _("Window"), callback = Safe.wrap(function() self:windowDialog() end) },
        } },
    }
    self.list = FunctionList:new{ width = self.width, row_height = rowH, tab = self }
    self.status = Status:new{ width = self.width, height = statusH, tab = self }
    local win = app:get("graph_window")
    self.plot = Plot:new{
        width = self.width,
        height = 10, -- set in layout()
        xmin = win and win[1] or -10, xmax = win and win[2] or 10,
        ymin = win and win[3] or -10, ymax = win and win[4] or 10,
        on_change = function()
            app:set("graph_window", { self.plot.xmin, self.plot.xmax, self.plot.ymin, self.plot.ymax })
        end,
        on_tap = function(x, y) self:onPlotTap(x, y) end,
    }
    self:layout()
    if not win then
        -- first use: equal scale on both axes
        local ratio = self.plot.height / self.plot.width
        self.plot.ymin, self.plot.ymax = -10 * ratio, 10 * ratio
    end
    self:compileAll()
end

function GraphTab:layout()
    self.list.dimen.h = self.list:computeHeight()
    local plotH = self.height - self.list.dimen.h - self.status.height - self.buttons:getSize().h
    self.plot.height = math.max(50, plotH)
    self.plot.dimen.h = self.plot.height
    self[1] = self.list
    self[2] = self.plot
    self[3] = self.status
    self[4] = self.buttons
    self:resetLayout()
end

function GraphTab:definitions()
    local defs = self.app:get("graph_functions", nil)
    if not defs then
        defs = {}
        self.app:set("graph_functions", defs)
    end
    return defs
end

-- Compiling definitions into plot curves --------------------------------------------------------

function GraphTab:compileDef(def)
    local session = self.app.session
    local var = KIND_VAR[def.kind]
    local ctx = session:parserContext()
    local function compileOne(text)
        local held = { [var] = true }
        local expr = session:eval(P.parse(text, ctx), held)
        if expr.k == "eq" then
            -- "y = …" typed out in full: use the right side
            expr = expr.args[2]
        end
        if expr.k == "list" or expr.k == "mat" or expr.k == "str" then
            Errors.raise(_("A graph needs an expression"))
        end
        for _, v in ipairs(E.variables(expr)) do
            if v ~= var then Errors.raise(T(_("“%1” has no value (the variable here is %2)"), v, var)) end
        end
        return N.compile(expr, { var }), expr
    end
    local curve = { kind = def.kind, style = def.style, enabled = def.enabled }
    local ok, err = pcall(function()
        if def.kind == "param" then
            local ok2, list = pcall(P.parse, "{" .. def.text .. "}", ctx)
            if not ok2 or list.k ~= "list" or #list.args ~= 2 then
                Errors.raise(_("Write x(t), y(t) separated by a comma"))
            end
            local a, b = def.text:match("^(.-),(.*)$")
            curve.f, curve.expr = compileOne(a)
            curve.g = compileOne(b)
            curve.tmin, curve.tmax = def.tmin or 0, def.tmax or 2 * math.pi
        else
            curve.f, curve.expr = compileOne(def.text)
            if def.kind == "polar" then curve.tmin, curve.tmax = def.tmin or 0, def.tmax or 2 * math.pi end
        end
    end)
    if not ok then
        def.error = Errors.message(err)
        return nil
    end
    def.error = nil
    return curve
end

function GraphTab:compileAll()
    local curves = {}
    self.curveDefs = {}
    for i, def in ipairs(self:definitions()) do
        local c = self:compileDef(def)
        if c then
            c.defIndex = i
            c.label = (def.kind == "fx" and "y" or def.kind == "polar" and "r" or "p") .. i
            curves[#curves + 1] = c
        end
    end
    for _, pc in ipairs(self.programCurves) do curves[#curves + 1] = pc end
    self.plot.curves = curves
end

-- Called after definitions change.
function GraphTab:changed()
    self.app:set("graph_functions", self:definitions())
    self:compileAll()
    self.plot.trace = nil
    self.plot.markers = {}
    self.plot.shade = nil
    self:layout()
    self:redraw()
    local errs = {}
    for i, def in ipairs(self:definitions()) do
        if def.error then errs[#errs + 1] = "y" .. i .. ": " .. def.error end
    end
    self.status:set(errs[1] or "", false)
end

function GraphTab:redraw()
    self.app:repaintBody()
end

-- Editing functions -------------------------------------------------------------------------------

function GraphTab:editFunction(index, kind)
    local defs = self:definitions()
    local def = index and defs[index]
    kind = kind or (def and def.kind) or "fx"
    local usedStyles = {}
    for _, d in ipairs(defs) do usedStyles[d.style] = true end
    local style = def and def.style
    if not style then
        style = 1
        while usedStyles[style] and style < #Plot.STYLES do style = style + 1 end
    end
    local labels = { fx = _("y = f(x)"), param = _("x(t), y(t)"), polar = _("r(θ)") }
    local hints = {
        fx = _("Type a function of x, for example x^2 − 2 or sin(x)/x.\n\nVariables and functions defined on the Calc tab can be used. “Type…” switches to a parametric or polar curve. Leave the line empty and press OK to remove the function."),
        param = _("Type x(t) and y(t) separated by a comma, for example cos(3t), sin(2t).\n\nt runs from 0 to 2π."),
        polar = _("Type r as a function of θ, for example 1 + cos(θ).\n\nθ runs from 0 to 2π. θ is on the 123 page (hold y) and in the bottom row."),
    }
    local dialog
    dialog = MathInputDialog:new{
        app = self.app,
        title = (index and T(_("Edit %1"), labels[kind]) or T(_("New %1"), labels[kind])),
        prefix = KIND_LABEL[kind],
        hint = hints[kind],
        text = def and def.text or "",
        pages = Keys.graphPages(),
        preview_wrap = kind == "param" and function(text) return "{" .. text .. "}" end or nil,
        extra_buttons = {
            {
                text = _("Type…"),
                callback = function()
                    local typeDialog
                    local function choose(k)
                        return { text = labels[k], callback = function()
                            UIManager:close(typeDialog)
                            local text = dialog:getText()
                            UIManager:close(dialog)
                            if def then def.text = text end
                            self:editFunctionWith(index, k, text)
                        end }
                    end
                    typeDialog = ButtonDialog:new{ buttons = { { choose("fx") }, { choose("param") }, { choose("polar") } } }
                    UIManager:show(typeDialog)
                end,
            },
        },
        on_ok = function(text)
            if text:match("^%s*$") then
                if index then table.remove(defs, index) end
            elseif def then
                def.text, def.kind = text, kind
            else
                defs[#defs + 1] = { text = text, kind = kind, style = style, enabled = true }
            end
            self:changed()
            return true
        end,
    }
    UIManager:show(dialog)
end

-- Reopen the editor with another kind and the text typed so far.
function GraphTab:editFunctionWith(index, kind, text)
    local defs = self:definitions()
    if index then
        defs[index].kind = kind
        defs[index].text = text
    end
    self:editFunction(index, kind)
end

function GraphTab:functionMenu(index)
    local defs = self:definitions()
    local def = defs[index]
    local dialog
    local styleRow = {}
    for i, st in ipairs(Plot.STYLES) do
        styleRow[#styleRow + 1] = {
            text = (def.style == i and "✓ " or "") .. st.name,
            callback = function()
                UIManager:close(dialog)
                def.style = i
                self:changed()
            end,
        }
    end
    dialog = ButtonDialog:new{
        title = KIND_LABEL[def.kind] .. " " .. def.text,
        title_align = "left",
        buttons = {
            { { text = _("Edit"), callback = function() UIManager:close(dialog); self:editFunction(index) end },
              { text = def.enabled ~= false and _("Hide") or _("Show"), callback = function()
                    UIManager:close(dialog)
                    def.enabled = not (def.enabled ~= false)
                    self:changed()
                end } },
            { styleRow[1], styleRow[2], styleRow[3] },
            { styleRow[4], styleRow[5], styleRow[6] },
            { { text = _("Delete"), callback = function()
                    UIManager:close(dialog)
                    table.remove(defs, index)
                    self:changed()
                end } },
        },
    }
    UIManager:show(dialog)
end

function GraphTab:programCurveMenu(curve)
    local dialog
    dialog = ButtonDialog:new{
        title = curve.label,
        buttons = { { { text = _("Remove from the graph"), callback = function()
            UIManager:close(dialog)
            for i, c in ipairs(self.programCurves) do
                if c == curve then table.remove(self.programCurves, i) end
            end
            self:changed()
        end } } },
    }
    UIManager:show(dialog)
end

-- Add expressions from the calculator (first free slots).
function GraphTab:addExpressions(exprs)
    local defs = self:definitions()
    local added = 0
    for _, e in ipairs(exprs) do
        if #defs >= MAX_FUNCTIONS then break end
        local used = {}
        for _, d in ipairs(defs) do used[d.style] = true end
        local style = 1
        while used[style] and style < #Plot.STYLES do style = style + 1 end
        defs[#defs + 1] = { text = Printer.linear(e, { digits = 15 }), kind = "fx", style = style, enabled = true }
        added = added + 1
    end
    self:changed()
    return added
end

-- Curves and points from a program run.
function GraphTab:setProgramPlots(plots, points, programName)
    self.programCurves = {}
    for i, p in ipairs(plots or {}) do
        local curve = { kind = "fx", style = (#self:definitions() + i - 1) % #Plot.STYLES + 1, enabled = true,
            label = T(_("%1: curve %2"), programName or _("program"), i) }
        if p.fn then
            curve.f = p.fn
        else
            local okC, f = pcall(N.compile, p.expr, { "x" })
            if okC then
                curve.f = f
                curve.expr = p.expr
                curve.label = T("%1: y = %2", programName or _("program"), Printer.linear(p.expr))
            end
        end
        if curve.f then self.programCurves[#self.programCurves + 1] = curve end
    end
    self.plot.points = points or {}
    self:changed()
end

-- View ----------------------------------------------------------------------------------------

function GraphTab:zoom(f)
    self.plot:zoom(f)
    self.plot:refresh()
end

-- x from −10 to 10 and the same scale on y (circles look round).
function GraphTab:standard()
    local ratio = self.plot.height / self.plot.width
    self.plot:setWindow(-10, 10, -10 * ratio, 10 * ratio)
    self.plot:refresh()
end

-- y-range that fits the visible parts of the curves, ignoring spikes.
function GraphTab:fit()
    local values = {}
    for _, c in ipairs(self.plot.curves) do
        if c.enabled ~= false and c.kind == "fx" then
            local n = 400
            for i = 0, n do
                local x = self.plot.xmin + (self.plot.xmax - self.plot.xmin) * i / n
                local ok, v = pcall(c.f, x)
                if ok and type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge then
                    values[#values + 1] = v
                end
            end
        end
    end
    if #values < 2 then
        self.status:set(_("Nothing to fit in this x range"), false)
        return
    end
    table.sort(values)
    -- drop the extreme 2% on each side (asymptotes)
    local lo = values[math.max(1, math.floor(#values * 0.02))]
    local hi = values[math.min(#values, math.ceil(#values * 0.98))]
    if hi - lo < 1e-9 then lo, hi = lo - 1, hi + 1 end
    local m = (hi - lo) * 0.08
    self.plot:setWindow(self.plot.xmin, self.plot.xmax, lo - m, hi + m)
    self.plot:refresh()
end

function GraphTab:windowDialog()
    local p = self.plot
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Window"),
        fields = {
            { description = _("x min"), text = fmt(p.xmin), input_type = "number" },
            { description = _("x max"), text = fmt(p.xmax), input_type = "number" },
            { description = _("y min"), text = fmt(p.ymin), input_type = "number" },
            { description = _("y max"), text = fmt(p.ymax), input_type = "number" },
        },
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Apply"), is_enter_default = true, callback = function()
                local f = dialog:getFields()
                local v = {}
                for i = 1, 4 do v[i] = tonumber(f[i]) end
                if v[1] and v[2] and v[3] and v[4] and p:setWindow(v[1], v[2], v[3], v[4]) then
                    UIManager:close(dialog)
                    p:refresh()
                else
                    UIManager:show(InfoMessage:new{ text = _("Each minimum must be smaller than its maximum."), timeout = 3 })
                end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Trace -------------------------------------------------------------------------------------------

local function nearestOnParam(plot, c, px, py)
    local best, bestD, bestT
    local n = 600
    for i = 0, n do
        local t = c.tmin + (c.tmax - c.tmin) * i / n
        local x, y
        if c.kind == "param" then
            local ok1, a = pcall(c.f, t)
            local ok2, b = pcall(c.g, t)
            if ok1 and ok2 then x, y = a, b end
        else
            local ok, r = pcall(c.f, t)
            if ok and r == r then x, y = r * math.cos(t), r * math.sin(t) end
        end
        if x and x == x and y == y then
            local qx, qy = plot:toPx(x, y)
            local d = (qx - px) ^ 2 + (qy - py) ^ 2
            if not bestD or d < bestD then best, bestD, bestT = { x, y }, d, t end
        end
    end
    return best, bestD and math.sqrt(bestD), bestT
end

function GraphTab:onPlotTap(x, y)
    local plot = self.plot
    local px, py = plot:toPx(x, y)
    local bestCurve, bestD, bestPoint, bestT
    for i, c in ipairs(plot.curves) do
        if c.enabled ~= false then
            if c.kind == "fx" then
                local ok, v = pcall(c.f, x)
                if ok and type(v) == "number" and v == v then
                    local _, qy = plot:toPx(x, v)
                    local d = math.abs(qy - py)
                    if not bestD or d < bestD then bestCurve, bestD, bestPoint = i, d, { x, v } end
                end
            else
                local pt, d, t = nearestOnParam(plot, c, px, py)
                if pt and (not bestD or d < bestD) then bestCurve, bestD, bestPoint, bestT = i, d, pt, t end
            end
        end
    end
    if bestCurve and bestD < plot.height * 0.15 then
        plot.trace = { curve = bestCurve, x = bestPoint[1], y = bestPoint[2], t = bestT }
        plot.markers = {}
        plot.shade = nil
        plot:refresh()
        self:showTrace()
    else
        plot.trace = nil
        plot:refresh()
        self.status:set(T(_("Point: x = %1, y = %2"), fmt(x), fmt(y)), false)
    end
end

function GraphTab:showTrace()
    local tr = self.plot.trace
    if not tr then return end
    local c = self.plot.curves[tr.curve]
    local text
    if c.kind == "fx" then
        text = T("%1: x = %2, y = %3", c.label or "", fmt(tr.x), fmt(tr.y))
    else
        text = T("%1: t = %2, x = %3, y = %4", c.label or "", fmt(tr.t or 0), fmt(tr.x), fmt(tr.y))
    end
    self.status:set(text, true)
end

function GraphTab:traceStep(dir)
    local tr = self.plot.trace
    if not tr then return end
    local c = self.plot.curves[tr.curve]
    if c.kind == "fx" then
        local step = Plot.niceStep(self.plot.xmax - self.plot.xmin, 100)
        local x = (math.floor(tr.x / step + 0.5) + dir) * step
        local ok, v = pcall(c.f, x)
        tr.x, tr.y = x, (ok and type(v) == "number") and v or 0 / 0
        -- keep the traced point in view
        if x < self.plot.xmin or x > self.plot.xmax then
            local w = self.plot.xmax - self.plot.xmin
            self.plot:setWindow(x - w / 2, x + w / 2, self.plot.ymin, self.plot.ymax)
        end
    else
        local t = (tr.t or c.tmin) + dir * (c.tmax - c.tmin) / 200
        tr.t = t
        if c.kind == "param" then
            tr.x, tr.y = c.f(t), c.g(t)
        else
            local r = c.f(t)
            tr.x, tr.y = r * math.cos(t), r * math.sin(t)
        end
    end
    self.plot:refresh("fast")
    self:showTrace()
end

function GraphTab:traceNextCurve()
    local tr = self.plot.trace
    if not tr then return end
    local n = #self.plot.curves
    for k = 1, n do
        local i = (tr.curve + k - 1) % n + 1
        local c = self.plot.curves[i]
        if c.enabled ~= false and c.kind == "fx" then
            local ok, v = pcall(c.f, tr.x)
            if ok and type(v) == "number" and v == v then
                tr.curve, tr.y = i, v
                self.plot:refresh("fast")
                self:showTrace()
                return
            end
        end
    end
end

-- Analysis ----------------------------------------------------------------------------------------

function GraphTab:fxCurves()
    local list = {}
    for i, c in ipairs(self.plot.curves) do
        if c.kind == "fx" and c.enabled ~= false then list[#list + 1] = { index = i, curve = c } end
    end
    return list
end

-- Ask which curve (skipped when there is only one or one is traced).
function GraphTab:chooseCurve(title, callback, exclude)
    local list = self:fxCurves()
    local filtered = {}
    for _, item in ipairs(list) do
        if item.index ~= exclude then filtered[#filtered + 1] = item end
    end
    if #filtered == 0 then
        self.status:set(_("No y = f(x) curve to analyse"), false)
        return
    end
    if #filtered == 1 then return callback(filtered[1]) end
    if self.plot.trace and not exclude then
        for _, item in ipairs(filtered) do
            if item.index == self.plot.trace.curve then return callback(item) end
        end
    end
    local dialog
    local buttons = {}
    for _, item in ipairs(filtered) do
        buttons[#buttons + 1] = { { text = item.curve.label .. ": " .. (item.curve.expr and Printer.linear(item.curve.expr) or ""),
            callback = function()
                UIManager:close(dialog)
                callback(item)
            end } }
    end
    dialog = ButtonDialog:new{ title = title, buttons = buttons }
    UIManager:show(dialog)
end

local function safeF(f)
    return function(x)
        local ok, v = pcall(f, x)
        if not ok or type(v) ~= "number" then return 0 / 0 end
        return v
    end
end

-- Local extrema of f on [a, b]: grid scan, then Brent refinement.
local function extrema(f, a, b, sign)
    local g = function(x)
        local v = f(x)
        if v ~= v then return math.huge end
        return sign * v
    end
    local n = 400
    local h = (b - a) / n
    local vals = {}
    for i = 0, n do vals[i] = g(a + i * h) end
    local out = {}
    for i = 1, n - 1 do
        if vals[i] < math.huge and vals[i] <= vals[i - 1] and vals[i] <= vals[i + 1]
            and not (vals[i] == vals[i - 1] and vals[i] == vals[i + 1]) then
            local x, fx = N.minimize(g, a + (i - 1) * h, a + (i + 1) * h, 1e-12)
            if fx < math.huge then
                -- not at a pole: neighbours must be finite
                local dup = false
                for _, o in ipairs(out) do
                    if math.abs(o.x - x) < h then dup = true end
                end
                if not dup then out[#out + 1] = { x = x, y = sign * fx } end
            end
        end
    end
    return out
end

function GraphTab:showResults(title, results, emptyText)
    local plot = self.plot
    if #results == 0 then
        self.status:set(emptyText, false)
        plot.markers = {}
        plot:refresh()
        return
    end
    plot.markers = {}
    for _, r in ipairs(results) do
        plot.markers[#plot.markers + 1] = { x = r.x, y = r.y, label = r.short }
    end
    plot.trace = nil
    plot:refresh()
    local parts = {}
    for _, r in ipairs(results) do parts[#parts + 1] = r.text end
    self.status:set(title .. ": " .. table.concat(parts, "; "), false)
    if #results > 1 then
        -- full list, tap one to mark only that one
        local dialog
        local buttons = {}
        for _, r in ipairs(results) do
            buttons[#buttons + 1] = { { text = r.text, callback = function()
                UIManager:close(dialog)
                plot.markers = { { x = r.x, y = r.y, label = r.short } }
                plot:refresh()
                self.status:set(title .. ": " .. r.text, false)
            end } }
        end
        dialog = ButtonDialog:new{ title = title .. _(" (in view)"), buttons = buttons }
        UIManager:show(dialog)
    end
end

function GraphTab:analyzeMenu()
    local dialog
    local function item(text, fn)
        return { text = text, callback = function()
            UIManager:close(dialog)
            fn()
        end }
    end
    dialog = ButtonDialog:new{
        title = _("Analyze"),
        buttons = {
            { item(_("Roots"), function() self:analyzeRoots() end), item(_("Intersections"), function() self:analyzeIntersections() end) },
            { item(_("Minimum"), function() self:analyzeExtrema(1) end), item(_("Maximum"), function() self:analyzeExtrema(-1) end) },
            { item(_("Value at x…"), function() self:analyzeAt("value") end), item(_("Slope at x…"), function() self:analyzeAt("slope") end) },
            { item(_("Integral from a to b…"), function() self:analyzeIntegral() end), item(_("Clear marks"), function()
                self.plot.markers = {}
                self.plot.shade = nil
                self.plot.trace = nil
                self.plot:refresh()
                self.status:set("", false)
            end) },
        },
    }
    UIManager:show(dialog)
end

function GraphTab:analyzeRoots()
    self:chooseCurve(_("Roots of which curve?"), function(item)
        local f = safeF(item.curve.f)
        local roots = N.allRoots(f, self.plot.xmin, self.plot.xmax, 1000)
        local results = {}
        for _, r in ipairs(roots) do
            if math.abs(r) < 1e-12 * (self.plot.xmax - self.plot.xmin) then r = 0 end
            results[#results + 1] = { x = r, y = 0, text = "x = " .. fmt(r), short = fmt(r) }
        end
        self:showResults(T(_("Roots of %1"), item.curve.label), results, _("No roots in view"))
    end)
end

function GraphTab:analyzeExtrema(sign)
    self:chooseCurve(sign > 0 and _("Minimum of which curve?") or _("Maximum of which curve?"), function(item)
        local f = safeF(item.curve.f)
        local found = extrema(f, self.plot.xmin, self.plot.xmax, sign)
        local results = {}
        for _, r in ipairs(found) do
            results[#results + 1] = { x = r.x, y = r.y, text = T("(%1, %2)", fmt(r.x), fmt(r.y)),
                short = T("(%1, %2)", fmt(r.x), fmt(r.y)) }
        end
        self:showResults(sign > 0 and T(_("Minima of %1"), item.curve.label) or T(_("Maxima of %1"), item.curve.label),
            results, sign > 0 and _("No minimum in view") or _("No maximum in view"))
    end)
end

function GraphTab:analyzeIntersections()
    local list = self:fxCurves()
    if #list < 2 then
        self.status:set(_("Intersections need two y = f(x) curves"), false)
        return
    end
    self:chooseCurve(_("First curve"), function(a)
        self:chooseCurve(_("Second curve"), function(b)
            local fa, fb = safeF(a.curve.f), safeF(b.curve.f)
            local d = function(x) return fa(x) - fb(x) end
            local roots = N.allRoots(d, self.plot.xmin, self.plot.xmax, 1000)
            local results = {}
            for _, r in ipairs(roots) do
                local y = fa(r)
                results[#results + 1] = { x = r, y = y, text = T("(%1, %2)", fmt(r), fmt(y)), short = T("(%1, %2)", fmt(r), fmt(y)) }
            end
            self:showResults(T(_("%1 ∩ %2"), a.curve.label, b.curve.label), results, _("No intersections in view"))
        end, a.index)
    end)
end

function GraphTab:askNumber(title, initial, callback)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = initial or "",
        input_type = "string",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("OK"), is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                local ok, v = pcall(function()
                    return N.evalReal(S.simplify(P.parse(text)), {})
                end)
                if ok and v then
                    UIManager:close(dialog)
                    callback(v, text)
                else
                    UIManager:show(InfoMessage:new{ text = _("Enter a number (π, √2, 1/3 work too)."), timeout = 3 })
                end
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function GraphTab:analyzeAt(what)
    self:chooseCurve(what == "value" and _("Value of which curve?") or _("Slope of which curve?"), function(item)
        local x0 = self.plot.trace and self.plot.trace.x or 0
        self:askNumber(T(_("x for %1"), item.curve.label), fmt(x0), function(x)
            local f = safeF(item.curve.f)
            local y = f(x)
            if what == "value" then
                self:showResults(item.curve.label, { { x = x, y = y, text = T("x = %1: y = %2", fmt(x), fmt(y)),
                    short = fmt(y) } }, "")
            else
                -- exact derivative when the curve has an expression
                local slope
                if item.curve.expr then
                    local ok, d = pcall(function()
                        local de = C.diff(item.curve.expr, E.sym("x"))
                        return N.evalReal(de, { x = x })
                    end)
                    if ok then slope = d end
                end
                if not slope then
                    local h = 1e-5 * math.max(1, math.abs(x))
                    slope = (f(x + h) - f(x - h)) / (2 * h)
                end
                self:showResults(item.curve.label, { { x = x, y = y,
                    text = T("x = %1: slope %2", fmt(x), slope and fmt(slope) or "?"), short = "m = " .. (slope and fmt(slope) or "?") } }, "")
            end
        end)
    end)
end

function GraphTab:analyzeIntegral()
    self:chooseCurve(_("Integral of which curve?"), function(item)
        self:askNumber(_("From a ="), fmt(self.plot.xmin + (self.plot.xmax - self.plot.xmin) / 4), function(a, aText)
            self:askNumber(_("to b ="), fmt(self.plot.xmax - (self.plot.xmax - self.plot.xmin) / 4), function(b, bText)
                local text
                if item.curve.expr then
                    local r = self.app.session:evaluate(T("integrate(%1, x, %2, %3)",
                        Printer.linear(item.curve.expr, { digits = 17 }), aText, bText))
                    if r.result and not r.error then
                        text = Printer.linear(r.result)
                        if r.approx then text = text .. " ≈ " .. Printer.linear(r.approx, { digits = 8 }) end
                    end
                end
                if not text then
                    local v, _err, ok = N.integrate(safeF(item.curve.f), a, b)
                    text = ok and ("≈ " .. fmt(v)) or _("does not converge")
                end
                self.plot.shade = { curve = item.index, a = a, b = b }
                self.plot.markers = {}
                self.plot:refresh()
                self.status:set(T("∫ %1 … %2 = %3", fmt(a), fmt(b), text), false)
            end)
        end)
    end)
end

-- Table ------------------------------------------------------------------------------------------

function GraphTab:showTable()
    local curves = self:fxCurves()
    if #curves == 0 then
        self.status:set(_("No y = f(x) curve for a table"), false)
        return
    end
    local step0 = Plot.niceStep(self.plot.xmax - self.plot.xmin, 20)
    local start0 = math.ceil(self.plot.xmin / step0) * step0
    self:askNumber(_("Table: start x"), fmt(start0), function(start)
        self:askNumber(_("Step"), fmt(step0), function(step)
            if step == 0 then step = 1 end
            local lines = {}
            local header = { string.format("%12s", "x") }
            for _, item in ipairs(curves) do header[#header + 1] = string.format("%14s", item.curve.label) end
            lines[1] = table.concat(header, " ")
            for i = 0, 99 do
                local x = start + i * step
                if math.abs(x) < step * 1e-9 then x = 0 end
                local row = { string.format("%12s", fmt(x)) }
                for _, item in ipairs(curves) do
                    local v = safeF(item.curve.f)(x)
                    row[#row + 1] = string.format("%14s", v == v and fmt(v) or "—")
                end
                lines[#lines + 1] = table.concat(row, " ")
            end
            UIManager:show(TextViewer:new{
                title = _("Table of values"),
                text = table.concat(lines, "\n"),
                text_type = "code",
                justified = false,
            })
        end)
    end)
end

-- Page-turn keys zoom the graph.
function GraphTab:onPageKey(forward)
    self:zoom(forward and 2 or 0.5)
    return true
end

return GraphTab
