--[[
Math input: a live 2-D preview of what is being typed, the input line, a
hint with the signature of the function around the cursor, and the keypad.

The input line is KOReader's InputText (cursor, tap to place it, wrapping)
with its on-screen keyboard replaced by a stub, because our keypad is part
of the same widget: KOReader's keyboard is a separate modal window that would
cover popups and swallow their taps.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputText = require("ui/widget/inputtext")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local util = require("util")
local _ = require("gettext")
local Screen = Device.screen

local Keypad = require("mathpad.ui.keypad")
local MathView = require("mathpad.ui.mathview")
local Keys = require("mathpad.ui.keys")
local P = require("mathpad.cas.parser")
local B = require("mathpad.cas.builtins")
local Errors = require("mathpad.cas.errors")
local Safe = require("mathpad.ui.safe")

-- InputText without its own keyboard ------------------------------------------------

local StubKeyboard = {
    dimen = Geom:new{ w = 0, h = 0 },
}
function StubKeyboard:showKeyboard() end
function StubKeyboard:hideKeyboard() end
function StubKeyboard:isVisible() return false end
function StubKeyboard:lockVisibility() end
function StubKeyboard:free() end
function StubKeyboard:setVisibility() end

local MathInputText = InputText:extend{}

function MathInputText:initKeyboard()
    self.key_events = {}
    self.keyboard = StubKeyboard
end

-- Tap: place the cursor. (InputText's own handler also does D-pad focus
-- handling that expects a FocusManager parent.)
function MathInputText:onTapTextBox(_, ges)
    self.focused = true
    -- lets a hardware keyboard type here (emulator, USB/Bluetooth keyboards)
    Device:startTextInput()
    if self._frame_textwidget and self._frame_textwidget.dimen ~= nil and #self.charlist > 0 then
        local offset = self.margin + self.bordersize + self.padding
        local x = ges.pos.x - self._frame_textwidget.dimen.x - offset
        local y = ges.pos.y - self._frame_textwidget.dimen.y - offset
        self.text_widget:moveCursorToXY(x, y, true)
        self:resyncPos()
    end
    return true
end

-- No keyboard to show or hide.
function MathInputText:onShowKeyboard() return true end
function MathInputText:onCloseKeyboard() return true end
function MathInputText:isKeyboardVisible() return false end

-- Number of characters before the cursor.
function MathInputText:cursorIndex()
    return (self.charpos or (#self.charlist + 1)) - 1
end

-- Preview line ----------------------------------------------------------------------------

local Preview = Widget:extend{
    width = nil,
    height = nil,
    size = 20,
}

function Preview:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.msg_face = Font:getFace("x_smallinfofont", 15)
    self.label_face = Font:getFace("x_smallinfofont", 13)
end

function Preview:getSize() return Geom:new{ w = self.width, h = self.height } end

function Preview:setContent(expr, message)
    self.expr, self.message = expr, message
    self.laid = nil
    if expr then
        local pad = Screen:scaleBySize(10)
        local s = self.size
        -- show the input as typed: no reordering of terms or factors
        local okB, boxes = pcall(require("mathpad.cas.printer").boxes, expr, { keepOrder = true })
        if not okB then return end
        while true do
            local ok, l = pcall(MathView.layout, boxes, s)
            if not ok then
                self.laid = nil
                self.message = nil
                break
            end
            if (l.w <= self.width - 2 * pad and l.h <= self.height - 4) or s <= 10 then
                if l.w <= self.width - 2 * pad and l.h <= self.height - 4 then self.laid = l end
                break
            end
            s = s - 2
        end
    end
end

function Preview:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_GRAY_E)
    local pad = Screen:scaleBySize(10)
    if self.laid then
        local l = self.laid
        MathView.draw(bb, l, x + pad, y + math.floor((self.height - l.h) / 2), Blitbuffer.COLOR_BLACK)
    elseif self.message then
        local h, asc = self.msg_face.ftsize:getHeightAndAscender()
        RenderText:renderUtf8Text(bb, x + pad, y + math.floor((self.height - h) / 2 + asc), self.msg_face,
            self.message, true, false, Blitbuffer.COLOR_DARK_GRAY, self.width - 2 * pad)
    end
end
Safe.guardPaint(Preview)

function Preview:refresh()
    if not self.dimen.x then return end
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, "fast", self.dimen)
end

-- Hint line -----------------------------------------------------------------------------

local Hint = Widget:extend{
    width = nil,
    height = nil,
}

function Hint:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("x_smallinfofont", 14)
end

function Hint:getSize() return Geom:new{ w = self.width, h = self.height } end

function Hint:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)
    if self.text and self.text ~= "" then
        local h, asc = self.face.ftsize:getHeightAndAscender()
        local pad = Screen:scaleBySize(10)
        RenderText:renderUtf8Text(bb, x + pad, y + math.floor((self.height - h) / 2 + asc), self.face,
            self.text, true, false, Blitbuffer.COLOR_DARK_GRAY, self.width - 2 * pad)
    end
end
Safe.guardPaint(Hint)

function Hint:setText(t)
    if t == self.text then return false end
    self.text = t
    return true
end

function Hint:refresh()
    if not self.dimen.x then return end
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, "fast", self.dimen)
end

