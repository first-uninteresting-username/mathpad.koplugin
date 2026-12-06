--[[
Automatic simplification: constructors that return expressions in canonical
form. Sums and products are flattened, numbers folded, like terms and like
bases collected, and operands sorted. Numeric powers are normalised so that
radicals look like c·n^(1/q) with n a positive integer free of q-th powers.

Real-mode conventions (as on a graphing calculator):
  * odd roots of negative numbers are real: (-8)^(1/3) = -2,
  * square roots of negative numbers are imaginary: √(-4) = 2i,
  * variables are real: √(x²) = |x|.
]]

local E = require("mathpad.cas.expr")
local Int = require("mathpad.cas.bigint")
local Q = require("mathpad.cas.rational")
local Errors = require("mathpad.cas.errors")

local raise = Errors.raise
local num, flt, sym = E.num, E.flt, E.sym
local key, equal = E.key, E.equal

local S = {}

local MAX_DIGITS = 20000 -- refuse to build exact numbers longer than this

-- Numbers ---------------------------------------------------------------------

local function isNumeric(e) return e.k == "num" or e.k == "flt" end

local function toF(e)
    if e.k == "num" then return e.v:toNumber() end
    return e.v
end

local function checkFloat(v)
    if v ~= v then raise("The result is not a real number") end
    if v == math.huge or v == -math.huge then raise("The result is too large") end
    return flt(v)
end

local function numAdd(a, b)
    if a.k == "num" and b.k == "num" then return num(a.v + b.v) end
    return checkFloat(toF(a) + toF(b))
end

local function numMul(a, b)
    if a.k == "num" and b.k == "num" then return num(a.v * b.v) end
    return checkFloat(toF(a) * toF(b))
end

local function isZero(e) return E.isZero(e) end
local function isOne(e) return E.isOne(e) end

local function negative(e)
    -- syntactically negative: a negative number, or a product with one
    if e.k == "num" then return e.v:isNeg() end
    if e.k == "flt" then return e.v < 0 end
    if e.k == "mul" then return negative(e.args[1]) end
    return false
end
S.negative = negative

-- Forward declarations
local add, mul, pow, fn

-- Gaussian rationals (a + b·i with a, b rational) -----------------------------

-- Returns re, im (rationals) if e is an exact gaussian number, else nil.
local function gaussian(e)
    if e.k == "num" then return e.v, Q.ZERO end
    if e.k == "sym" and e.name == "i" then return Q.ZERO, Q.ONE end
    if e.k == "mul" and #e.args == 2 and e.args[1].k == "num"
        and e.args[2].k == "sym" and e.args[2].name == "i" then
        return Q.ZERO, e.args[1].v
    end
    if e.k == "add" then
        local re, im = Q.ZERO, Q.ZERO
        for _, t in ipairs(e.args) do
            if t.k == "add" then return nil end
            local r, i = gaussian(t)
            if not r then return nil end
            re, im = re + r, im + i
        end
        return re, im
    end
    return nil
end
S.gaussian = gaussian

local function fromGaussian(re, im)
    if im:isZero() then return num(re) end
    local imPart = im:isOne() and E.I or E.mul({ num(im), E.I })
    if re:isZero() then return imPart end
    return E.add({ num(re), imPart })
end

local function gaussMul(ar, ai, br, bi)
    return ar * br - ai * bi, ar * bi + ai * br
end

local function gaussPow(re, im, n)
    if n < 0 then
        local d = re * re + im * im
        if d:isZero() then raise("Division by zero") end
        re, im = re / d, Q.neg(im) / d
        n = -n
    end
    local rr, ri = Q.ONE, Q.ZERO
    while n > 0 do
        if n % 2 == 1 then rr, ri = gaussMul(rr, ri, re, im) end
        n = math.floor(n / 2)
        if n > 0 then re, im = gaussMul(re, im, re, im) end
    end
    return rr, ri
end

-- Radicals --------------------------------------------------------------------

