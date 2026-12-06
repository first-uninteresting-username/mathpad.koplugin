--[[
The MathPad window: title bar with the Calc / Graph / Program tabs, angle
mode, menu and close; the current tab below. Owns the settings, the
calculator session and the saved history.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local LuaSettings = require("luasettings")
local Notification = require("ui/widget/notification")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local TopBar = require("mathpad.ui.topbar")
local CalcTab = require("mathpad.ui.calctab")
local GraphTab = require("mathpad.ui.graphtab")
local ProgramTab = require("mathpad.ui.programtab")
local Session = require("mathpad.cas.session")
local E = require("mathpad.cas.expr")
local Printer = require("mathpad.cas.printer")

local CALC_HELP = _([=[
Type with the keypad and press EXE. Results are exact (fractions, roots, π); the decimal value is shown under them. ≈ gives only the decimal value.

Keypad
• Pages: 123 (numbers), f(x) (functions), CAS (algebra and calculus), abc (letters), [≡] (lists, matrices, statistics).
• Hold a key for the small symbol in its corner: ⌫ clears the line, ◀ ▶ jump to the start or end, π gives e, . gives i.
• CAS keys wrap what you typed: type x^2+1, press d/dx → diff(x^2+1, x). On an empty line they insert a template.
• The preview above the input shows how the line is read, so a missing parenthesis shows before you press EXE.

Writing
• 2x, 3sin(x), (x+1)(x−1) and 2π multiply. sin x works without parentheses.
• a = 5 stores a value; f(x) = x^2 + 1 defines a function; clear(a) forgets it. Any other = is an equation: solve(x^2 = 4).
• ans is the last result. Tap a result to insert it; hold it for more (copy, graph, delete).
• Decimals (0.5) make a result approximate; fractions (1/2) stay exact.

Algebra: simplify, expand, factor, together, cancel, subst(f, x = 2), coeff, degree
Calculus: diff(f, x, n), integrate(f, x) and integrate(f, x, a, b), limit(f, x, a) (add 1 or −1 for one side), taylor(f, x, a, n), sum(f, k, 1, n), product
Equations: solve(eq, x), solve({eq1, eq2}, {x, y}) for linear systems, nsolve(eq, x, guess)
Numbers: gcd, lcm, isprime, ifactor, nCr, nPr, mod, iquo, approx, exact, re, im, conj
Lists and matrices: {1, 2, 3}, [[1, 2], [3, 4]] or [1, 2; 3, 4]; det, inv, transpose, rref, rank, dot, cross, norm, mean, median, stdev, variance, sort, seq

Conventions (like a graphing calculator in real mode)
• Odd roots of negative numbers are real: (−8)^(1/3) = −2. √(−4) = 2i.
• Variables are real numbers: √(x²) = |x|.
• Trigonometry uses the angle mode in the title bar (RAD or DEG).

Limits of the CAS
• integrate gives an exact antiderivative only when it finds one, and checks it by differentiating. Definite integrals fall back to a numeric value, which is marked.
• factor works over the rational numbers. solve gives exact roots when they come out through factoring or the quadratic formula, and numbers otherwise.
• limit says when it can only estimate the value numerically.]=])

local MathPadView = InputContainer:extend{
    plugin_dir = nil,
    covers_fullscreen = true,
    is_always_active = true,
}

function MathPadView:init()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/mathpad.lua")
    self.session = Session.new()
    self.session:restore(self:get("session", {}))
    self.tab_index = self:get("tab", 1)
    self.bar = TopBar:new{
        width = W,
        title = "MathPad",
        tabs = { _("Calc"), _("Graph"), _("Program") },
        selected = self.tab_index,
        on_tab = function(i) self:switchTab(i) end,
        buttons = {
            { text = self.session.angle == "deg" and "DEG" or "RAD", callback = function() self:toggleAngle() end },
            { text = "☰", callback = function() self:showMenu() end },
            { text = "✕", callback = function() self:onClose() end },
        },
    }
    self.body_height = H - self.bar:getSize().h
    self.tabs = {}
    if Device:hasKeys() then
        self.key_events = {
            Close = { { Device.input.group.Back } },
            NextPageKey = { { Device.input.group.PgFwd } },
            PrevPageKey = { { Device.input.group.PgBack } },
        }
    end
    -- programs marked to run when MathPad opens (defines their functions)
    local okRun, err = pcall(function() self:tab(3):runAutorun() end)
    if not okRun then logger.warn("mathpad: autorun failed", err) end
    self:buildLayout()
end

-- Settings -------------------------------------------------------------------------------------

function MathPadView:get(key, default)
    local v = self.settings:readSetting(key)
    if v == nil then return default end
    return v
end

function MathPadView:set(key, value)
    self.settings:saveSetting(key, value)
    self:saveSoon()
end

function MathPadView:save()
    UIManager:unschedule(self._save_task)
    self.settings:saveSetting("session", self.session:serialize())
    self.settings:saveSetting("tab", self.tab_index)
    self.settings:flush()
    local calc = self.tabs[1]
    if calc then
        local entries = {}
        for i, e in ipairs(calc.history.entries) do entries[i] = CalcTab.serializeEntry(e) end
        local hs = LuaSettings:open(DataStorage:getSettingsDir() .. "/mathpad_history.lua")
        hs:saveSetting("entries", entries)
        hs:flush()
    end
end

function MathPadView:saveSoon()
    self._save_task = self._save_task or function() self:save() end
    UIManager:unschedule(self._save_task)
    UIManager:scheduleIn(1.5, self._save_task)
end

function MathPadView:loadHistory()
    local hs = LuaSettings:open(DataStorage:getSettingsDir() .. "/mathpad_history.lua")
    local list = {}
    local ctx = self.session:parserContext()
    for _, t in ipairs(hs:readSetting("entries", {})) do
        local e = CalcTab.deserializeEntry(t, ctx)
        if e then list[#list + 1] = e end
    end
    return list
end

-- Tabs -----------------------------------------------------------------------------------------

function MathPadView:tab(i)
    if not self.tabs[i] then
        local W = Screen:getWidth()
        local args = { app = self, width = W, height = self.body_height }
        if i == 1 then
            self.tabs[i] = CalcTab:new(args)
        elseif i == 2 then
            self.tabs[i] = GraphTab:new(args)
        else
            self.tabs[i] = ProgramTab:new(args)
        end
    end
    return self.tabs[i]
end

function MathPadView:buildLayout()
    self[1] = VerticalGroup:new{
        align = "left",
        self.bar,
        self:tab(self.tab_index),
    }
end

function MathPadView:switchTab(i)
    if i == self.tab_index and self.tabs[i] then return end
    self.tab_index = i
    self.bar.selected = i
    if i == 2 and self.tabs[2] then
        -- functions may refer to variables changed on the Calc tab
        self.tabs[2]:compileAll()
    end
    self:buildLayout()
    UIManager:setDirty(self, "ui")
    self:saveSoon()
end

-- Repaint everything below the title bar.
function MathPadView:repaintBody()
    self[1]:resetLayout()
    UIManager:setDirty(self, "ui")
end

-- Angle mode, menu ------------------------------------------------------------------------------

function MathPadView:toggleAngle()
    self.session.angle = self.session.angle == "deg" and "rad" or "deg"
    self.bar:setButtonText(1, self.session.angle == "deg" and "DEG" or "RAD")
    UIManager:show(Notification:new{
        text = self.session.angle == "deg" and _("Angles in degrees") or _("Angles in radians"),
    })
    if self.tabs[2] then
        self.tabs[2]:compileAll()
        if self.tab_index == 2 then self.tabs[2].plot:refresh() end
    end
    self:saveSoon()
end

function MathPadView:showMenu()
    local dialog
    local function choice(label, key, values, default, suffix, after)
        local current = self:get(key, default)
        local row = {}
        for _, v in ipairs(values) do
            row[#row + 1] = { text = (v == current and "✓ " or "") .. v .. (suffix or ""), callback = function()
                UIManager:close(dialog)
                self:set(key, v)
                if after then after(v) end
            end }
        end
        return { { text = label, enabled = false } }, row
    end
    local buttons = {}
    local function addChoice(...)
        local title, row = choice(...)
        buttons[#buttons + 1] = title
        buttons[#buttons + 1] = row
    end
    addChoice(_("Digits shown"), "digits", { 6, 10, 15 }, 10, "", function(v)
        if self.tabs[1] then
            self.tabs[1].history.digits = v
            self.tabs[1].history:invalidate()
            self:repaintBody()
        end
    end)
    addChoice(_("Result size"), "result_font_size", { 18, 22, 26, 30 }, 22, "", function(v)
        if self.tabs[1] then
            self.tabs[1].history.font_size = v
            self.tabs[1].history:invalidate()
            self:repaintBody()
        end
    end)
    addChoice(_("Input size"), "input_font_size", { 16, 18, 20, 24 }, 20, "", function()
        self:rebuildCalc()
    end)
    local function item(text, fn)
        return { text = text, callback = function()
            UIManager:close(dialog)
            fn()
        end }
    end
    buttons[#buttons + 1] = { item(_("Variables and functions"), function() self:showVariables() end),
        item(_("Help"), function()
            UIManager:show(TextViewer:new{ title = _("MathPad"), text = CALC_HELP, justified = false })
        end) }
    buttons[#buttons + 1] = { item(_("Clear history"), function()
            UIManager:show(ConfirmBox:new{
                text = _("Remove all calculations from the history?"),
                ok_text = _("Clear"),
                ok_callback = function() self:tab(1):clearHistory() end,
            })
        end),
        item(_("Forget variables"), function()
            UIManager:show(ConfirmBox:new{
                text = _("Forget all variables and functions?"),
                ok_text = _("Forget"),
                ok_callback = function()
                    self.session.vars = {}
                    self.session.funcs = {}
                    self.session.ans = nil
                    self:saveSoon()
                    UIManager:show(Notification:new{ text = _("Variables and functions cleared") })
                end,
            })
        end) }
    dialog = ButtonDialog:new{ title = _("MathPad"), buttons = buttons }
    UIManager:show(dialog)
end

function MathPadView:rebuildCalc()
    if self.tabs[1] then
        local entries = self.tabs[1].history.entries
        self.tabs[1] = nil
        local calc = self:tab(1)
        calc.history.entries = entries
        calc.history.bottom = #entries
        if self.tab_index == 1 then
            self:buildLayout()
            UIManager:setDirty(self, "ui")
        end
    end
end

function MathPadView:showVariables()
    local lines = {}
    local names = {}
    for name in pairs(self.session.vars) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        lines[#lines + 1] = name .. " ≔ " .. Printer.linear(self.session.vars[name])
    end
    local fnames = {}
    for name in pairs(self.session.funcs) do fnames[#fnames + 1] = name end
    table.sort(fnames)
    for _, name in ipairs(fnames) do
        local f = self.session.funcs[name]
        if f.lua then
            lines[#lines + 1] = name .. "(…)  — " .. T(_("from program %1"), f.program or "?")
        else
            lines[#lines + 1] = f.text or (name .. "(" .. table.concat(f.params, ", ") .. ")")
        end
    end
    if #lines == 0 then lines[1] = _("Nothing defined yet. Use a = 5 or f(x) = x^2.") end
    UIManager:show(TextViewer:new{ title = _("Variables and functions"), text = table.concat(lines, "\n"),
        justified = false })
end

-- Graphs -----------------------------------------------------------------------------------------

-- The expression to graph for a calculator result, or nil.
function MathPadView:graphableExpr(e)
    if not e then return nil end
    if e.k == "eq" then e = e.args[2] end
    if e.k ~= "num" and e.k ~= "flt" and e.k ~= "sym" and e.k ~= "add" and e.k ~= "mul" and e.k ~= "pow"
        and e.k ~= "fn" then
        return nil
    end
    local vars = E.variables(e)
    if #vars > 1 then return nil end
    if #vars == 1 and vars[1] ~= "x" then
        e = require("mathpad.cas.simplify").simplify(E.subst(e, E.sym(vars[1]), E.sym("x")))
    end
    return e
end

function MathPadView:plotExpressions(exprs)
    local graph = self:tab(2)
    local list = {}
    for _, e in ipairs(exprs) do
        local g = self:graphableExpr(e)
        if g then list[#list + 1] = g end
    end
    if #list == 0 then
        UIManager:show(Notification:new{ text = _("Nothing to graph (use one variable)") })
        return
    end
    local added = graph:addExpressions(list)
    if added < #list then
        UIManager:show(Notification:new{ text = _("The graph has room for 6 functions") })
    end
    self:switchTab(2)
end

function MathPadView:programPlots(plots, points, name)
    self:tab(2):setProgramPlots(plots, points, name)
end

-- Events -----------------------------------------------------------------------------------------

function MathPadView:onNextPageKey()
    local t = self.tabs[self.tab_index]
    if t and t.onPageKey then return t:onPageKey(true) end
    return true
end

function MathPadView:onPrevPageKey()
    local t = self.tabs[self.tab_index]
    if t and t.onPageKey then return t:onPageKey(false) end
    return true
end

function MathPadView:onClose()
    UIManager:close(self)
    return true
end

function MathPadView:onCloseWidget()
    self:save()
    UIManager:setDirty(nil, "full")
end

function MathPadView:onShow()
    UIManager:setDirty(self, "full")
end

function MathPadView:paintTo(bb, x, y)
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    InputContainer.paintTo(self, bb, x, y)
end

return MathPadView