-- Editor -----------------------------------------------------------------------------------

local Editor = VerticalGroup:extend{
    width = nil,
    parent = nil,          -- top-level widget (InputText marks it dirty)
    session = nil,         -- for parsing context and signatures
    keypad_height = nil,
    pages = nil,           -- keypad pages (default: calculator pages)
    page = 1,
    text = "",
    font_size = 20,
    on_execute = nil,      -- function(text, mode) where mode is "exact" or "approx"
    on_page = nil,
    show_hint = true,
    extra_keys = nil,      -- function(key) → true if handled
    preview_wrap = nil,    -- function(text) → text to parse for the preview
}

function Editor:init()
    local w = self.width
    self.preview = Preview:new{
        width = w,
        height = math.floor(Screen:scaleBySize(self.font_size * 2.6)),
        size = self.font_size + 2,
    }
    self.input = MathInputText:new{
        text = self.text,
        width = w - 2 * (Size.padding.default + Size.margin.default + Size.border.inputtext),
        height = math.floor(Screen:scaleBySize(self.font_size) * 2.9),
        scroll = true,
        face = Font:getFace("NotoSans-Regular.ttf", self.font_size),
        parent = self.parent,
        focused = true,
        cursor_at_end = true,
        edit_callback = function() self:onEdited() end,
        strike_callback = function() self:scheduleHint() end,
    }
    self.hint = Hint:new{
        width = w,
        height = self.show_hint and math.floor(Screen:scaleBySize(22)) or 0,
    }
    self.keypad = Keypad:new{
        width = w,
        height = self.keypad_height,
        pages = self.pages or Keys.calculatorPages(),
        page = self.page,
        onKey = function(key) Safe.call(self.onKey, self, key) end,
        onPage = function(i)
            self.page = i
            if self.on_page then self.on_page(i) end
        end,
    }
    self[1] = self.preview
    self[2] = self.input
    if self.show_hint then self[#self + 1] = self.hint end
    self[#self + 1] = self.keypad
    if VerticalGroup.init then VerticalGroup.init(self) end
    self:updatePreview(true)
    self:updateHint(true)
end

function Editor:getText() return self.input:getText() end

function Editor:setText(text)
    self.input:setText(text, true)
    self.input:goToEnd()
    self:updatePreview()
    self:updateHint()
end

-- Parser context of the session (functions and variables it knows).
function Editor:parserContext()
    if self.session then return self.session:parserContext() end
    return {}
end

function Editor:onEdited()
    UIManager:unschedule(self._preview_task)
    self._preview_task = self._preview_task or function() self:updatePreview() end
    UIManager:scheduleIn(0.25, self._preview_task)
    self:scheduleHint()
end

function Editor:scheduleHint()
    self._hint_task = self._hint_task or function() self:updateHint() end
    UIManager:unschedule(self._hint_task)
    UIManager:scheduleIn(0.25, self._hint_task)
end

function Editor:updatePreview(no_refresh)
    local text = self.input:getText()
    if text:match("^%s*$") then
        self.preview:setContent(nil, nil)
    elseif self.preview_wrap then
        local ok, e = pcall(P.parse, self.preview_wrap(text), self:parserContext())
        if ok then
            if e.k == "list" then e.bareList = true end
            self.preview:setContent(e, nil)
        else
            self.preview:setContent(nil, Errors.message(e))
        end
    else
        local ok, st = pcall(P.parseStatement, text, self:parserContext())
        if ok then
            local e
            if st.kind == "assign" then
                e = require("mathpad.cas.expr").eq(require("mathpad.cas.expr").sym(st.name), st.value)
            elseif st.kind == "define" then
                local E = require("mathpad.cas.expr")
                local params = {}
                for i, p in ipairs(st.params) do params[i] = E.sym(p) end
                e = E.eq(E.fn(st.name, params), st.body)
            else
                e = st.expr
            end
            self.preview:setContent(e, nil)
        else
            self.preview:setContent(nil, Errors.message(st))
        end
    end
    if not no_refresh then self.preview:refresh() end
end

-- Signature of the innermost call around the cursor.
function Editor:currentSignature()
    local chars = self.input.charlist or {}
    local upto = self.input:cursorIndex()
    local depth = 0
    for i = upto, 1, -1 do
        local ch = chars[i]
        if ch == ")" then
            depth = depth + 1
        elseif ch == "(" then
            if depth == 0 then
                local j = i - 1
                local name = {}
                while j >= 1 and chars[j]:match("^[%w_]$") do
                    table.insert(name, 1, chars[j])
                    j = j - 1
                end
                local n = table.concat(name)
                if n ~= "" then
                    local sig = B.signature(P.ALIASES[n] or n)
                    if sig then return sig end
                    if self.session and self.session.funcs[n] then
                        local f = self.session.funcs[n]
                        if f.params then return n .. "(" .. table.concat(f.params, ", ") .. ")" end
                        return n .. "(…)"
                    end
                end
                return nil
            end
            depth = depth - 1
        end
    end
    return nil
end

function Editor:updateHint(no_refresh)
    if not self.show_hint then return end
    local sig = self:currentSignature()
    if self.hint:setText(sig or "") and not no_refresh then self.hint:refresh() end
end

-- Keys -------------------------------------------------------------------------------------

function Editor:insert(s, back)
    self.input:addChars(s)
    for _ = 1, back or 0 do self.input:leftChar() end
end

-- Does the whole line parse as one complete expression?
function Editor:lineIsComplete()
    local text = self.input:getText()
    if text:match("^%s*$") then return false end
    local ok = pcall(P.parse, text, self:parserContext())
    return ok
end

function Editor:applyTemplate(template)
    local text = self.input:getText()
    local atEnd = self.input:cursorIndex() >= #(self.input.charlist or {})
    if atEnd and self:lineIsComplete() then
        -- wrap the whole line: diff(<line>, x)
        local new = template:gsub("@", function() return text end)
        self.input:setText(new, true)
        self.input:goToEnd()
        -- leave the cursor before the closing parenthesis's trailing arguments
        return
    end
    local pre, post = template:match("^(.-)@(.*)$")
    self.input:addChars(pre .. post)
    for _ = 1, #util.splitToChars(post) do self.input:leftChar() end
end

function Editor:onKey(key)
    if self.extra_keys and self.extra_keys(key) then return end
    local action = key.action
    local input = self.input
    if action == "backspace" then
        input:delChar()
    elseif action == "clear" then
        input:setText("", true)
        self:updatePreview()
    elseif action == "left" then
        input:leftChar()
    elseif action == "right" then
        input:rightChar()
    elseif action == "home" then
        input:goToHome()
    elseif action == "end" then
        input:goToEnd()
    elseif action == "exe" or action == "approx" then
        if self.on_execute then self.on_execute(input:getText(), action == "approx" and "approx" or "exact") end
    elseif key.template then
        self:applyTemplate(key.template)
    elseif key.insert then
        self:insert(key.insert, key.back)
    else
        self:insert(key[1])
    end
end

return Editor
