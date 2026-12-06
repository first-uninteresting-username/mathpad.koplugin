--[[
Printing expressions.

  Printer.linear(e, opts)  one-line text that the parser reads back
                           ("3x^2·sin(x) + √2/2", "x/(2y)", "{x = −1, x = 1}")
  Printer.boxes(e, opts)   a 2-D layout tree (fractions, exponents, radicals)
                           for ui/mathview.lua to measure and draw

opts.digits: significant digits for approximate numbers (default 10).
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")

local Printer = {}

local SYMBOL_NAMES = { pi = "π", inf = "∞", undefined = "undefined" }

-- Numbers -------------------------------------------------------------------

function Printer.formatFloat(v, digits)
    digits = digits or 10
    if v ~= v then return "undefined" end
    if v == math.huge then return "∞" end
    if v == -math.huge then return "-∞" end
    if v == 0 then return "0" end
    local s = string.format("%." .. digits .. "g", v)
    local mant, exp = s:match("^([^e]+)e([+-]%d+)$")
    if mant then
        if mant:find("%.") then mant = mant:gsub("0+$", ""):gsub("%.$", "") end
        local e = tonumber(exp)
        return mant .. "E" .. tostring(e)
    end
    if s:find("%.") then s = s:gsub("0+$", ""):gsub("%.$", "") end
    return s
end

-- Display order of terms in a sum ------------------------------------------------

local function isNegativeTerm(t)
    if t.k == "num" then return t.v:isNeg() end
    if t.k == "flt" then return t.v < 0 end
    if t.k == "mul" then return isNegativeTerm(t.args[1]) end
    return false
end
Printer.isNegativeTerm = isNegativeTerm

local function degree(e)
    local k = e.k
    if k == "num" or k == "flt" then return 0 end
    if k == "sym" then return E.CONSTANTS[e.name] and 0 or 1 end
    if k == "pow" then
        local x = e.args[2]
        if x.k == "num" then return degree(e.args[1]) * x.v:toNumber() end
        if x.k == "flt" then return degree(e.args[1]) * x.v end
        return 0.5
    end
    if k == "mul" then
        local d = 0
        for _, f in ipairs(e.args) do d = d + degree(f) end
        return d
    end
    if k == "add" then
        local d = 0
        for _, t in ipairs(e.args) do d = math.max(d, degree(t)) end
        return d
    end
    return 0.25 -- functions: after powers of variables, before constants
end

local function isNumber(e) return e.k == "num" or e.k == "flt" end

-- Terms ordered for reading: higher degree first, plain numbers last.
local function displayTerms(e)
    local terms = {}
    -- a + b·i: real part first
    local complexOnly = true
    for i, t in ipairs(e.args) do
        terms[i] = { t = t, d = degree(t), i = i }
        if not isNumber(t) and not (E.has(t, "i") and #E.variables(t) == 0) then complexOnly = false end
    end
    -- exponent vectors over the variables of the sum, for lexicographic order
    -- among terms of equal degree: x^2 + x·y + y^2
    local vars = E.variables(e)
    for _, t in ipairs(terms) do
        local vec = {}
        for vi, v in ipairs(vars) do vec[vi] = 0 end
        local fs = t.t.k == "mul" and t.t.args or { t.t }
        for _, f in ipairs(fs) do
            local b, x = E.base(f), E.exponent(f)
            if b.k == "sym" and (x.k == "num" or x.k == "flt") then
                for vi, v in ipairs(vars) do
                    if v == b.name then vec[vi] = vec[vi] + E.toFloat(x) end
                end
            end
        end
        t.vec = vec
    end
    table.sort(terms, function(a, b)
        local an, bn = isNumber(a.t), isNumber(b.t)
        if an ~= bn then
            if complexOnly then return an end
            return bn
        end
        if a.d ~= b.d then return a.d > b.d end
        for vi = 1, #vars do
            if a.vec[vi] ~= b.vec[vi] then return a.vec[vi] > b.vec[vi] end
        end
        local na, nb = isNegativeTerm(a.t), isNegativeTerm(b.t)
        if na ~= nb then return nb end
        return a.i < b.i
    end)
    local out = {}
    for i, t in ipairs(terms) do out[i] = t.t end
    -- two terms with the first negative read better swapped when the other
    -- is a number or a function: 1 − x², sin(x) − x·cos(x)
    if #out == 2 and isNegativeTerm(out[1]) and not isNegativeTerm(out[2])
        and (isNumber(out[2]) or out[2].k == "fn") then
        out[1], out[2] = out[2], out[1]
    end
    return out
end
Printer.displayTerms = displayTerms

-- Factors ordered for reading: numbers, then symbols/powers, then functions, then sums.
local function factorRank(f)
    if isNumber(f) then return 0 end
    local b = E.base(f)
    if b.k == "num" then
        if E.isInteger(E.exponent(f)) then return 0 end -- 2^3·3^2 (integer factorisations)
        return 1 -- radicals: 2√3
    end
    if b.k == "sym" then
        if E.CONSTANTS[b.name] then
            -- e^x reads after the variables: x·e^x
            if #E.variables(E.exponent(f)) > 0 then return 4 end
            return 2
        end
        return 3
    end
    if b.k == "fn" then return 4 end
    return 5
end

local function displayFactors(list)
    local fs = {}
    for i, f in ipairs(list) do fs[i] = { f = f, r = factorRank(f), i = i } end
    table.sort(fs, function(a, b)
        if a.r ~= b.r then return a.r < b.r end
        if a.r == 0 then
            local av, bv = E.base(a.f), E.base(b.f)
            if av.k == "num" and bv.k == "num" then
                local c = Q.cmp(av.v, bv.v)
                if c ~= 0 then return c < 0 end
            end
        end
        if a.r == 3 then
            local an, bn = E.base(a.f).name, E.base(b.f).name
            if an ~= bn then return an < bn end
        end
        return a.i < b.i
    end)
    local out = {}
    for i, f in ipairs(fs) do out[i] = f.f end
    return out
end

-- Negation without simplifying (for "a − b" printing).
local function negateTerm(t)
    if t.k == "num" then return E.num(Q.neg(t.v)) end
    if t.k == "flt" then return E.flt(-t.v) end
    if t.k == "mul" and isNumber(t.args[1]) then
        local c = negateTerm(t.args[1])
        local rest = {}
        if not (c.k == "num" and c.v:isOne()) then rest[1] = c end
        for i = 2, #t.args do rest[#rest + 1] = t.args[i] end
        if #rest == 1 then return rest[1] end
        return E.mul(rest)
    end
    return E.mul({ E.MINUS_ONE, t })
end


-- Operands of nested sums/products of the same kind, in order (raw trees
-- from the parser nest them).
local function flatten(e, kind)
    local out = {}
    local function walk(n)
        if n.k == kind then
            for _, a in ipairs(n.args) do walk(a) end
        else
            out[#out + 1] = n
        end
    end
    walk(e)
    return out
end
Printer.flatten = flatten

-- Split a product into sign, numerator factors and denominator factors.
-- The coefficient's numerator/denominator are included as num nodes.
local function splitFraction(e, keepOrder)
    local factors = e.k == "mul" and e.args or { e }
    local negative = false
    local numer, denom = {}, {}
    for _, f in ipairs(factors) do
        if f.k == "num" then
            local v = f.v
            if v:isNeg() then
                negative = not negative
                v = Q.neg(v)
            end
            if not v.n:isOne() then numer[#numer + 1] = E.num(v.n) end
            if not v.d:isOne() then denom[#denom + 1] = E.num(v.d) end
        elseif f.k == "flt" then
            local v = f.v
            if v < 0 then
                negative = not negative
                v = -v
            end
            if v ~= 1 then numer[#numer + 1] = E.flt(v) end
        elseif f.k == "pow" and E.isNegNum(f.args[2]) then
            local x = f.args[2]
            local px = x.k == "num" and E.num(Q.neg(x.v)) or E.flt(-x.v)
            if px.k == "num" and px.v:isOne() then
                denom[#denom + 1] = f.args[1]
            else
                denom[#denom + 1] = E.pow(f.args[1], px)
            end
        else
            numer[#numer + 1] = f
        end
    end
    if keepOrder then return negative, numer, denom end
    return negative, displayFactors(numer), displayFactors(denom)
end
Printer.splitFraction = splitFraction

-- Linear printing -----------------------------------------------------------------

-- Precedence levels
local P_EQ, P_ADD, P_MUL, P_NEG, P_POW, P_ATOM = 1, 2, 3, 4, 5, 6

local linear

local function wrap(s, own, need)
    if own < need then return "(" .. s .. ")" end
    return s
end

local function startsLikeOperand(s)
    -- does s start with something that juxtaposes after a number? (letter, √, (, π)
    local first = s:match("^[%z\1-\127\194-\244][\128-\191]*")
    if not first then return false end
    if first:match("^%a$") or first == "(" or first == "√" or first == "π" or first == "∞" then return true end
    if #first == 2 and (first:byte(1) == 0xCE or first:byte(1) == 0xCF) then return true end -- Greek
    return false
end

-- Returns string and its precedence.
local function lin(e, o)
    local k = e.k
    if k == "num" then
        local v = e.v
        if v:isInteger() then
            if v:isNeg() then return tostring(v.n), P_NEG end
            return tostring(v.n), P_ATOM
        end
        local s = tostring(Q.abs(v).n) .. "/" .. tostring(v.d)
        if v:isNeg() then return "-" .. s, P_NEG end
        return s, P_MUL
    end
    if k == "flt" then
        local s = Printer.formatFloat(e.v, o.digits)
        if e.v < 0 then return s, P_NEG end
        if s:find("E") then return s, P_MUL end
        return s, P_ATOM
    end
    if k == "sym" then return SYMBOL_NAMES[e.name] or e.name, P_ATOM end
    if k == "str" then return e.v, P_ATOM end
    if k == "add" then
        local terms = displayTerms(e)
        local parts = {}
        for i, t in ipairs(terms) do
            if i == 1 then
                local s, p = lin(t, o)
                parts[1] = wrap(s, p, P_ADD)
            elseif isNegativeTerm(t) then
                local s, p = lin(negateTerm(t), o)
                parts[#parts + 1] = " - " .. wrap(s, p, P_MUL)
            else
                local s, p = lin(t, o)
                parts[#parts + 1] = " + " .. wrap(s, p, P_MUL)
            end
        end
        return table.concat(parts), P_ADD
    end
    if k == "mul" or (k == "pow" and E.isNegNum(e.args[2])) then
        local negative, numer, denom = splitFraction(e)
        local function join(list)
            if #list == 1 then return lin(list[1], o) end
            local out = ""
            local prevNumber = false
            for i, f in ipairs(list) do
                local s, p = lin(f, o)
                local fs = wrap(s, p, P_NEG + 0.5)
                if i == 1 then
                    out = fs
                elseif prevNumber and startsLikeOperand(fs) then
                    out = out .. fs
                else
                    out = out .. "·" .. fs
                end
                prevNumber = (f.k == "num" or f.k == "flt") and p == P_ATOM
            end
            return out, P_MUL
        end
        local s, sp
        if #numer == 0 then s, sp = "1", P_ATOM else s, sp = join(numer) end
        if #denom > 0 then
            local d, dp = join(denom)
            if dp < P_POW then d = "(" .. d .. ")" end
            if sp < P_MUL then s = "(" .. s .. ")" end
            s = s .. "/" .. d
            sp = P_MUL
        elseif negative and sp < P_MUL then
            s = "(" .. s .. ")"
        end
        if negative then return "-" .. s, P_NEG end
        return s, sp
    end
    if k == "pow" then
        local b, x = e.args[1], e.args[2]
        local bs, bp = lin(b, o)
        if x.k == "num" and Q.cmp(x.v, Q.new(1, 2)) == 0 then
            return "√" .. wrap(bs, bp, P_ATOM), P_POW
        end
        local xs, xp = lin(x, o)
        if bp < P_ATOM or (b.k == "fn" and b.name == "factorial") then bs = "(" .. bs .. ")" end
        if xp < P_ATOM then xs = "(" .. xs .. ")" end
        return bs .. "^" .. xs, P_POW
    end
    if k == "fn" then
        if e.name == "factorial" then
            local s, p = lin(e.args[1], o)
            return wrap(s, p, P_ATOM) .. "!", P_POW
        end
        local parts = {}
        for i, a in ipairs(e.args) do parts[i] = (lin(a, o)) end
        return e.name .. "(" .. table.concat(parts, ", ") .. ")", P_ATOM
    end
    if k == "eq" then
        return (lin(e.args[1], o)) .. " = " .. (lin(e.args[2], o)), P_EQ
    end
    if k == "list" then
        local parts = {}
        for i, a in ipairs(e.args) do parts[i] = (lin(a, o)) end
        return "{" .. table.concat(parts, ", ") .. "}", P_ATOM
    end
    if k == "mat" then
        local rows = {}
        for r, row in ipairs(e.args) do
            local parts = {}
            for i, a in ipairs(row.args) do parts[i] = (lin(a, o)) end
            rows[r] = "[" .. table.concat(parts, ", ") .. "]"
        end
        return "[" .. table.concat(rows, ", ") .. "]", P_ATOM
    end
    return "?", P_ATOM
end

linear = function(e, opts)
    local s = lin(e, opts or {})
    return s
end
Printer.linear = linear

-- 2-D layout boxes --------------------------------------------------------------
-- {t="text", s=string, italic=bool}
-- {t="row", items={...}}
-- {t="frac", num=box, den=box}
-- {t="sup", base=box, exp=box}
-- {t="sqrt", body=box, index=box|nil}
-- {t="paren", body=box, open="(", close=")"}
-- {t="matrix", rows={{box,...},...}}

local function text(s, italic) return { t = "text", s = s, italic = italic } end
local function row(items)
    if #items == 1 then return items[1] end
    return { t = "row", items = items }
end
local function paren(b, open, close) return { t = "paren", body = b, open = open or "(", close = close or ")" } end

local bx

local function needParen(b, own, need)
    if own < need then return paren(b) end
    return b
end

local function symbolText(name)
    local s = SYMBOL_NAMES[name] or name
    -- variables are set in italics, constants and multi-letter names upright
    local italic = not E.CONSTANTS[name] and #s <= 2
    if name == "e" or name == "i" then italic = true end
    return text(s, italic)
end

-- Returns box and precedence.
bx = function(e, o)
    local k = e.k
    if k == "num" then
        local v = e.v
        if v:isInteger() then
            if v:isNeg() then return row({ text("−"), text(tostring(Q.abs(v).n)) }), P_NEG end
            return text(tostring(v.n)), P_ATOM
        end
        local f = { t = "frac", num = text(tostring(Q.abs(v).n)), den = text(tostring(v.d)) }
        if v:isNeg() then return row({ text("−"), f }), P_NEG end
        return f, P_MUL
    end
    if k == "flt" then
        local s = Printer.formatFloat(math.abs(e.v), o.digits)
        local b
        local mant, ex = s:match("^(.*)E(.*)$")
        if mant then
            b = row({ text(mant .. "×10"), { t = "sup", base = text(""), exp = text((ex:gsub("-", "−"))) } })
        else
            b = text(s)
        end
        if e.v < 0 then return row({ text("−"), b }), P_NEG end
        return b, mant and P_MUL or P_ATOM
    end
    if k == "sym" then return symbolText(e.name), P_ATOM end
    if k == "str" then return text(e.v), P_ATOM end
    if k == "add" then
        local terms = o.keepOrder and flatten(e, "add") or displayTerms(e)
        local items = {}
        for i, t in ipairs(terms) do
            if i == 1 then
                local b, p = bx(t, o)
                items[1] = needParen(b, p, P_ADD)
            elseif isNegativeTerm(t) then
                local b, p = bx(negateTerm(t), o)
                items[#items + 1] = text(" − ")
                items[#items + 1] = needParen(b, p, P_MUL)
            else
                local b, p = bx(t, o)
                items[#items + 1] = text(" + ")
                items[#items + 1] = needParen(b, p, P_MUL)
            end
        end
        return row(items), P_ADD
    end
    if k == "mul" or (k == "pow" and E.isNegNum(e.args[2])) then
        local negative, numer, denom = splitFraction(o.keepOrder and E.mul(flatten(e, "mul")) or e, o.keepOrder)
        local function join(list, inFraction)
            local items = {}
            local prev
            for _, f in ipairs(list) do
                local b, p = bx(f, o)
                b = needParen(b, p, inFraction and P_MUL or P_NEG + 0.5)
                if prev then
                    -- textbook spacing: 3x²·sin x → "3x² sin(x)"; a dot only
                    -- between two numbers and after multi-letter names
                    local prevIsNum = prev.k == "num" or prev.k == "flt"
                    local fb = E.base(f)
                    local pb = E.base(prev)
                    local plain = prevIsNum and (fb.k == "sym" or fb.k == "fn" or f.k == "pow" or f.k == "add")
                    if not plain then
                        if prevIsNum and (f.k == "num" or f.k == "flt" or fb.k == "num") then
                            items[#items + 1] = text("·")
                        elseif pb.k == "sym" and #pb.name > 1 and not E.CONSTANTS[pb.name] then
                            items[#items + 1] = text("·")
                        elseif f.k == "add" or (f.k == "pow" and f.args[1].k == "add") then
                            -- (x+1)(x−1): parentheses separate already
                        else
                            items[#items + 1] = text("\u{2009}")
                        end
                    end
                end
                items[#items + 1] = b
                prev = f
            end
            return row(items)
        end
        local result
        if #denom == 0 then
            result = join(numer)
        else
            local n = #numer == 0 and text("1") or join(numer, true)
            result = { t = "frac", num = n, den = join(denom, true) }
        end
        if negative then return row({ text("−"), result }), P_NEG end
        return result, (#denom > 0) and P_POW or P_MUL
    end
    if k == "pow" then
        local b, x = e.args[1], e.args[2]
        local bb, bp = bx(b, o)
        if x.k == "num" and x.v.n:isOne() and not x.v:isInteger() then
            local q = x.v.d
            local index = nil
            if not (Q.cmp(Q.from(q), Q.from(2)) == 0) then index = text(tostring(q)) end
            return { t = "sqrt", body = bb, index = index }, P_POW
        end
        local xb = bx(x, o)
        if bp < P_ATOM or (b.k == "fn" and b.name == "factorial") then bb = paren(bb) end
        return { t = "sup", base = bb, exp = xb }, P_POW
    end
    if k == "fn" then
        local name = e.name
        if name == "abs" and #e.args == 1 then
            return paren((bx(e.args[1], o)), "|", "|"), P_ATOM
        end
        if name == "factorial" then
            local b, p = bx(e.args[1], o)
            return row({ needParen(b, p, P_ATOM), text("!") }), P_POW
        end
        if (name == "floor" or name == "ceil") and #e.args == 1 then
            local l, r = "⌊", "⌋"
            if name == "ceil" then l, r = "⌈", "⌉" end
            return paren((bx(e.args[1], o)), l, r), P_ATOM
        end
        local items = {}
        for i, a in ipairs(e.args) do
            if i > 1 then items[#items + 1] = text(", ") end
            items[#items + 1] = (bx(a, o))
        end
        return row({ text(name), paren(row(items)) }), P_ATOM
    end
    if k == "eq" then
        return row({ (bx(e.args[1], o)), text(" = "), (bx(e.args[2], o)) }), P_EQ
    end
    if k == "list" then
        local items = {}
        for i, a in ipairs(e.args) do
            if i > 1 then items[#items + 1] = text(",  ") end
            items[#items + 1] = (bx(a, o))
        end
        if o.bareList then return row(items), P_ATOM end
        return paren(row(items), "{", "}"), P_ATOM
    end
    if k == "mat" then
        local rows = {}
        for r, rw in ipairs(e.args) do
            rows[r] = {}
            for c, a in ipairs(rw.args) do rows[r][c] = (bx(a, o)) end
        end
        return { t = "matrix", rows = rows }, P_ATOM
    end
    return text("?"), P_ATOM
end

function Printer.boxes(e, opts)
    local b = bx(e, opts or {})
    return b
end

return Printer
