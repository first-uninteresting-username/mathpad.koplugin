--[[
Algebraic transformations: expand, together (common denominator), cancel,
factor, and the user-facing simplify that picks the simplest equivalent form.
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local Int = require("mathpad.cas.bigint")
local S = require("mathpad.cas.simplify")
local Poly = require("mathpad.cas.poly")
local Errors = require("mathpad.cas.errors")

local raise = Errors.raise
local key = E.key

local A = {}

local MAX_TERMS = 4000

-- Expand ------------------------------------------------------------------------

local function terms(e)
    if e.k == "add" then return e.args end
    return { e }
end

local function expandProduct(a, b)
    if a.k ~= "add" and b.k ~= "add" then return S.mul({ a, b }) end
    local ta, tb = terms(a), terms(b)
    if #ta * #tb > MAX_TERMS then raise("The expansion is too large") end
    local out = {}
    for _, x in ipairs(ta) do
        for _, y in ipairs(tb) do
            out[#out + 1] = S.mul({ x, y })
        end
    end
    local r = S.add(out)
    -- products of sums inside terms (e.g. from radicals) are already flat
    return r
end

local function expandPower(b, n)
    if n > 200 then raise("The expansion is too large") end
    local result = E.ONE
    local base = b
    while n > 0 do
        if n % 2 == 1 then result = expandProduct(result, base) end
        n = math.floor(n / 2)
        if n > 0 then base = expandProduct(base, base) end
    end
    return result
end

local expand
expand = function(e)
    local k = e.k
    if k == "num" or k == "flt" or k == "sym" or k == "str" then return e end
    if k == "add" then
        local out = {}
        for i, t in ipairs(e.args) do out[i] = expand(t) end
        return S.add(out)
    end
    if k == "mul" then
        local r = E.ONE
        for _, f in ipairs(e.args) do r = expandProduct(r, expand(f)) end
        return r
    end
    if k == "pow" then
        local b, x = expand(e.args[1]), expand(e.args[2])
        if b.k == "add" and E.isInteger(x) then
            local n = x.v:toNumber()
            if n > 0 then return expandPower(b, n) end
            if n < 0 then return S.pow(expandPower(b, -n), E.MINUS_ONE) end
        end
        if b.k == "mul" and E.isInteger(x) then
            return expand(S.pow(b, x))
        end
        return S.pow(b, x)
    end
    if k == "fn" then
        local args = {}
        for i, a in ipairs(e.args) do args[i] = expand(a) end
        return S.fn(e.name, args)
    end
    local args = {}
    for i, a in ipairs(e.args) do args[i] = expand(a) end
    return E.withArgs(e, args)
end
A.expand = expand

-- Numerator and denominator --------------------------------------------------------

-- Returns numerator, denominator (both canonical) of a single term.
local function numerDenom(t)
    if t.k == "num" then
        return E.num(Q.from(t.v.n)), E.num(Q.from(t.v.d))
    end
    if t.k == "pow" and E.isNegNum(t.args[2]) then
        return E.ONE, S.pow(t.args[1], S.neg(t.args[2]))
    end
    if t.k == "mul" then
        local n, d = {}, {}
        for _, f in ipairs(t.args) do
            local fn_, fd = numerDenom(f)
            n[#n + 1] = fn_
            d[#d + 1] = fd
        end
        return S.mul(n), S.mul(d)
    end
    return t, E.ONE
end
A.numerDenom = numerDenom

-- Bases and exponents of a product (as a map key → {base, exponent Q}).
local function powerMap(e)
    local map, order = {}, {}
    local factors = e.k == "mul" and e.args or { e }
    for _, f in ipairs(factors) do
        local b, x = E.base(f), E.exponent(f)
        if f.k == "num" then
            b, x = f, E.ONE
        end
        local xv = x.k == "num" and x.v or nil
        if xv and not xv:isInteger() then xv = nil end
        if not xv then
            -- symbolic exponent: treat the whole factor as a base
            b, xv = f, Q.ONE
        end
        local kk = key(b)
        if map[kk] then
            map[kk].x = map[kk].x + xv
        else
            map[kk] = { base = b, x = xv }
            order[#order + 1] = kk
        end
    end
    return map, order
end

-- Combine a sum into one fraction: a/b + c/d = (ad + cb)/(bd), with the
-- denominator as the least common multiple of the factored denominators.
local together
together = function(e)
    local k = e.k
    if k == "add" then
        local parts = {}
        for i, t in ipairs(e.args) do
            local tt = together(t)
            local n, d = numerDenom(tt)
            parts[i] = { n = n, d = d }
        end
        -- numeric parts of denominators: lcm
        local lcmNum = Int.ONE
        local lcm, order = {}, {}
        for _, p in ipairs(parts) do
            local map, ord = powerMap(p.d)
            for _, kk in ipairs(ord) do
                local entry = map[kk]
                if entry.base.k == "num" then
                    lcmNum = Int.lcm(lcmNum, entry.base.v.n)
                elseif lcm[kk] then
                    if Q.cmp(entry.x, lcm[kk].x) > 0 then lcm[kk].x = entry.x end
                else
                    lcm[kk] = { base = entry.base, x = entry.x }
                    order[#order + 1] = kk
                end
            end
        end
        if #order == 0 and lcmNum:isOne() then return e end
        local numerTerms = {}
        for _, p in ipairs(parts) do
            local map = powerMap(p.d)
            local mult = {}
            local dn = Int.ONE
            for _, entry in pairs(map) do
                if entry.base.k == "num" then dn = dn * entry.base.v.n end
            end
            mult[1] = E.num(Q.new(lcmNum, dn))
            for _, kk in ipairs(order) do
                local have = map[kk] and map[kk].x or Q.ZERO
                local need = lcm[kk].x - have
                if not need:isZero() then mult[#mult + 1] = S.pow(lcm[kk].base, E.num(need)) end
            end
            mult[#mult + 1] = p.n
            numerTerms[#numerTerms + 1] = expand(S.mul(mult))
        end
        local denomFactors = { E.num(lcmNum) }
        for _, kk in ipairs(order) do
            denomFactors[#denomFactors + 1] = S.pow(lcm[kk].base, E.num(lcm[kk].x))
        end
        local numer = S.add(numerTerms)
        local denom = S.mul(denomFactors)
        return S.mul({ numer, S.pow(denom, E.MINUS_ONE) })
    end
    if k == "mul" then
        local out = {}
        for i, f in ipairs(e.args) do out[i] = together(f) end
        return S.mul(out)
    end
    if k == "pow" then
        return S.pow(together(e.args[1]), e.args[2])
    end
    return e
end
A.together = together

-- Numerator and denominator of a whole expression after combining fractions.
function A.fraction(e)
    local t = together(e)
    if t.k == "add" then return t, E.ONE end
    return numerDenom(t)
end

-- Factor ------------------------------------------------------------------------

-- Factor an integer: raw product of prime powers (not re-simplified).
local function factorInteger(n)
    if n:isZero() or Int.abs(n):isOne() then return E.num(Q.from(n)) end
    local factors = Int.factor(n, 400000)
    local parts = {}
    if n:isNeg() then parts[1] = E.MINUS_ONE end
    for _, pe in ipairs(factors) do
        if pe[2] == 1 then
            parts[#parts + 1] = E.num(Q.from(pe[1]))
        else
            parts[#parts + 1] = E.pow(E.num(Q.from(pe[1])), E.num(pe[2]))
        end
    end
    if #parts == 1 then return parts[1] end
    return E.mul(parts)
end
A.factorInteger = factorInteger

-- Common factor of the terms of an expanded multivariate polynomial: the
-- numeric content and the lowest power of each variable. Returns the
-- factor (canonical) and the quotient (canonical, expanded).
local function commonFactor(u, vars)
    local ts = terms(u)
    local minPow = {}
    for _, v in ipairs(vars) do minPow[v] = math.huge end
    local g = nil -- rational content
    for _, t in ipairs(ts) do
        local c, rest = S.splitCoef(t)
        if c.k ~= "num" then return E.ONE, u end
        if g == nil then
            g = Q.abs(c.v)
        else
            g = Q.new(Int.gcd(g.n * c.v.d, c.v.n * g.d), g.d * c.v.d)
        end
        local factors = rest.k == "mul" and rest.args or { rest }
        local pw = {}
        for _, f in ipairs(factors) do
            local b, x = E.base(f), E.exponent(f)
            if b.k == "sym" and x.k == "num" and x.v:isInteger() then
                pw[b.name] = (pw[b.name] or 0) + x.v:toNumber()
            end
        end
        for _, v in ipairs(vars) do
            minPow[v] = math.min(minPow[v], pw[v] or 0)
        end
    end
    -- sign: make the leading displayed term positive
    local first = require("mathpad.cas.printer").displayTerms(u.k == "add" and u or E.add({ u }))[1]
    local c1 = S.splitCoef(first)
    if c1.k == "num" and c1.v:isNeg() then g = Q.neg(g) end
    local parts = { E.num(g) }
    for _, v in ipairs(vars) do
        if minPow[v] > 0 and minPow[v] < math.huge then
            parts[#parts + 1] = S.pow(E.sym(v), E.num(minPow[v]))
        end
    end
    local common = S.mul(parts)
    if E.isOne(common) then return E.ONE, u end
    return common, expand(S.mul({ u, S.pow(common, E.MINUS_ONE) }))
end

-- Raw product from content and polynomial factors.
local function buildProduct(parts)
    local out = {}
    for _, p in ipairs(parts) do
        if not (p.k == "num" and p.v:isOne()) then out[#out + 1] = p end
    end
    if #out == 0 then return E.ONE end
    if #out == 1 then return out[1] end
    return E.mul(out)
end

-- Factor a polynomial expression (already expanded). Returns a list of raw
-- factors (content first) whose product is u.
local function factorPolynomial(u)
    local vars = E.variables(u)
    if #vars == 0 then return { u } end
    local common, rest = commonFactor(u, vars)
    local out = {}
    -- split the common factor into number and powers
    local cf = common.k == "mul" and common.args or { common }
    for _, f in ipairs(cf) do
        if not E.isOne(f) then out[#out + 1] = f end
    end
    if rest.k ~= "add" then
        if not E.isOne(rest) then out[#out + 1] = rest end
        return out
    end
    if #vars == 1 then
        local x = E.sym(vars[1])
        local p = Poly.fromExpanded(rest, x)
        if p and #p > 2 then
            local content, factors = Poly.factor(p)
            if not content:isOne() then table.insert(out, 1, E.num(content)) end
            for _, fm in ipairs(factors) do
                local fe = Poly.toExpr(fm[1], x)
                out[#out + 1] = fm[2] == 1 and fe or E.pow(fe, E.num(fm[2]))
            end
            return out
        end
        out[#out + 1] = rest
        return out
    end
    -- homogeneous in two variables: factor f(x, 1) and homogenise
    if #vars == 2 then
        local x, y = E.sym(vars[1]), E.sym(vars[2])
        local total = nil
        local homogeneous = true
        for _, t in ipairs(rest.args) do
            local _, r = S.splitCoef(t)
            local d = 0
            local fs = r.k == "mul" and r.args or { r }
            for _, f in ipairs(fs) do
                local b, ex = E.base(f), E.exponent(f)
                if b.k == "sym" and ex.k == "num" and ex.v:isInteger() then
                    d = d + ex.v:toNumber()
                else
                    homogeneous = false
                end
            end
            if total == nil then total = d elseif total ~= d then homogeneous = false end
        end
        if homogeneous and total and total >= 2 then
            local p = Poly.fromExpanded(expand(E.subst(rest, y, E.ONE)), x)
            if p and #p > 1 then
                local content, factors = Poly.factor(p)
                local usedDeg = 0
                local res = {}
                if not content:isOne() then res[1] = E.num(content) end
                for _, fm in ipairs(factors) do
                    local f = fm[1]
                    local dg = #f - 1
                    -- homogenise: sum c_i x^i y^(dg - i)
                    local ts = {}
                    for i, c in ipairs(f) do
                        if not c:isZero() then
                            ts[#ts + 1] = S.mul({ E.num(c), S.pow(x, E.num(i - 1)), S.pow(y, E.num(dg - i + 1)) })
                        end
                    end
                    local fe = S.add(ts)
                    usedDeg = usedDeg + dg * fm[2]
                    res[#res + 1] = fm[2] == 1 and fe or E.pow(fe, E.num(fm[2]))
                end
                if usedDeg < total then
                    res[#res + 1] = S.pow(y, E.num(total - usedDeg))
                end
                -- confirm by expanding back
                local check = expand(S.simplify(E.mul(res)))
                if E.equal(check, rest) then
                    for _, f in ipairs(res) do out[#out + 1] = f end
                    return out
                end
            end
        end
    end
    out[#out + 1] = rest
    return out
end

-- Factor an expression: integers into primes, polynomials over Q, and
-- rational expressions as factored numerator over factored denominator.
-- Returns a raw (display) tree whose value equals e.
function A.factor(e)
    if e.k == "num" then
        if e.v:isInteger() then return factorInteger(e.v.n) end
        local n, d = factorInteger(e.v.n), factorInteger(e.v.d)
        return E.mul({ n, E.pow(d, E.MINUS_ONE) })
    end
    if e.k == "eq" then
        return E.eq(A.factor(e.args[1]), A.factor(e.args[2]))
    end
    if e.k == "list" then
        local items = {}
        for i, a in ipairs(e.args) do items[i] = A.factor(a) end
        return E.list(items)
    end
    local numer, denom = A.fraction(e)
    local nf = factorPolynomial(expand(numer))
    local df = E.isOne(denom) and {} or factorPolynomial(expand(denom))
    -- cancel common factors between numerator and denominator
    local function splitPow(f)
        if f.k == "pow" and f.args[2].k == "num" and f.args[2].v:isInteger() then
            return f.args[1], f.args[2].v:toNumber()
        end
        return f, 1
    end
    local dmap = {}
    for i, f in ipairs(df) do
        local b, m = splitPow(f)
        if b.k ~= "num" then dmap[key(b)] = { i = i, m = m, base = b } end
    end
    local numCoef, denCoef = Q.ONE, Q.ONE
    local nOut, dOut = {}, {}
    local dRemaining = {}
    for i, f in ipairs(df) do
        local b, m = splitPow(f)
        dRemaining[i] = { b, m }
    end
    for _, f in ipairs(nf) do
        local b, m = splitPow(f)
        if b.k == "num" then
            numCoef = numCoef * Q.pow(b.v, m)
        else
            local d = dmap[key(b)]
            if d then
                local c = math.min(m, dRemaining[d.i][2])
                dRemaining[d.i][2] = dRemaining[d.i][2] - c
                m = m - c
            end
            if m > 0 then nOut[#nOut + 1] = m == 1 and b or E.pow(b, E.num(m)) end
        end
    end
    for _, bm in ipairs(dRemaining) do
        local b, m = bm[1], bm[2]
        if b.k == "num" then
            denCoef = denCoef * Q.pow(b.v, m)
        elseif m > 0 then
            dOut[#dOut + 1] = m == 1 and b or E.pow(b, E.num(m))
        end
    end
    local coef = numCoef / denCoef
    local parts = {}
    if not coef:isOne() then parts[1] = E.num(coef) end
    for _, f in ipairs(nOut) do parts[#parts + 1] = f end
    for _, f in ipairs(dOut) do parts[#parts + 1] = E.pow(f, E.MINUS_ONE) end
    if #parts == 0 then return E.ONE end
    return buildProduct(parts)
end

-- Cancel common factors and return numerator/denominator expanded.
function A.cancel(e)
    local f = S.simplify(A.factor(e))
    local n, d = numerDenom(f)
    n, d = expand(n), expand(d)
    if E.isOne(d) then return n end
    return S.mul({ n, S.pow(d, E.MINUS_ONE) })
end

-- Trigonometric clean-up candidates: sin² ↔ 1 − cos².
local function replaceSquares(e, from, to)
    local function walk(n)
        if n.k == "pow" and n.args[1].k == "fn" and n.args[1].name == from and E.isInteger(n.args[2]) then
            local m = n.args[2].v:toNumber()
            if m >= 2 then
                local u = n.args[1].args[1]
                local repl = S.add({ E.ONE, S.neg(S.pow(S.fn(to, { u }), E.TWO)) })
                local half = math.floor(m / 2)
                local r = S.pow(repl, E.num(half))
                if m % 2 == 1 then r = S.mul({ r, n.args[1] }) end
                return r
            end
        end
        if not n.args then return n end
        local args = {}
        for i, a in ipairs(n.args) do args[i] = walk(a) end
        return S.simplify(E.withArgs(n, args))
    end
    return walk(e)
end

local function hasFn(e, name)
    if e.k == "fn" and e.name == name then return true end
    if e.args then
        for _, a in ipairs(e.args) do
            if hasFn(a, name) then return true end
        end
    end
    return false
end

-- The simplest of several equivalent forms (smallest tree).
function A.simplify(e)
    if e.k == "eq" then
        return E.eq(A.simplify(e.args[1]), A.simplify(e.args[2]))
    end
    if e.k == "list" then
        local items = {}
        for i, a in ipairs(e.args) do items[i] = A.simplify(a) end
        return E.list(items)
    end
    if e.k == "mat" or e.k == "str" then return e end
    local best, bestSize = e, E.size(e)
    local function try(f)
        local ok, r = pcall(f)
        if ok and r then
            local s = E.size(r)
            if s < bestSize then best, bestSize = r, s end
        end
    end
    try(function() return expand(e) end)
    try(function() return A.cancel(e) end)
    try(function() return A.factor(e) end)
    if hasFn(e, "sin") and hasFn(e, "cos") then
        try(function() return expand(replaceSquares(expand(e), "sin", "cos")) end)
        try(function() return expand(replaceSquares(expand(e), "cos", "sin")) end)
        try(function() return A.cancel(replaceSquares(e, "sin", "cos")) end)
        try(function() return A.cancel(replaceSquares(e, "cos", "sin")) end)
    end
    return best
end

-- Polynomial helpers used by solve/integrate -------------------------------------

-- Degree of e as a polynomial in x (nil if not a polynomial).
function A.degree(e, x)
    local c = Poly.coefficients(expand(e), x)
    if not c then return nil end
    return #c - 1
end

return A
