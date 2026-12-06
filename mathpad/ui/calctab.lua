--[[
The Calc tab: history on top, input editor and keypad below.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Device = require("device")
local Geom = require("ui/geometry")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local Editor = require("mathpad.ui.editor")
local HistoryView = require("mathpad.ui.history")
local E = require("mathpad.cas.expr")
local S = require("mathpad.cas.simplify")
local P = require("mathpad.cas.parser")
local Printer = require("mathpad.cas.printer")

local MAX_HISTORY = 200

local CalcTab = VerticalGroup:extend{
    app = nil,       -- the MathPad view (settings, session, other tabs)
    width = nil,
    height = nil,
}

function CalcTab:init()
    local app = self.app
    local keypadH = math.floor(self.height * 0.43)
    self.editor = Editor:new{
        width = self.width,
        parent = app,
        session = app.session,
        keypad_height = keypadH,
        page = app:get("keypad_page", 1),
        font_size = app:get("input_font_size", 20),
        on_execute = function(text, mode) self:execute(text, mode) end,
        on_page = function(i) app:set("keypad_page", i) end,
    }
    local editorH = self.editor:getSize().h
    self.history = HistoryView:new{
        width = self.width,
        height = self.height - editorH,
        entries = app:loadHistory(),
        digits = app:get("digits", 10),
        font_size = app:get("result_font_size", 22),
        on_tap = function(entry) self:onTapEntry(entry) end,
        on_hold = function(entry, index) self:onHoldEntry(entry, index) end,
    }
    self[1] = self.history
    self[2] = self.editor
end

-- Evaluation -------------------------------------------------------------------------------

function CalcTab:execute(text, mode)
    local app = self.app
    if text:match("^%s*$") then
        if mode == "approx" and app.session.ans then
            text = "approx(ans)"
            mode = "exact"
        else
            return
        end
    end
    local r = app.session:evaluate(text, mode)
    local entry = {
        input = text,
        kind = r.kind,
        name = r.name,
        params = r.params,
        display = r.display,
        result = r.result,
        approx = r.approx,
        notes = r.notes,
        error = r.error,
        errorPos = r.errorPos,
    }
    self.history:add(entry)
    while #self.history.entries > MAX_HISTORY do
        table.remove(self.history.entries, 1)
        self.history.bottom = #self.history.entries
    end
    if r.error then
        -- keep the line so it can be fixed; put the cursor at the error
        if r.errorPos then
            local input = self.editor.input
            input:moveCursorToCharPos(math.max(1, math.min(r.errorPos, #input.charlist + 1)))
        end
    else
        self.editor:setText("")
    end
    self.history:refresh()
    self.editor:updatePreview()
    app:saveSoon()
    if r.plot then
        app:plotExpressions(r.plot)
    end
end

-- Reusing results ------------------------------------------------------------------------

-- Text to insert for an expression; parenthesised when it would bind
-- differently inside a longer line.
function CalcTab:insertText(e)
    local text = Printer.linear(e, { digits = 15 })
    local atom = (e.k == "num" and e.v:isInteger() and not e.v:isNeg())
        or (e.k == "flt" and e.v >= 0 and not text:find("E"))
        or e.k == "sym" or e.k == "fn" or e.k == "list" or e.k == "mat"
    local input = self.editor.input
    local empty = #(input.charlist or {}) == 0
    if not atom and not empty then text = "(" .. text .. ")" end
    return text
end

function CalcTab:insertExpr(e)
    self.editor:insert(self:insertText(e))
end

function CalcTab:onTapEntry(entry)
    if entry.error then
        self.editor:setText(entry.input)
        return
    end
    local e = entry.result
    if entry.kind == "assign" then
        self.editor:insert(entry.name)
        return
    end
    if entry.kind == "define" then
        self.editor:insert(entry.name .. "()", 1)
        return
    end
    if not e then return end
    if e.k == "str" then return end
    -- several solutions: choose one
    if e.k == "list" and #e.args > 1 and e.args[1].k == "eq" then
        local dialog
        local buttons = {}
        for _, eq in ipairs(e.args) do
            buttons[#buttons + 1] = { {
                text = Printer.linear(eq),
                callback = function()
                    UIManager:close(dialog)
                    self:insertExpr(eq.args[2])
                end,
            } }
        end
        buttons[#buttons + 1] = { {
            text = _("All as a list"),
            callback = function()
                UIManager:close(dialog)
                local vals = {}
                for i, eq in ipairs(e.args) do vals[i] = eq.args[2] end
                self:insertExpr(E.list(vals))
            end,
        } }
        dialog = ButtonDialog:new{ title = _("Insert which solution?"), buttons = buttons }
        UIManager:show(dialog)
        return
    end
    if e.k == "eq" then e = e.args[2] end
    if e.k == "list" and #e.args == 1 and e.args[1].k == "eq" then e = e.args[1].args[2] end
    self:insertExpr(e)
end

function CalcTab:onHoldEntry(entry, index)
    local dialog
    local function item(text, cb)
        return { {
            text = text,
            align = "left",
            callback = function()
                UIManager:close(dialog)
                cb()
            end,
        } }
    end
    local buttons = {}
    if not entry.error and entry.result and entry.result.k ~= "str" then
        buttons[#buttons + 1] = item(_("Insert result"), function() self:onTapEntry(entry) end)
    end
    buttons[#buttons + 1] = item(_("Insert input"), function() self.editor:insert(entry.input) end)
    buttons[#buttons + 1] = item(_("Edit input again"), function() self.editor:setText(entry.input) end)
    if entry.approx then
        buttons[#buttons + 1] = item(_("Insert decimal value"), function() self:insertExpr(entry.approx) end)
    end
    if not entry.error and entry.result then
        buttons[#buttons + 1] = item(_("Copy result"), function()
            Device.input.setClipboardText(Printer.linear(entry.display or entry.result, { digits = 15 }))
            UIManager:show(Notification:new{ text = _("Result copied") })
        end)
        local graphable = self.app:graphableExpr(entry.result)
        if graphable then
            buttons[#buttons + 1] = item(_("Graph it"), function() self.app:plotExpressions({ graphable }) end)
        end
    end
    buttons[#buttons + 1] = item(_("Delete entry"), function()
        table.remove(self.history.entries, index)
        self.history.bottom = math.min(self.history.bottom, #self.history.entries)
        self.history:refresh()
        self.app:saveSoon()
    end)
    dialog = ButtonDialog:new{
        title = entry.input,
        title_align = "left",
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function CalcTab:clearHistory()
    self.history.entries = {}
    self.history.bottom = 0
    self.history:refresh()
    self.app:saveSoon()
end

-- Page-turn keys scroll the history.
function CalcTab:onPageKey(forward)
    self.history:scroll(forward and self.history:pageSize() or -self.history:pageSize())
    return true
end

-- Serialisation of history entries ----------------------------------------------------------

function CalcTab.serializeEntry(entry)
    local function lin(e)
        if not e then return nil end
        if e.k == "str" then return "\"" .. e.v end
        return Printer.linear(e, { digits = 17 })
    end
    return {
        input = entry.input,
        kind = entry.kind,
        name = entry.name,
        params = entry.params,
        display = lin(entry.display),
        display_raw = entry.display and entry.display.raw or nil,
        result = lin(entry.result),
        approx = lin(entry.approx),
        notes = entry.notes,
        error = entry.error,
        errorPos = entry.errorPos,
    }
end

function CalcTab.deserializeEntry(t, ctx)
    local function parse(text, raw)
        if not text then return nil end
        if text:sub(1, 1) == "\"" then return E.str(text:sub(2)) end
        local ok, e = pcall(function()
            local tree = P.parse(text, ctx)
            if raw then return tree end
            return S.simplify(tree)
        end)
        if ok then return e end
        return E.str(text)
    end
    if type(t) ~= "table" or type(t.input) ~= "string" then return nil end
    return {
        input = t.input,
        kind = t.kind,
        name = t.name,
        params = t.params,
        display = parse(t.display, t.display_raw),
        result = parse(t.result),
        approx = parse(t.approx),
        notes = t.notes,
        error = t.error,
        errorPos = t.errorPos,
    }
end

return CalcTab