-- n^(r/q) for a positive integer n and 0 < r/q < 1 in lowest terms.
-- Returns coefficient (Q) and a residual radical expression or nil.
local function extractRoot(n, r, q)
    -- n^(r/q) = (n^r)^(1/q)
    local factors = Int.factor(n, 20000)
    local outside = Int.ONE
    local insideParts = {} -- {base Int, exponent < q}
    for _, pe in ipairs(factors) do
        local p, e = pe[1], pe[2] * r
        local o = math.floor(e / q)
        local i = e - o * q
        if o > 0 then outside = outside * Int.pow(p, o) end
        if i > 0 then insideParts[#insideParts + 1] = { p, i } end
    end
    if #insideParts == 0 then return Q.from(outside), nil end
    -- reduce the index: gcd of q and all inside exponents
    local function gcd(a, b)
        while b ~= 0 do a, b = b, a % b end
        return a
    end
    local g = q
    for _, pe in ipairs(insideParts) do g = gcd(g, pe[2]) end
    local radicand = Int.ONE
    for _, pe in ipairs(insideParts) do radicand = radicand * Int.pow(pe[1], pe[2] / g) end
    return Q.from(outside), E.pow(num(radicand), num(Q.new(1, q / g)))
end

-- Exact power of a rational base and rational exponent.
local function numericPower(b, x)
    local bv, xv = b.v, x.v
    if xv:isInteger() then
        local n = xv.n:toNumber()
        if bv:isZero() then
            if n < 0 then raise("Division by zero") end
            if n == 0 then return E.ONE end
            return E.ZERO
        end
        if math.abs(n) * math.max(bv.n:numDigits(), bv.d:numDigits()) > MAX_DIGITS and not
            (bv.n:isOne() and bv.d:isOne()) and not (Q.abs(bv):isOne()) then
            raise("The exact result is too large; use ≈ for an approximation")
        end
        return num(Q.pow(bv, n))
    end
    if bv:isZero() then
        if xv:isNeg() then raise("Division by zero") end
        return E.ZERO
    end
    if Q.abs(bv):isOne() and not bv:isNeg() then return E.ONE end
    -- split exponent: x = k + f, 0 < f < 1
    local k = Q.floor(xv)
    local f = xv - Q.from(k)
    local p, qd = f.n:toNumber(), f.d:toNumber()
    local sign = 1
    local abase = bv
    local unitFactor = nil
    if bv:isNeg() then
        abase = Q.neg(bv)
        if qd % 2 == 1 then
            -- real odd root: (-a)^(p/q) = (-1)^p a^(p/q)
            local whole = xv.n:toNumber()
            if whole % 2 ~= 0 then sign = -1 end
        elseif qd == 2 then
            -- (-a)^(m/2) = i^m a^(m/2)
            local m = xv.n:toNumber()
            unitFactor = pow(E.I, num(m))
        else
            -- other even roots of negatives stay as (-1)^x
            unitFactor = E.pow(E.MINUS_ONE, num(xv))
        end
    end
    -- abase^x = abase^k * abase^f ; abase = n/d
    -- abase^f = n^f / d^f = n^f * d^(1-f) / d
    local coef = Q.pow(abase, k:toNumber())
    local factors = {}
    local nPart, dPart = abase.n, abase.d
    if not nPart:isOne() then
        local c, rad = extractRoot(nPart, p, qd)
        coef = coef * c
        if rad then factors[#factors + 1] = rad end
    end
    if not dPart:isOne() then
        local c, rad = extractRoot(dPart, qd - p, qd)
        coef = coef * c / Q.from(dPart)
        if rad then factors[#factors + 1] = rad end
    end
    if sign < 0 then coef = Q.neg(coef) end
    local parts = { num(coef) }
    for _, r in ipairs(factors) do parts[#parts + 1] = r end
    if unitFactor then parts[#parts + 1] = unitFactor end
    if #factors == 0 and not unitFactor then return num(coef) end
    -- radicals from n and d have the same index; combine them
    return mul(parts)
end

-- Float power of numeric operands (principal value, may be complex).
local function floatPower(b, x)
    local bv, xv = toF(b), toF(x)
    if bv == 0 then
        if xv < 0 then raise("Division by zero") end
        if xv == 0 then return flt(1) end
        return flt(0)
    end
    if bv < 0 and xv ~= math.floor(xv) then
        -- an exact odd-denominator exponent keeps real roots
        if x.k == "num" and x.v.d:toNumber() % 2 == 1 then
            local r = (-bv) ^ xv
            if x.v.n:toNumber() % 2 ~= 0 then r = -r end
            return checkFloat(r)
        end
        local r = (-bv) ^ xv
        local re, im = r * math.cos(math.pi * xv), r * math.sin(math.pi * xv)
        if math.abs(re) < 1e-15 * r then re = 0 end
        return add({ checkFloat(re), mul({ checkFloat(im), E.I }) })
    end
    return checkFloat(bv ^ xv)
end

-- Real-valued for real values of the variables? (conservative: false when unsure)
local REAL_FN = { sin = true, cos = true, tan = true, atan = true, sinh = true, cosh = true, tanh = true,
    asinh = true, abs = true, sign = true, floor = true, ceil = true, round = true }
local function isReal(e)
    local k = e.k
    if k == "num" or k == "flt" then return true end
    if k == "sym" then return e.name ~= "i" end
    if k == "add" or k == "mul" then
        for _, a in ipairs(e.args) do
            if not isReal(a) then return false end
        end
        return true
    end
    if k == "pow" then
        local b, x = e.args[1], e.args[2]
        if x.k == "num" and (x.v:isInteger() or x.v.d.sign > 0 and Int.modSmall(x.v.d, 2) == 1) then
            return isReal(b)
        end
        local positiveBase = (b.k == "num" and not b.v:isNeg()) or (b.k == "sym" and (b.name == "e" or b.name == "pi"))
        return positiveBase and isReal(x)
    end
    if k == "fn" then
        if not REAL_FN[e.name] then return false end
        for _, a in ipairs(e.args) do
            if not isReal(a) then return false end
        end
        return true
    end
    return false
end
S.isReal = isReal

-- Branch class of an exponent for negative bases: "int", "odd" (real odd
-- roots), or "even" (principal value: even denominators, symbolic, floats).
local function expClass(x)
    if x.k == "num" then
        if x.v:isInteger() then return "int" end
        if Int.modSmall(x.v.d, 2) == 1 then return "odd" end
    end
    return "even"
end

local function positiveBase(b)
    return (b.k == "num" and not b.v:isNeg()) or (b.k == "sym" and (b.name == "e" or b.name == "pi"))
end

-- Sums ------------------------------------------------------------------------

-- Split a term into numeric coefficient and the rest.
local function splitCoef(t)
    if t.k == "mul" and isNumeric(t.args[1]) then
        local rest = {}
        for i = 2, #t.args do rest[#rest + 1] = t.args[i] end
        if #rest == 1 then return t.args[1], rest[1] end
        return t.args[1], E.mul(rest)
    end
    return E.ONE, t
end
S.splitCoef = splitCoef

local function hasKind(args, kind)
    for _, a in ipairs(args) do
        if a.k == kind then return true end
    end
    return false
end

add = function(args)
    if hasKind(args, "mat") then return S.matrixAdd(args) end
    if hasKind(args, "list") then return S.listOp("add", args) end
    -- flatten
    local flat = {}
    local function push(a)
        if a.k == "add" then
            for _, t in ipairs(a.args) do push(t) end
        else
            if a.k == "eq" or a.k == "list" or a.k == "mat" or a.k == "str" then
                raise("Cannot add " .. (a.k == "eq" and "an equation" or a.k == "list" and "a list"
                    or a.k == "mat" and "a matrix" or "text") .. " here")
            end
            flat[#flat + 1] = a
        end
    end
    for _, a in ipairs(args) do push(a) end
    local const = E.ZERO
    local groups, order = {}, {}
    for _, t in ipairs(flat) do
        if isNumeric(t) then
            const = numAdd(const, t)
        else
            local c, rest = splitCoef(t)
            local kk = key(rest)
            local g = groups[kk]
            if g then
                g.coef = numAdd(g.coef, c)
            else
                groups[kk] = { coef = c, rest = rest }
                order[#order + 1] = kk
            end
        end
    end
    local terms = {}
    local again = false
    for _, kk in ipairs(order) do
        local g = groups[kk]
        if not isZero(g.coef) then
            local t
            if isOne(g.coef) and g.coef.k == "num" then
                t = g.rest
            else
                t = mul({ g.coef, g.rest })
            end
            -- a coefficient distributed over a sum may give new like terms
            if t.k == "add" or isNumeric(t) then again = true end
            terms[#terms + 1] = t
        end
    end
    if again then
        if not isZero(const) then terms[#terms + 1] = const end
        return add(terms)
    end
    if not isZero(const) then
        table.insert(terms, 1, const)
    elseif #terms == 0 then
        return const
    end
    if #terms == 0 then return E.ZERO end
    if #terms == 1 then return terms[1] end
    E.sortArgs(terms)
    return E.add(terms)
end

-- Products --------------------------------------------------------------------

local function isPositiveRationalRadical(f)
    return f.k == "pow" and f.args[1].k == "num" and not f.args[1].v:isNeg()
        and f.args[2].k == "num" and not f.args[2].v:isInteger()
end

mul = function(args)
    if hasKind(args, "mat") then return S.matrixMul(args) end
    if hasKind(args, "list") then return S.listOp("mul", args) end
    local list = args
    for _ = 1, 12 do
        local flat = {}
        local function push(a)
            if a.k == "mul" then
                for _, f in ipairs(a.args) do push(f) end
            else
                if a.k == "eq" or a.k == "str" then
                    raise("Cannot multiply " .. (a.k == "eq" and "an equation" or "text"))
                end
                flat[#flat + 1] = a
            end
        end
        for _, a in ipairs(list) do push(a) end

        local coef = E.ONE
        local groups, order = {}, {}
        for _, f in ipairs(flat) do
            if isNumeric(f) then
                coef = numMul(coef, f)
            else
                local b = E.base(f)
                local kk = key(b)
                local g = groups[kk]
                if g then
                    g.exps[#g.exps + 1] = E.exponent(f)
                    g.items[#g.items + 1] = f
                    g.count = g.count + 1
                else
                    groups[kk] = { base = b, exps = { E.exponent(f) }, items = { f }, count = 1, orig = f }
                    order[#order + 1] = kk
                end
            end
        end
        if isZero(coef) then
            return coef.k == "flt" and flt(0) or E.ZERO
        end
        local factors = {}
        local again = false
        local function place(p)
            if isNumeric(p) then
                coef = numMul(coef, p)
            elseif p.k == "mul" then
                for _, f in ipairs(p.args) do factors[#factors + 1] = f end
                again = true
            else
                factors[#factors + 1] = p
            end
        end
        for _, kk in ipairs(order) do
            local g = groups[kk]
            if g.count == 1 then
                place(g.orig)
            elseif positiveBase(g.base) then
                place(pow(g.base, add(g.exps)))
            else
                -- x^a·x^b = x^(a+b) only within one branch convention:
                -- real odd roots and principal even roots do not mix
                local oddish, evenish = {}, {}
                local hasOdd, hasEven = false, false
                for _, x in ipairs(g.exps) do
                    local c = expClass(x)
                    if c == "odd" then hasOdd = true end
                    if c == "even" then hasEven = true end
                    if c == "even" then evenish[#evenish + 1] = x else oddish[#oddish + 1] = x end
                end
                local function sumOK(list, want)
                    local c = expClass(add(list))
                    return c == "int" or c == want
                end
                if not hasEven and sumOK(g.exps, "odd") then
                    place(pow(g.base, add(g.exps)))
                elseif not hasOdd and sumOK(g.exps, "even") then
                    place(pow(g.base, add(g.exps)))
                else
                    -- combine each convention separately
                    if #oddish > 0 then place(pow(g.base, add(oddish))) end
                    if #evenish > 0 then
                        if sumOK(evenish, "even") then
                            place(pow(g.base, add(evenish)))
                        else
                            for _, f in ipairs(g.items) do
                                if expClass(E.exponent(f)) == "even" then factors[#factors + 1] = f end
                            end
                        end
                    end
                end
            end
        end
        if isZero(coef) then return E.ZERO end

        -- combine numeric radicals with the same index: √2·√3 = √6
        local byIndex, radicalCount = {}, 0
        for idx, f in ipairs(factors) do
            if isPositiveRationalRadical(f) then
                local q = f.args[2].v.d:toNumber()
                byIndex[q] = byIndex[q] or {}
                table.insert(byIndex[q], idx)
                radicalCount = radicalCount + 1
            end
        end
        if radicalCount > 1 then
            local remove = {}
            for q, idxs in pairs(byIndex) do
                if #idxs > 1 then
                    local radicand = Q.ONE
                    for _, idx in ipairs(idxs) do
                        local f = factors[idx]
                        local r = f.args[2].v * Q.from(q) -- integer numerator
                        radicand = radicand * Q.pow(f.args[1].v, r.n:toNumber())
                        remove[idx] = true
                    end
                    factors[#factors + 1] = pow(num(radicand), num(Q.new(1, q)))
                    again = true
                end
            end
            if again then
                local kept = {}
                for idx, f in ipairs(factors) do
                    if not remove[idx] then kept[#kept + 1] = f end
                end
                factors = kept
            end
        end

        -- exact complex numbers multiply out: (1+i)(1-i) = 2
        if #factors >= 1 and coef.k == "num" then
            local allGauss, anySum = true, false
            for _, f in ipairs(factors) do
                if f.k == "add" then anySum = true end
                if not gaussian(f) then
                    allGauss = false
                    break
                end
            end
            if allGauss and (anySum or #factors > 1) then
                local re, im = coef.v, Q.ZERO
                for _, f in ipairs(factors) do
                    local br, bi = gaussian(f)
                    re, im = gaussMul(re, im, br, bi)
                end
                return fromGaussian(re, im)
            end
        end

        if not again then
            if #factors == 0 then return coef end
            -- a number times a single sum distributes: 2(x+1) = 2x + 2
            if #factors == 1 and factors[1].k == "add" and not isOne(coef) then
                local terms = {}
                for i, t in ipairs(factors[1].args) do terms[i] = mul({ coef, t }) end
                return add(terms)
            end
            if #factors == 1 and isOne(coef) and coef.k == "num" then return factors[1] end
            E.sortArgs(factors)
            if not (isOne(coef) and coef.k == "num") then
                table.insert(factors, 1, coef)
            end
            if #factors == 1 then return factors[1] end
            return E.mul(factors)
        end
        list = { coef }
        for _, f in ipairs(factors) do list[#list + 1] = f end
    end
    raise("Internal error: product simplification did not settle")
end

-- Powers ----------------------------------------------------------------------

local function isEven(e) return e.k == "num" and e.v:isInteger() and e.v.n:isEven() end

pow = function(b, x)
    if b.k == "eq" or b.k == "str" or x.k == "eq" or x.k == "mat" then
        raise("Cannot raise " .. (b.k == "eq" and "an equation" or "this") .. " to a power")
    end
    if b.k == "mat" then
        return S.matrixPower(b, x)
    end
    if b.k == "list" or x.k == "list" then return S.listOp("pow", { b, x }) end
    -- trivial cases
    if isZero(x) then
        if x.k == "flt" or b.k == "flt" then return flt(1) end
        return E.ONE
    end
    if isOne(x) and x.k == "num" then return b end
    if isNumeric(b) and isNumeric(x) then
        if b.k == "num" and x.k == "num" then return numericPower(b, x) end
        return floatPower(b, x)
    end
    if isZero(b) then
        if isNumeric(x) then
            if E.isNegNum(x) then raise("Division by zero") end
            return b
        end
        return E.pow(b, x)
    end
    if isOne(b) and b.k == "num" then return E.ONE end
    -- i^n
    if b.k == "sym" and b.name == "i" and E.isInteger(x) then
        local n = x.v.n:modSmall(4)
        if x.v.n:isNeg() and n ~= 0 then n = 4 - n end
        if n == 0 then return E.ONE end
        if n == 1 then return E.I end
        if n == 2 then return E.MINUS_ONE end
        return E.mul({ E.MINUS_ONE, E.I })
    end
    -- e^ln(u) = u ; e^(c·ln(u)) = u^c ; e^(i·k·π) = cos(kπ) + i·sin(kπ)
    if b.k == "sym" and b.name == "e" then
        if x.k == "mul" then
            local k, hasI, hasPi, other = Q.ONE, false, false, false
            for _, f in ipairs(x.args) do
                if f.k == "num" then k = k * f.v
                elseif f.k == "sym" and f.name == "i" and not hasI then hasI = true
                elseif f.k == "sym" and f.name == "pi" and not hasPi then hasPi = true
                else other = true end
            end
            if hasI and hasPi and not other then
                local kpi = mul({ num(k), E.PI })
                local c, sn = fn("cos", { kpi }), fn("sin", { kpi })
                if c.k ~= "fn" and sn.k ~= "fn" then
                    return add({ c, mul({ sn, E.I }) })
                end
            end
        end
        if x.k == "fn" and x.name == "ln" then return x.args[1] end
        if x.k == "mul" and #x.args == 2 and x.args[1].k == "num" and x.args[2].k == "fn"
            and x.args[2].name == "ln" then
            -- e^(c·ln u) = u^c; only for denominators 1 and 2, where the
            -- principal value agrees with the real-mode root convention
            local dv = x.args[1].v.d
            if dv:isOne() or (dv.sign == 1 and #dv == 1 and dv[1] == 2) then
                return pow(x.args[2].args[1], x.args[1])
            end
        end
    end
    local xInt = E.isInteger(x)
    -- exact complex base with integer exponent
    if xInt and b.k == "add" then
        local re, im = gaussian(b)
        if re then
            local n = x.v.n:toNumber()
            if math.abs(n) > 10000 then raise("The exponent is too large") end
            local rr, ri = gaussPow(re, im, n)
            return fromGaussian(rr, ri)
        end
    end
    -- (r^s)^x
    if b.k == "pow" then
        local r, s = b.args[1], b.args[2]
        if xInt then
            return pow(r, mul({ s, x }))
        end
        -- real mode: (u^n)^(1/n) = |u| for even n, u for odd n
        if E.isInteger(s) and x.k == "num" and (x.v * s.v):isOne() and isReal(r) then
            if isEven(s) then return fn("abs", { r }) end
            return r
        end
        -- (e^s)^x = e^(s·x) needs a real s (real mode: variables are real)
        if ((r.k == "sym" and r.name == "e") or (r.k == "num" and not r.v:isNeg())) and isReal(s) then
            return pow(r, mul({ s, x }))
        end
        -- (u^(2k))^(p/q) with an even integer power: |u|^(2k·p/q)
        if isEven(s) and x.k == "num" and isReal(r) then
            return pow(fn("abs", { r }), mul({ s, x }))
        end
        return E.pow(b, x)
    end
    -- products
    if b.k == "mul" then
        if xInt then
            local fs = {}
            for i, f in ipairs(b.args) do fs[i] = pow(f, x) end
            return mul(fs)
        end
        -- pull out a positive numeric coefficient: (4u)^(1/2) = 2·u^(1/2)
        local c = b.args[1]
        if isNumeric(c) then
            local rest = {}
            for i = 2, #b.args do rest[#rest + 1] = b.args[i] end
            local restE = #rest == 1 and rest[1] or E.mul(rest)
            if E.isNegNum(c) then
                -- keep the sign inside unless the coefficient is -1
                if c.k == "num" and Q.abs(c.v):isOne() then
                    return E.pow(b, x)
                end
                local absC = c.k == "num" and num(Q.abs(c.v)) or flt(-c.v)
                return mul({ pow(absC, x), pow(mul({ E.MINUS_ONE, restE }), x) })
            end
            return mul({ pow(c, x), pow(restE, x) })
        end
    end
    -- (-x)^n style negatives are handled by the product rule above
    return E.pow(b, x)
end

-- Functions -------------------------------------------------------------------

local function negate(e) return mul({ E.MINUS_ONE, e }) end

-- If e = k·π with k rational, return k.
local function piMultiple(e)
    if isZero(e) and e.k == "num" then return Q.ZERO end
    if e.k == "sym" and e.name == "pi" then return Q.ONE end
    if e.k == "mul" and #e.args == 2 and e.args[1].k == "num" and e.args[2].k == "sym"
        and e.args[2].name == "pi" then
        return e.args[1].v
    end
    return nil
end

local SQRT2_2, SQRT3_2, SQRT3, SQRT3_3
local function radicals()
    if not SQRT2_2 then
        SQRT2_2 = mul({ E.HALF, pow(E.TWO, E.HALF) })
        SQRT3_2 = mul({ E.HALF, pow(num(3), E.HALF) })
        SQRT3 = pow(num(3), E.HALF)
        SQRT3_3 = mul({ num(Q.new(1, 3)), pow(num(3), E.HALF) })
    end
end

-- sin(m·15°) for m = 0..23 when exact; nil otherwise.
local function sinTable(m)
    radicals()
    local t = {
        [0] = E.ZERO, [2] = E.HALF, [3] = SQRT2_2, [4] = SQRT3_2, [6] = E.ONE,
        [8] = SQRT3_2, [9] = SQRT2_2, [10] = E.HALF, [12] = E.ZERO,
    }
    if m < 12 then return t[m] end
    local v = t[m - 12]
    if v then return negate(v) end
    return nil
end

-- Exact sin/cos at a rational multiple k of π, or nil.
local function trigAt(name, k)
    local m = k * Q.from(12)
    if not m:isInteger() then return nil end
    local mi = m.n:modSmall(24)
    if m.n:isNeg() and mi ~= 0 then mi = 24 - mi end
    if name == "sin" then return sinTable(mi) end
    if name == "cos" then return sinTable((mi + 6) % 24) end
    return nil
end

local FLOAT_FN = {
    sin = math.sin, cos = math.cos, tan = math.tan,
    asin = math.asin, acos = math.acos, atan = math.atan,
    sinh = math.sinh, cosh = math.cosh, tanh = math.tanh,
    asinh = function(x) return math.log(x + math.sqrt(x * x + 1)) end,
    acosh = function(x) return math.log(x + math.sqrt(x * x - 1)) end,
    atanh = function(x) return 0.5 * math.log((1 + x) / (1 - x)) end,
    ln = math.log, log = math.log10,
    abs = math.abs, floor = math.floor, ceil = math.ceil,
    sign = function(x) return x > 0 and 1 or (x < 0 and -1 or 0) end,
    round = function(x) return x >= 0 and math.floor(x + 0.5) or -math.floor(-x + 0.5) end,
}
S.FLOAT_FN = FLOAT_FN

-- Functions that are odd: f(-u) = -f(u).
local ODD = { sin = true, tan = true, asin = true, atan = true, sinh = true, tanh = true,
    asinh = true, atanh = true }
local EVEN = { cos = true, cosh = true }

local inverseTrigKeys
local function inverseTrig(name, v)
    radicals()
    if not inverseTrigKeys then
        local pi = E.PI
        local function k(q) return mul({ num(q), pi }) end
        inverseTrigKeys = {
            asin = {
                [key(E.ZERO)] = E.ZERO, [key(E.HALF)] = k(Q.new(1, 6)), [key(SQRT2_2)] = k(Q.new(1, 4)),
                [key(SQRT3_2)] = k(Q.new(1, 3)), [key(E.ONE)] = k(Q.new(1, 2)),
            },
            atan = {
                [key(E.ZERO)] = E.ZERO, [key(SQRT3_3)] = k(Q.new(1, 6)), [key(E.ONE)] = k(Q.new(1, 4)),
                [key(SQRT3)] = k(Q.new(1, 3)),
            },
        }
    end
    local neg = negative(v)
    local av = neg and negate(v) or v
    if name == "acos" then
        local a = inverseTrigKeys.asin[key(av)]
        if not a then return nil end
        -- acos(v) = π/2 − asin(v)
        local asinV = neg and negate(a) or a
        return add({ mul({ E.HALF, E.PI }), negate(asinV) })
    end
    local a = inverseTrigKeys[name][key(av)]
    if not a then return nil end
    if neg then return negate(a) end
    return a
end

local function isPowerOfTen(i)
    local s = tostring(i)
    return s:match("^10*$") ~= nil, #s - 1
end

fn = function(name, args)
    local a = args[1]
    -- functions defined through others
    if name == "sqrt" then return pow(a, E.HALF) end
    if name == "exp" then return pow(E.EULER, a) end
    if name == "root" then
        if not args[2] then raise("root needs two arguments: root(x, n)") end
        return pow(a, pow(args[2], E.MINUS_ONE))
    end
    if name == "cbrt" then return pow(a, num(Q.new(1, 3))) end
    if name == "sec" then return pow(fn("cos", { a }), E.MINUS_ONE) end
    if name == "csc" then return pow(fn("sin", { a }), E.MINUS_ONE) end
    if name == "cot" then return pow(fn("tan", { a }), E.MINUS_ONE) end
    if name == "log" and args[2] then
        local b = args[2]
        if b.k == "num" and Q.cmp(b.v, Q.from(10)) == 0 then return fn("log", { a }) end
        if b.k == "sym" and b.name == "e" then return fn("ln", { a }) end
        return mul({ fn("ln", { a }), pow(fn("ln", { b }), E.MINUS_ONE) })
    end
    if a and (a.k == "list") and #args == 1 and FLOAT_FN[name] then
        -- map elementwise
        local items = {}
        for i, v in ipairs(a.args) do items[i] = fn(name, { v }) end
        return E.list(items)
    end
    if #args == 1 and FLOAT_FN[name] then
        -- float argument: evaluate numerically
        if a.k == "flt" then
            local v = FLOAT_FN[name](a.v)
            if name == "ln" and a.v < 0 then
                return add({ checkFloat(math.log(-a.v)), mul({ flt(math.pi), E.I }) })
            end
            if name == "log" and a.v < 0 then
                return add({ checkFloat(math.log10(-a.v)), mul({ flt(math.pi / math.log(10)), E.I }) })
            end
            if v ~= v then raise(name .. "(" .. tostring(a.v) .. ") is not a real number") end
            if (name == "tan") and math.abs(v) > 1e15 then raise("tan is undefined there") end
            return checkFloat(v)
        end
        -- odd and even symmetry
        if ODD[name] and negative(a) then return negate(fn(name, { negate(a) })) end
        if EVEN[name] and negative(a) then return fn(name, { negate(a) }) end
    end
    if name == "sin" or name == "cos" or name == "tan" then
        local k = piMultiple(a)
        if k then
            if name == "tan" then
                local s, c = trigAt("sin", k), trigAt("cos", k)
                if s and c then
                    if isZero(c) then
                        raise("tan is undefined at " .. require("mathpad.cas.printer").linear(mul({ num(k), E.PI })))
                    end
                    return mul({ s, pow(c, E.MINUS_ONE) })
                end
            else
                local v = trigAt(name, k)
                if v then return v end
            end
        end
        -- inverse compositions
        if a.k == "fn" and a.name == "a" .. name then return a.args[1] end
    elseif name == "asin" or name == "acos" or name == "atan" then
        local v = inverseTrig(name, a)
        if v then return v end
        if a.k == "num" and (name == "asin" or name == "acos") and Q.cmp(Q.abs(a.v), Q.ONE) > 0 then
            raise(name .. "(" .. tostring(a.v) .. ") is not a real number")
        end
    elseif name == "sinh" or name == "tanh" or name == "asinh" or name == "atanh" then
        if isZero(a) then return E.ZERO end
    elseif name == "cosh" then
        if isZero(a) then return E.ONE end
    elseif name == "ln" then
        if a.k == "num" then
            if a.v:isZero() then raise("ln(0) is undefined") end
            if a.v:isOne() then return E.ZERO end
            if a.v:isNeg() then
                -- ln(−a) = ln(a) + iπ
                return add({ fn("ln", { num(Q.neg(a.v)) }), mul({ E.I, E.PI }) })
            end
            if not a.v.d:isOne() then
                -- ln(n/d) = ln(n) − ln(d)
                return add({ fn("ln", { num(a.v.n) }), mul({ E.MINUS_ONE, fn("ln", { num(a.v.d) }) }) })
            end
            -- ln(p^k) = k·ln(p)
            local n = a.v.n
            for k = 2, math.min(64, n:numDigits() * 4) do
                local r = Int.iroot(n, k)
                if Int.pow(r, k) == n then
                    -- largest k first is not needed: recursion reduces further
                    return mul({ num(k), fn("ln", { num(r) }) })
                end
            end
        end
        if a.k == "sym" and a.name == "e" then return E.ONE end
        -- ln(e^u) = u needs a real u (the imaginary part must stay in (−π, π])
        if a.k == "pow" and a.args[1].k == "sym" and a.args[1].name == "e" and isReal(a.args[2]) then
            return a.args[2]
        end
    elseif name == "log" then
        if a.k == "num" then
            if a.v:isZero() then raise("log(0) is undefined") end
            if a.v:isOne() then return E.ZERO end
            if not a.v:isNeg() then
                if a.v.d:isOne() then
                    local p, n = isPowerOfTen(a.v.n)
                    if p then return num(n) end
                elseif a.v.n:isOne() then
                    local p, n = isPowerOfTen(a.v.d)
                    if p then return num(-n) end
                end
            end
        end
        if a.k == "pow" and a.args[1].k == "num" and Q.cmp(a.args[1].v, Q.from(10)) == 0 and isReal(a.args[2]) then
            return a.args[2]
        end
    elseif name == "abs" then
        if a.k == "num" then return num(Q.abs(a.v)) end
        if a.k == "sym" and (a.name == "pi" or a.name == "e" or a.name == "inf") then return a end
        if a.k == "sym" and a.name == "i" then return E.ONE end
        if a.k == "fn" and a.name == "abs" then return a end
        local re, im = gaussian(a)
        if re then return pow(num(re * re + im * im), E.HALF) end
        if a.k == "mul" and isNumeric(a.args[1]) then
            local rest = {}
            for i = 2, #a.args do rest[#rest + 1] = a.args[i] end
            local c = a.args[1]
            local absC = c.k == "num" and num(Q.abs(c.v)) or flt(math.abs(c.v))
            return mul({ absC, fn("abs", { #rest == 1 and rest[1] or E.mul(rest) }) })
        end
        if a.k == "pow" and isEven(a.args[2]) and isReal(a.args[1]) then return a end
        if a.k == "pow" and a.args[1].k == "sym" and a.args[1].name == "e" and isReal(a.args[2]) then return a end
    elseif name == "sign" then
        if a.k == "num" then return num(a.v:sign()) end
    elseif name == "floor" or name == "ceil" or name == "round" then
        if a.k == "num" then
            local v = a.v
            if v:isInteger() then return a end
            local fl = Q.floor(v)
            if name == "floor" then return num(fl) end
            if name == "ceil" then return num(fl + Int.ONE) end
            -- round half away from zero
            if v:isNeg() then
                return num(-(Q.floor(Q.neg(v) + Q.new(1, 2))))
            end
            return num(Q.floor(v + Q.new(1, 2)))
        end
    elseif name == "factorial" then
        if a.k == "num" then
            if not a.v:isInteger() or a.v:isNeg() then
                raise("Factorial needs a whole number ≥ 0")
            end
            local n = a.v.n:toNumber()
            if n > 3000 then raise("The exact result is too large; use ≈ for an approximation") end
            return num(Int.factorial(n))
        end
        if a.k == "flt" then
            if a.v < 0 or a.v ~= math.floor(a.v) then raise("Factorial needs a whole number ≥ 0") end
            local r = 1
            for i = 2, a.v do r = r * i end
            return checkFloat(r)
        end
    end
    return E.fn(name, args)
end

-- Public API ------------------------------------------------------------------

S.add = add
S.mul = mul
S.pow = pow
S.fn = fn

function S.neg(a) return mul({ E.MINUS_ONE, a }) end
function S.sub(a, b) return add({ a, mul({ E.MINUS_ONE, b }) }) end
function S.div(a, b) return mul({ a, pow(b, E.MINUS_ONE) }) end
function S.inv(a) return pow(a, E.MINUS_ONE) end

-- Re-simplify a whole tree bottom-up.
local function simplify(e)
    local k = e.k
    if k == "num" or k == "flt" or k == "sym" or k == "str" then return e end
    local args = {}
    for i, a in ipairs(e.args) do args[i] = simplify(a) end
    if k == "add" then return add(args) end
    if k == "mul" then return mul(args) end
    if k == "pow" then return pow(args[1], args[2]) end
    if k == "fn" then return fn(e.name, args) end
    return E.withArgs(e, args)
end
S.simplify = simplify

-- Matrix hooks (set by cas.matrix to avoid a dependency cycle).
function S.matrixPower() raise("Matrix powers are not available") end
function S.matrixAdd() raise("Matrix sums are not available") end
function S.matrixMul() raise("Matrix products are not available") end

-- Element-wise arithmetic on lists, with numbers broadcast: {1,2}+1 = {2,3}.
function S.listOp(op, args)
    local len
    for _, a in ipairs(args) do
        if a.k == "list" then
            if len and #a.args ~= len then raise("Lists must have the same length") end
            len = #a.args
        elseif a.k == "mat" or a.k == "eq" or a.k == "str" then
            raise("Cannot combine a list with this")
        end
    end
    local items = {}
    for i = 1, len do
        local parts = {}
        for j, a in ipairs(args) do
            parts[j] = a.k == "list" and a.args[i] or a
        end
        if op == "add" then items[i] = add(parts)
        elseif op == "mul" then items[i] = mul(parts)
        else items[i] = pow(parts[1], parts[2]) end
    end
    return E.list(items)
end

return S
