--[[
Lua-friendly on-screen keyboard and editor input for the Program tab
(adapted from pyscratch's Python keyboard).

LuaInputText is an InputText that
  * uses LuaKeyboard,
  * keeps the indentation of the previous line on Enter, and indents one
    more level after a line ending in then/do/else/repeat/function(…)/{,
  * moves end/else/elseif/until typed on an indented blank line one level
    left,
  * deletes a whole indentation level with Backspace inside leading spaces.
]]

local Device = require("device")
local InputText = require("ui/widget/inputtext")
local VirtualKeyboard = require("ui/widget/virtualkeyboard")

local INDENT = "  "

local SHIFT = "\u{ED35}" -- same glyphs as KOReader's own layouts
local BACKSPACE = "\u{E76D}"
local SYM_LABEL = "#+="
local ABC_LABEL = "abc"

local function k(char, up)
    if not up then return char end
    return { char, north = up, alt_label = up }
end

-- A Lua word: types `text`, labelled without its surrounding spaces.
local function w(text)
    local label = text:match("^%s*(.-)%s*$")
    if label == text then return text end
    return { text, label = label }
end

local ok, en_popup = pcall(dofile, "frontend/ui/data/keyboardlayouts/keypopup/en_popup.lua")
if not ok or type(en_popup) ~= "table" then en_popup = {} end

local function l(char)
    return en_popup["_" .. char .. "_"] or { char, north = char:upper() }
end

local function L(char)
    return en_popup["_" .. char .. "_"] or char
end

local sym_key = { { label = SYM_LABEL }, { label = SYM_LABEL }, { label = ABC_LABEL }, { label = ABC_LABEL },
    width = 1.5, bold = true }

-- Layers: 1 = Shift, 2 = normal, 3 = Shift+Sym (Lua words), 4 = Sym.
local layout = {
    min_layer = 1,
    max_layer = 4,
    shiftmode_keys = { [SHIFT] = true },
    symbolmode_keys = { [SYM_LABEL] = true, [ABC_LABEL] = true },
    utf8mode_keys = {},
    keys = {
        { --  Shift        normal          words                 sym
            { "!",  k("1", "!"), w("function "),   "!", },
            { "@",  k("2", "@"), w("local "),      "@", },
            { "#",  k("3", "#"), w("return "),     "#", },
            { "$",  k("4", "$"), w("if "),         "$", },
            { "%",  k("5", "%"), w(" then"),       "%", },
            { "^",  k("6", "^"), "else",           "^", },
            { "&",  k("7", "&"), w("elseif "),     "&", },
            { "*",  k("8", "*"), "end",            "*", },
            { "(",  k("9", "("), w("for "),        "~", },
            { ")",  k("0", ")"), w(" do"),         "`", },
        },
        {
            { L("Q"), l("q"), w(" in "),    "\\", },
            { L("W"), l("w"), w("while "),  "|", },
            { L("E"), l("e"), "repeat",     "{", },
            { L("R"), l("r"), w("until "),  "}", },
            { L("T"), l("t"), "break",      "<", },
            { L("Y"), l("y"), w(" and "),   ">", },
            { L("U"), l("u"), w(" or "),    "?", },
            { L("I"), l("i"), w("not "),    ";", },
            { L("O"), l("o"), "nil",        "'", },
            { L("P"), l("p"), "true",       '"', },
        },
        {
            { L("A"), l("a"), "false",      "==", },
            { L("S"), l("s"), "print(",     "~=", },
            { L("D"), l("d"), "ipairs(",    "<=", },
            { L("F"), l("f"), "pairs(",     ">=", },
            { L("G"), l("g"), "math.",      "..", },
            { L("H"), l("h"), "string.",    "...", },
            { L("J"), l("j"), "table.",     "[[", },
            { L("K"), l("k"), "input(",     "]]", },
            { L("L"), l("l"), "plot(",      "--", },
            { ";", k(":", ";"), "#",        ":", },
        },
        {
            { label = SHIFT, width = 1.5 },
            { L("Z"), l("z"), "diff(",      "%", },
            { L("X"), l("x"), "solve(",     "^", },
            { L("C"), l("c"), "integrate(", "_", },
            { L("V"), l("v"), "expr(",      "\\n", },
            { L("B"), l("b"), "num(",       "[]", },
            { L("N"), l("n"), "fmt(",       "{}", },
            { L("M"), l("m"), "tostring(",  "()", },
            { label = BACKSPACE, width = 1.5 },
        },
        {
            { "{",  k("(", "{"), k("(", "{"), k("(", "{"), },
            { "}",  k(")", "}"), k(")", "}"), k(")", "}"), },
            { "<",  k("[", "<"), k("[", "<"), k("[", "<"), },
            { ">",  k("]", ">"), k("]", ">"), k("]", ">"), },
            { "==", k("=", "=="), k("=", "=="), k("=", "=="), },
            { "~=", k("+", "~="), k("+", "~="), k("+", "~="), },
            { "..", k("-", ".."), k("-", ".."), k("-", ".."), },
            { "^",  k("*", "^"), k("*", "^"), k("*", "^"), },
            { "%",  k("/", "%"), k("/", "%"), k("/", "%"), },
            { "'",  k('"', "'"), k('"', "'"), k('"', "'"), },
        },
        {
            sym_key,
            { ",", ",", ",", ",", },
            { "#", k("_", "#"), k("_", "#"), k("_", "#"), },
            { label = "␣", " ", " ", " ", " ", width = 2.0, },
            { ".", ".", ".", ".", },
            { label = "←", },
            { label = "→", },
            { label = "⮠", "\n", "\n", "\n", "\n", width = 1.5, bold = true, },
        },
    },
}

local LAYOUT_NAME = "mathpad_lua_keyboard"
package.loaded["ui/data/keyboardlayouts/" .. LAYOUT_NAME] = layout

local LuaKeyboard = VirtualKeyboard:extend{}
LuaKeyboard.lang_to_keyboard_layout = setmetatable({ mathpad_lua = LAYOUT_NAME },
    { __index = VirtualKeyboard.lang_to_keyboard_layout })

-- Leaving the symbol pages always goes back to lowercase letters.
function LuaKeyboard:setLayer(key)
    if (key == "Sym" or key == "ABC") and self.symbolmode then
        self.shiftmode = false
    end
    VirtualKeyboard.setLayer(self, key)
end

function LuaKeyboard:getKeyboardLayout()
    return "mathpad_lua"
end

-- Never write the user's global keyboard_layout setting from here.
function LuaKeyboard:setKeyboardLayout() end

local LuaInputText = InputText:extend{
    use_lua_keyboard = true,
}

function LuaInputText:initKeyboard()
    if self.use_lua_keyboard and Device:isTouchDevice() then
        self.key_events = {}
        self.keyboard = LuaKeyboard:new{
            keyboard_layer = 2,
            inputbox = self,
        }
    else
        InputText.initKeyboard(self)
    end
end

-- Start index (in charlist) of the line holding the cursor.
function LuaInputText:_lineStart()
    local i = self.charpos - 1
    while i >= 1 and self.charlist[i] ~= "\n" do
        i = i - 1
    end
    return i + 1
end

local DEDENT_AFTER = { "return", "break" }

function LuaInputText:_newlineIndent()
    local start = self:_lineStart()
    local indent = 0
    while self.charlist[start + indent] == " " do
        indent = indent + 1
    end
    local line = table.concat(self.charlist, "", start, self.charpos - 1)
    -- ignore a trailing comment and spaces
    local code = line:gsub("%s*%-%-.*$", ""):gsub("%s+$", "")
    local opens = code:match("then$") or code:match("[^%w_]do$") or code:match("^%s*do$")
        or code:match("else$") or code:match("^%s*repeat$")
        or code:match("function%s*[%w_.:]*%s*%(.-%)$") or code:match("{$")
    if opens then
        indent = indent + #INDENT
    else
        local first = code:match("^%s*(%a+)")
        for _, word in ipairs(DEDENT_AFTER) do
            if first == word then
                indent = math.max(0, indent - #INDENT)
                break
            end
        end
    end
    return string.rep(" ", indent)
end

-- Is everything on the current line before the cursor a space?
function LuaInputText:_onlySpacesBefore()
    local start = self:_lineStart()
    if self.charpos == start then return false end
    for i = start, self.charpos - 1 do
        if self.charlist[i] ~= " " then return false end
    end
    return true
end

local CLOSERS = { ["end"] = true, ["else"] = true, ["elseif "] = true, ["until "] = true, ["}"] = true }

function LuaInputText:addChars(chars)
    if chars == "\n" and not self.enter_callback and self.charlist then
        chars = "\n" .. self:_newlineIndent()
    elseif type(chars) == "string" and CLOSERS[chars] and self.charlist and self:_onlySpacesBefore() then
        -- "end" on a blank indented line goes one level left
        self:dedentLine()
    end
    return InputText.addChars(self, chars)
end

-- Backspace right after leading spaces removes a whole indentation level.
function LuaInputText:delChar()
    if self.readonly or not self.charlist or self.charpos == 1 then
        return InputText.delChar(self)
    end
    local start = self:_lineStart()
    local before = self.charpos - start
    if before < 2 then
        return InputText.delChar(self)
    end
    for i = start, self.charpos - 1 do
        if self.charlist[i] ~= " " then
            return InputText.delChar(self)
        end
    end
    local n = (before - 1) % #INDENT + 1
    for _ = 1, n do
        self.charpos = self.charpos - 1
        table.remove(self.charlist, self.charpos)
    end
    self.undo_charlist = nil
    self.is_text_edited = true
    self:initTextBox()
end

function LuaInputText:indentLine()
    local start = self:_lineStart()
    for i = #INDENT, 1, -1 do
        table.insert(self.charlist, start, INDENT:sub(i, i))
    end
    self.charpos = self.charpos + #INDENT
    self.is_text_edited = true
    self:initTextBox()
end

function LuaInputText:dedentLine()
    local start = self:_lineStart()
    local n = 0
    while n < #INDENT and self.charlist[start] == " " do
        table.remove(self.charlist, start)
        n = n + 1
    end
    if n == 0 then return end
    self.charpos = math.max(start, self.charpos - n)
    self.is_text_edited = true
    self:initTextBox()
end

-- Put the cursor at the start of line `num` (1-based).
function LuaInputText:goToLine(num)
    local line, pos = 1, 1
    while line < num and pos <= #self.charlist do
        if self.charlist[pos] == "\n" then
            line = line + 1
        end
        pos = pos + 1
    end
    self:moveCursorToCharPos(pos)
end

return LuaInputText
