--[[
Parser for calculator input.

  statement := name "=" expr            assignment       (a = 5)
             | name "(" names ")" "=" expr   definition  (f(x) = x^2)
             | expr ["=" expr]          expression or equation
  sum       := product (("+" | "-") product)*
  product   := unary (("*" | "/") unary | implicit unary)*
  unary     := ("-" | "+") unary | power
  power     := postfix ["^" unary]      (right associative)
  postfix   := primary ("!" | "²" | "³")*
  primary   := number | name | name "(" args ")" | "(" expr ")"
             | "{" items "}" | "[" matrix "]" | "√" primary | function primary

Implicit multiplication: 2x, 2(x+1), (a)(b), x y, 2√3, 3sin x.
Unicode: − × · ÷ √ π ∞ ² ³ θ and other Greek letters.

The parser builds raw (unsimplified) trees from cas.expr. Errors carry the
character position (1-based, in characters, not bytes) where they happened.
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local Errors = require("mathpad.cas.errors")

local P = {}

-- Built-in function names (the parser needs them to decide between a call
-- and a product, and for parenthesis-free arguments like "sin x").
P.UNARY_FUNCTIONS = {
    sin = true, cos = true, tan = true, sec = true, csc = true, cot = true,
    asin = true, acos = true, atan = true,
    sinh = true, cosh = true, tanh = true, asinh = true, acosh = true, atanh = true,
    ln = true, log = true, exp = true, sqrt = true, abs = true, cbrt = true,
}

-- Aliases accepted on input.
P.ALIASES = {
    arcsin = "asin", arccos = "acos", arctan = "atan",
    ["sin⁻¹"] = "asin", ["cos⁻¹"] = "acos", ["tan⁻¹"] = "atan",
    lg = "log", int = "integrate", ["∫"] = "integrate", d = nil,
    deriv = "diff", derivative = "diff", fact = "factorial",
    det = "det", transpose = "transpose",
}

-- Lexer ------------------------------------------------------------------------

local SINGLE = {
    ["+"] = "+", ["-"] = "-", ["*"] = "*", ["/"] = "/", ["^"] = "^",
    ["("] = "(", [")"] = ")", ["["] = "[", ["]"] = "]", ["{"] = "{", ["}"] = "}",
    [","] = ",", [";"] = ";", ["="] = "=", ["!"] = "!",
}

local UNICODE_OPS = {
    ["−"] = "-", ["–"] = "-", ["×"] = "*", ["·"] = "*", ["∙"] = "*", ["⋅"] = "*",
    ["÷"] = "/", ["√"] = "√", ["²"] = "²", ["³"] = "³", ["≔"] = ":=",
}

local UNICODE_NAMES = { ["π"] = "pi", ["∞"] = "inf", ["∫"] = "integrate" }

-- Split a string into UTF-8 characters.
local function chars(s)
    local list = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        list[#list + 1] = ch
    end
    return list
end
P.chars = chars

local function isGreek(ch)
    -- U+0370..U+03FF are two-byte sequences starting with CD, CE or CF
    local b1 = ch:byte(1)
    return #ch == 2 and (b1 == 0xCD or b1 == 0xCE or b1 == 0xCF) and ch ~= "π"
end

local function isLetter(ch)
    return ch:match("^[%a_]$") ~= nil or isGreek(ch)
end

local function isDigit(ch)
    return ch:match("^%d$") ~= nil
end

local function tokenize(text)
    local cs = chars(text)
    local tokens = {}
    local i = 1
    local n = #cs
    local function push(t, v, pos, extra)
        local tok = { t = t, v = v, pos = pos }
        if extra then for k, val in pairs(extra) do tok[k] = val end end
        tokens[#tokens + 1] = tok
    end
    while i <= n do
        local ch = cs[i]
        if ch:match("^%s$") or ch == "\u{2009}" or ch == "\u{00A0}" then
            i = i + 1
        elseif isDigit(ch) or (ch == "." and i < n and isDigit(cs[i + 1])) then
            local start = i
            local s = {}
            local isFloat = false
            while i <= n and isDigit(cs[i]) do s[#s + 1] = cs[i]; i = i + 1 end
            if i <= n and cs[i] == "." then
                isFloat = true
                s[#s + 1] = "."
                i = i + 1
                while i <= n and isDigit(cs[i]) do s[#s + 1] = cs[i]; i = i + 1 end
            end
            -- scientific notation with a capital E: 1.5E-3
            if i <= n and (cs[i] == "E" or cs[i] == "ᴇ") then
                local j = i + 1
                if j <= n and (cs[j] == "-" or cs[j] == "+" or cs[j] == "−") then j = j + 1 end
                if j <= n and isDigit(cs[j]) then
                    isFloat = true
                    s[#s + 1] = "e"
                    if cs[i + 1] == "-" or cs[i + 1] == "−" then s[#s + 1] = "-" end
                    i = j
                    while i <= n and isDigit(cs[i]) do s[#s + 1] = cs[i]; i = i + 1 end
                end
            end
            push("num", table.concat(s), start, { float = isFloat })
        elseif isLetter(ch) then
            local start = i
            local s = {}
            while i <= n and (isLetter(cs[i]) or isDigit(cs[i])) do
                s[#s + 1] = cs[i]
                i = i + 1
            end
            push("id", table.concat(s), start)
        elseif UNICODE_NAMES[ch] then
            push("id", UNICODE_NAMES[ch], i)
            i = i + 1
        elseif ch == "*" and cs[i + 1] == "*" then
            push("op", "^", i)
            i = i + 2
        elseif ch == ":" and cs[i + 1] == "=" then
            push("op", ":=", i)
            i = i + 2
        elseif SINGLE[ch] then
            push("op", SINGLE[ch], i)
            i = i + 1
        elseif UNICODE_OPS[ch] then
            push("op", UNICODE_OPS[ch], i)
            i = i + 1
        else
            Errors.raise("Unknown character “" .. ch .. "”", i)
        end
    end
    push("eof", nil, n + 1)
    return tokens
end
P.tokenize = tokenize

-- Parser ---------------------------------------------------------------------

local Parser = {}
Parser.__index = Parser

local function fail(msg, pos) Errors.raise(msg, pos) end

function Parser:peek(offset) return self.tokens[self.i + (offset or 0)] end
function Parser:next()
    local t = self.tokens[self.i]
    self.i = self.i + 1
    return t
end
function Parser:isOp(v, offset)
    local t = self:peek(offset)
    return t.t == "op" and t.v == v
end
function Parser:expectOp(v, what)
    local t = self:peek()
    if t.t == "op" and t.v == v then
        self.i = self.i + 1
        return t
    end
    if t.t == "eof" then
        fail("Missing “" .. v .. "”" .. (what and (" " .. what) or ""), t.pos)
    end
    fail("Expected “" .. v .. "” but found “" .. self:describe(t) .. "”", t.pos)
end

function Parser:describe(t)
    if t.t == "eof" then return "end of input" end
    return tostring(t.v)
end

local function resolveName(name)
    return P.ALIASES[name] or name
end

-- Is `name` a function for call purposes?
function Parser:isFunctionName(name)
    name = resolveName(name)
    if P.UNARY_FUNCTIONS[name] then return true end
    if self.ctx.isFunction and self.ctx.isFunction(name) then return true end
    return false
end

-- Could a token start an operand (for implicit multiplication)?
local function startsOperand(t)
    if t.t == "num" or t.t == "id" then return true end
    if t.t == "op" and (t.v == "(" or t.v == "√" or t.v == "{") then return true end
    return false
end

local function makeNumber(tok)
    if tok.float then
        local v = tonumber(tok.v)
        if not v then fail("Bad number “" .. tok.v .. "”", tok.pos) end
        return E.flt(v)
    end
    return E.num(Q.fromDecimal(tok.v))
end

function Parser:parseExpr()
    return self:parseSum()
end

function Parser:parseSum()
    local left = self:parseProduct()
    while true do
        local t = self:peek()
        if t.t == "op" and (t.v == "+" or t.v == "-") then
            self:next()
            if self:peek().t == "eof" then fail("Expected a value after “" .. t.v .. "”", self:peek().pos) end
            local right = self:parseProduct()
            if t.v == "-" then
                right = E.mul({ E.MINUS_ONE, right })
            end
            left = E.add({ left, right })
        else
            return left
        end
    end
end

function Parser:parseProduct()
    local left = self:parseUnary()
    while true do
        local t = self:peek()
        if t.t == "op" and (t.v == "*" or t.v == "/") then
            self:next()
            if self:peek().t == "eof" then fail("Expected a value after “" .. (t.v == "*" and "×" or "÷") .. "”", self:peek().pos) end
            local right = self:parseUnary()
            if t.v == "/" then
                right = E.pow(right, E.MINUS_ONE)
            end
            left = E.mul({ left, right })
        elseif startsOperand(t) then
            if t.t == "num" then
                fail("Missing operator before " .. t.v, t.pos)
            end
            local right = self:parsePower()
            left = E.mul({ left, right })
        else
            return left
        end
    end
end

function Parser:parseUnary()
    local t = self:peek()
    if t.t == "op" and t.v == "-" then
        self:next()
        local operand = self:parseUnary()
        if operand.k == "num" then return E.num(Q.neg(operand.v)) end
        if operand.k == "flt" then return E.flt(-operand.v) end
        return E.mul({ E.MINUS_ONE, operand })
    end
    if t.t == "op" and t.v == "+" then
        self:next()
        return self:parseUnary()
    end
    return self:parsePower()
end

function Parser:parsePower()
    local base = self:parsePostfix()
    if self:isOp("^") then
        local t = self:next()
        if self:peek().t == "eof" then fail("Expected an exponent after “^”", self:peek().pos) end
        local exponent = self:parseUnary()
        local _ = t
        return E.pow(base, exponent)
    end
    return base
end

function Parser:parsePostfix()
    local e = self:parsePrimary()
    while true do
        if self:isOp("!") then
            self:next()
            e = E.fn("factorial", { e })
        elseif self:isOp("²") then
            self:next()
            e = E.pow(e, E.num(2))
        elseif self:isOp("³") then
            self:next()
            e = E.pow(e, E.num(3))
        else
            return e
        end
    end
end

-- Arguments of a call, after "(" has been consumed.
function Parser:parseArgs(name, open)
    local args = {}
    if self:isOp(")") then
        self:next()
        return args
    end
    while true do
        if self:peek().t == "eof" then fail("Missing “)” for " .. name .. "(", open.pos) end
        if self:isOp(",") or self:isOp(")") then
            fail("Missing a value for argument " .. (#args + 1) .. " of " .. name .. "()", self:peek().pos)
        end
        args[#args + 1] = self:parseEquation()
        local t = self:peek()
        if t.t == "op" and (t.v == "," or t.v == ";") then
            self:next()
        elseif t.t == "op" and t.v == ")" then
            self:next()
            return args
        elseif t.t == "eof" then
            fail("Missing “)” for " .. name .. "(", open.pos)
        else
            fail("Expected “,” or “)” but found “" .. self:describe(t) .. "”", t.pos)
        end
    end
end

-- Argument of a function written without parentheses: sin x, sin 2x, ln x^2.
function Parser:parseBareArgument()
    local arg = self:parsePower()
    while true do
        local t = self:peek()
        if t.t == "id" and not self:isFunctionName(t.v) then
            arg = E.mul({ arg, self:parsePower() })
        else
            return arg
        end
    end
end

-- Treat `name` as a variable/constant (so "name(" is a product)?
function Parser:isValueName(name)
    if E.CONSTANTS[name] then return true end
    if self.ctx.isVariable and self.ctx.isVariable(name) then return true end
    -- single letters are variables unless they are defined functions;
    -- f, g and h followed by "(" are function calls.
    if #name == 1 or (P.chars(name)[2] == nil) then
        return not (name == "f" or name == "g" or name == "h")
    end
    return false
end

function Parser:parseName(t)
    local name = resolveName(t.v)
    local nextTok = self:peek()
    local isCall = nextTok.t == "op" and nextTok.v == "("
    if isCall then
        if self:isFunctionName(name) or not self:isValueName(name) then
            -- "xsin(" → x·sin(  when the name ends with a known function
            if not self:isFunctionName(name) and not (self.ctx.allowUnknownCall and self.ctx.allowUnknownCall(name)) then
                for len = #name - 1, 2, -1 do
                    local suffix = name:sub(-len)
                    local prefix = name:sub(1, #name - len)
                    if self:isFunctionName(suffix) and prefix:match("^[%a]+$") then
                        local open = self:next()
                        local args = self:parseArgs(suffix, open)
                        local factors = {}
                        for ch in prefix:gmatch(".") do factors[#factors + 1] = E.sym(ch) end
                        factors[#factors + 1] = E.fn(resolveName(suffix), args)
                        return E.mul(factors)
                    end
                end
            end
            local open = self:next()
            local args = self:parseArgs(name, open)
            local node = E.fn(name, args)
            node.pos = t.pos
            return node
        end
        return E.sym(name)
    end
    if P.UNARY_FUNCTIONS[name] then
        if startsOperand(nextTok) then
            local arg = self:parseBareArgument()
            return E.fn(name, { arg })
        end
        fail("Missing argument for " .. name, nextTok.pos)
    end
    if self:isFunctionName(name) then
        fail("Missing “(” after " .. name, nextTok.pos)
    end
    local s = E.sym(name)
    s.pos = t.pos
    return s
end

function Parser:parseMatrix(open)
    -- [[1,2],[3,4]]  or  [1,2;3,4]  or  [1,2,3]
    local rows = {}
    if self:isOp("[") then
        while true do
            local rowOpen = self:expectOp("[")
            local row = {}
            if not self:isOp("]") then
                while true do
                    row[#row + 1] = self:parseExpr()
                    if self:isOp(",") then
                        self:next()
                    else
                        break
                    end
                end
            end
            if self:peek().t == "eof" then fail("Missing “]”", rowOpen.pos) end
            self:expectOp("]")
            rows[#rows + 1] = row
            if self:isOp(",") or self:isOp(";") then
                self:next()
            else
                break
            end
        end
    else
        local row = {}
        while true do
            if self:peek().t == "eof" then fail("Missing “]”", open.pos) end
            row[#row + 1] = self:parseExpr()
            if self:isOp(",") then
                self:next()
            elseif self:isOp(";") then
                self:next()
                rows[#rows + 1] = row
                row = {}
            else
                break
            end
        end
        rows[#rows + 1] = row
    end
    if self:peek().t == "eof" then fail("Missing “]”", open.pos) end
    self:expectOp("]")
    local width = #rows[1]
    if width == 0 then fail("A matrix needs at least one entry", open.pos) end
    local lists = {}
    for r, row in ipairs(rows) do
        if #row ~= width then
            fail("Matrix rows must have the same length (row " .. r .. " has " .. #row ..
                ", row 1 has " .. width .. ")", open.pos)
        end
        lists[r] = E.list(row)
    end
    return E.mat(lists)
end

function Parser:parsePrimary()
    local t = self:next()
    if t.t == "num" then
        return makeNumber(t)
    end
    if t.t == "id" then
        return self:parseName(t)
    end
    if t.t == "op" then
        if t.v == "(" then
            if self:isOp(")") then fail("Empty parentheses", t.pos) end
            local e = self:parseEquation()
            if self:peek().t == "eof" then fail("Missing “)”", t.pos) end
            if self:isOp(",") then fail("Unexpected “,” inside parentheses", self:peek().pos) end
            self:expectOp(")")
            return e
        end
        if t.v == "{" then
            local items = {}
            if not self:isOp("}") then
                while true do
                    if self:peek().t == "eof" then fail("Missing “}”", t.pos) end
                    items[#items + 1] = self:parseEquation()
                    if self:isOp(",") or self:isOp(";") then
                        self:next()
                    else
                        break
                    end
                end
            end
            if self:peek().t == "eof" then fail("Missing “}”", t.pos) end
            self:expectOp("}")
            return E.list(items)
        end
        if t.v == "[" then
            return self:parseMatrix(t)
        end
        if t.v == "√" then
            if self:peek().t == "eof" then fail("Missing a value after √", self:peek().pos) end
            local arg = self:parsePostfix()
            return E.fn("sqrt", { arg })
        end
        if t.v == ")" then fail("Unexpected “)”", t.pos) end
        if t.v == "]" or t.v == "}" then fail("Unexpected “" .. t.v .. "”", t.pos) end
        if t.v == "=" then fail("Expected a value before “=”", t.pos) end
        fail("Expected a value but found “" .. self:describe(t) .. "”", t.pos)
    end
    if t.t == "eof" then
        fail("Expected a value", t.pos)
    end
    fail("Unexpected “" .. self:describe(t) .. "”", t.pos)
end

-- expr ["=" expr]
function Parser:parseEquation()
    local left = self:parseExpr()
    if self:isOp("=") then
        self:next()
        if self:peek().t == "eof" then fail("Expected a value after “=”", self:peek().pos) end
        local right = self:parseExpr()
        if self:isOp("=") then fail("Only one “=” is allowed", self:peek().pos) end
        return E.eq(left, right)
    end
    return left
end

local function newParser(text, ctx)
    local self = setmetatable({}, Parser)
    self.tokens = tokenize(text)
    self.i = 1
    self.ctx = ctx or {}
    return self
end

function Parser:finish(e)
    local t = self:peek()
    if t.t ~= "eof" then
        if t.t == "op" and t.v == ")" then fail("Unexpected “)”", t.pos) end
        if t.t == "op" and (t.v == "," or t.v == ";") then
            fail("Unexpected “" .. t.v .. "” (separate arguments inside a function call)", t.pos)
        end
        fail("Unexpected “" .. self:describe(t) .. "”", t.pos)
    end
    return e
end

-- Parse an expression (equations allowed). ctx may provide
-- isFunction(name) and isVariable(name).
function P.parse(text, ctx)
    local p = newParser(text, ctx)
    if p:peek().t == "eof" then fail("Nothing to calculate", 1) end
    local e = p:parseEquation()
    return p:finish(e)
end

-- Parse a calculator line. Returns a statement:
--   {kind = "assign", name, value}
--   {kind = "define", name, params, body}
--   {kind = "expr", expr}
function P.parseStatement(text, ctx)
    ctx = ctx or {}
    local tokens = tokenize(text)
    if tokens[1].t == "eof" then fail("Nothing to calculate", 1) end
    -- name := expr / name = expr
    if tokens[1].t == "id" and tokens[2].t == "op" and (tokens[2].v == "=" or tokens[2].v == ":=") then
        local name = resolveName(tokens[1].v)
        if E.CONSTANTS[name] then
            if tokens[2].v == ":=" then
                fail("“" .. tokens[1].v .. "” is a constant and cannot be changed", tokens[1].pos)
            end
            -- e.g. "e = 3" is an equation
        elseif P.UNARY_FUNCTIONS[name] then
            fail("“" .. name .. "” is a built-in function and cannot be changed", tokens[1].pos)
        else
            local p = newParser(text, ctx)
            p.i = 3
            if p:peek().t == "eof" then fail("Expected a value after “=”", p:peek().pos) end
            local value = p:parseExpr()
            p:finish(value)
            return { kind = "assign", name = name, value = value }
        end
    end
    -- name(a, b) = expr
    if tokens[1].t == "id" and tokens[2].t == "op" and tokens[2].v == "(" then
        local params = {}
        local j = 3
        local ok = true
        while true do
            local t = tokens[j]
            if t.t ~= "id" then ok = false break end
            params[#params + 1] = resolveName(t.v)
            j = j + 1
            if tokens[j].t == "op" and tokens[j].v == "," then
                j = j + 1
            elseif tokens[j].t == "op" and tokens[j].v == ")" then
                j = j + 1
                break
            else
                ok = false
                break
            end
        end
        if ok and tokens[j].t == "op" and (tokens[j].v == "=" or tokens[j].v == ":=") then
            local name = resolveName(tokens[1].v)
            if P.UNARY_FUNCTIONS[name] or (ctx.isBuiltin and ctx.isBuiltin(name)) then
                fail("“" .. name .. "” is a built-in function and cannot be redefined", tokens[1].pos)
            end
            if E.CONSTANTS[name] then fail("“" .. name .. "” is a constant", tokens[1].pos) end
            local seen = {}
            for _, prm in ipairs(params) do
                if E.CONSTANTS[prm] then fail("“" .. prm .. "” is a constant and cannot be a parameter", tokens[1].pos) end
                if seen[prm] then fail("Parameter “" .. prm .. "” appears twice", tokens[1].pos) end
                seen[prm] = true
            end
            local p = newParser(text, ctx)
            p.i = j + 1
            if p:peek().t == "eof" then fail("Expected a value after “=”", p:peek().pos) end
            local body = p:parseExpr()
            p:finish(body)
            return { kind = "define", name = name, params = params, body = body }
        end
    end
    return { kind = "expr", expr = P.parse(text, ctx) }
end

return P
