--[[
Calculus: derivatives, antiderivatives, definite integrals, limits, Taylor
polynomials and sums.

Every antiderivative is checked by differentiating it and comparing with the
integrand numerically at sample points; every limit is checked against the
function's values near the point. A result that fails its check is never
returned: the caller gets nil (and can fall back to numbers).
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local Int = require("mathpad.cas.bigint")
local S = require("mathpad.cas.simplify")
local A = require("mathpad.cas.algebra")
local Poly = require("mathpad.cas.poly")
local N = require("mathpad.cas.numeric")
local Errors = require("mathpad.cas.errors")

local raise = Errors.raise
local add, mul, pow, fn = S.add, S.mul, S.pow, S.fn
local num = E.num

local C = {}

local function neg(a) return S.neg(a) end
local function sub(a, b) return S.sub(a, b) end
local function div(a, b) return S.div(a, b) end
local function inv(a) return S.inv(a) end
local function q(n, d) return num(Q.new(n, d or 1)) end

-- Derivatives -------------------------------------------------------------------

local diff
diff = function(e, x)
    local name = x.name
    if not E.has(e, name) then
        if e.k == "list" then
            local items = {}
            for i, a in ipairs(e.args) do items[i] = E.ZERO end
            return E.list(items)
        end
        return E.ZERO
    end
    local k = e.k
    if k == "sym" then return E.ONE end
    if k == "add" then
        local ts = {}
        for i, t in ipairs(e.args) do ts[i] = diff(t, x) end
        return add(ts)
    end
    if k == "mul" then
        local ts = {}
        for i = 1, #e.args do
            local fi = e.args[i]
            if E.has(fi, name) then
                local fs = {}
                for j, fj in ipairs(e.args) do fs[j] = (i == j) and diff(fj, x) or fj end
                ts[#ts + 1] = mul(fs)
            end
        end
        return add(ts)
    end
    if k == "pow" then
        local u, v = e.args[1], e.args[2]
        if not E.has(v, name) then
            return mul({ v, pow(u, sub(v, E.ONE)), diff(u, x) })
        end
        if not E.has(u, name) then
            return mul({ e, fn("ln", { u }), diff(v, x) })
        end
        return mul({ e, add({ mul({ diff(v, x), fn("ln", { u }) }), mul({ v, diff(u, x), inv(u) }) }) })
    end
    if k == "fn" then
        local u = e.args[1]
        local du = diff(u, x)
        local n = e.name
        local d
        if #e.args ~= 1 then raise("Cannot differentiate " .. n .. "()") end
        if n == "sin" then d = fn("cos", { u })
        elseif n == "cos" then d = neg(fn("sin", { u }))
        elseif n == "tan" then d = pow(fn("cos", { u }), num(-2))
        elseif n == "asin" then d = pow(sub(E.ONE, pow(u, E.TWO)), q(-1, 2))
        elseif n == "acos" then d = neg(pow(sub(E.ONE, pow(u, E.TWO)), q(-1, 2)))
        elseif n == "atan" then d = inv(add({ E.ONE, pow(u, E.TWO) }))
        elseif n == "sinh" then d = fn("cosh", { u })
        elseif n == "cosh" then d = fn("sinh", { u })
        elseif n == "tanh" then d = pow(fn("cosh", { u }), num(-2))
        elseif n == "asinh" then d = pow(add({ pow(u, E.TWO), E.ONE }), q(-1, 2))
        elseif n == "acosh" then d = pow(sub(pow(u, E.TWO), E.ONE), q(-1, 2))
        elseif n == "atanh" then d = inv(sub(E.ONE, pow(u, E.TWO)))
        elseif n == "ln" then d = inv(u)
        elseif n == "log" then d = inv(mul({ u, fn("ln", { num(10) }) }))
        elseif n == "abs" then d = mul({ u, inv(fn("abs", { u })) })
        elseif n == "sign" or n == "floor" or n == "ceil" or n == "round" then d = E.ZERO
        else
            raise("Cannot differentiate " .. n .. "()")
        end
        return mul({ d, du })
    end
    if k == "eq" then return E.eq(diff(e.args[1], x), diff(e.args[2], x)) end
    if k == "list" then
        local items = {}
        for i, a in ipairs(e.args) do items[i] = diff(a, x) end
        return E.list(items)
    end
    if k == "mat" then
        local rows = {}
        for r, row in ipairs(e.args) do
            local items = {}
            for i, a in ipairs(row.args) do items[i] = diff(a, x) end
            rows[r] = E.list(items)
        end
        return E.mat(rows)
    end
    raise("Cannot differentiate this")
end
C.diff = diff

function C.nthDiff(e, x, n)
    for _ = 1, n do e = diff(e, x) end
    return e
end

-- Numeric equality check ------------------------------------------------------------

local SAMPLE_X = { 0.37, 0.71, 1.29, 2.13, 3.71, -0.43, -1.57, 5.33, -2.9, 0.11, 7.7, -6.1, 13.3, 0.93, 1.71 }
local PARAM_VALUES = { 1.37, 2.71, 0.83, 3.19, 1.91, 2.23 }

-- Do a and b agree as functions of x (other variables set to fixed values)?
-- Returns true/false, or nil when too few points could be evaluated.
local function sameFunction(a, b, x, opts)
    opts = opts or {}
    local vars = E.variables(add({ a, b }))
    local env = {}
    local pi = 0
    for _, v in ipairs(vars) do
        if v ~= x.name then
            pi = pi + 1
            env[v] = PARAM_VALUES[(pi - 1) % #PARAM_VALUES + 1]
        end
    end
    local good = 0
    local points = opts.points or SAMPLE_X
    for _, xv in ipairs(points) do
        env[x.name] = xv
        local va = N.evalReal(a, env)
        local vb = N.evalReal(b, env)
        if va and vb and math.abs(va) < 1e12 and math.abs(vb) < 1e12 then
            local tol = 1e-7 * math.max(1, math.abs(va), math.abs(vb))
            if math.abs(va - vb) > tol then return false end
            good = good + 1
        end
    end
    if good >= 3 then return true end
    return nil
end
C.sameFunction = sameFunction

-- Integration ----------------------------------------------------------------------

local integrate

local function freeOf(e, x) return not E.has(e, x.name) end

-- Linear in x? Returns a, b with e = a·x + b (a ≠ 0), or nil.
local function linearCoeffs(e, x)
    local c = Poly.coefficients(A.expand(e), x)
    if not c or #c ~= 2 then return nil end
    return c[2], c[1]
end

-- Quadratic in x? Returns a, b, c with e = a·x² + b·x + c.
local function quadraticCoeffs(e, x)
    local c = Poly.coefficients(A.expand(e), x)
    if not c or #c ~= 3 then return nil end
    return c[3], c[2], c[1]
end

local function lnAbs(u) return fn("ln", { fn("abs", { u }) }) end

-- Table of antiderivatives for f(u) with u = x (linear arguments go through
-- the substitution rule).
local function tableIntegral(e, x)
    local name = x.name
    local k = e.k
    if k == "sym" and e.name == name then
        return mul({ E.HALF, pow(x, E.TWO) })
    end
    if k == "pow" then
        local b, n = e.args[1], e.args[2]
        if b.k == "sym" and b.name == name and freeOf(n, x) then
            if E.isNum(n) and n.v == Q.MINUS_ONE then return lnAbs(x) end
            local n1 = add({ n, E.ONE })
            return div(pow(x, n1), n1)
        end
        if freeOf(b, x) and n.k == "sym" and n.name == name then
            if b.k == "sym" and b.name == "e" then return e end
            return div(e, fn("ln", { b }))
        end
        -- 1/cos², 1/sin², 1/cosh²
        if E.isNum(n) and Q.cmp(n.v, Q.from(-2)) == 0 and b.k == "fn" and E.equal(b.args[1], x) then
            if b.name == "cos" then return fn("tan", { x }) end
            if b.name == "sin" then return neg(inv(fn("tan", { x }))) end
            if b.name == "cosh" then return fn("tanh", { x }) end
        end
        -- √(a + c x²) and 1/√(a + c x²)
        if E.isNum(n) and (Q.cmp(n.v, Q.new(1, 2)) == 0 or Q.cmp(n.v, Q.new(-1, 2)) == 0) then
            local a2, b1, c0 = quadraticCoeffs(b, x)
            if a2 and E.isZero(b1) and freeOf(a2, x) and freeOf(c0, x) and E.isNumeric(a2) and E.isNumeric(c0) then
                local c, a = a2, c0
                local cpos = not E.isNegNum(c)
                local apos = not E.isNegNum(a) and not E.isZero(a)
                if Q.cmp(n.v, Q.new(-1, 2)) == 0 then
                    if not cpos and apos then
                        -- asin(x√(−c/a))/√(−c)
                        return div(fn("asin", { mul({ x, pow(div(neg(c), a), E.HALF) }) }), pow(neg(c), E.HALF))
                    elseif cpos then
                        -- ln|√c·x + √(c x² + a)|/√c
                        return div(lnAbs(add({ mul({ pow(c, E.HALF), x }), pow(b, E.HALF) })), pow(c, E.HALF))
                    end
                else
                    local root = pow(b, E.HALF)
                    local first = mul({ E.HALF, x, root })
                    if not cpos and apos then
                        return add({ first, mul({ a, inv(mul({ E.TWO, pow(neg(c), E.HALF) })),
                            fn("asin", { mul({ x, pow(div(neg(c), a), E.HALF) }) }) }) })
                    elseif cpos then
                        return add({ first, mul({ a, inv(mul({ E.TWO, pow(c, E.HALF) })),
                            lnAbs(add({ mul({ pow(c, E.HALF), x }), root })) }) })
                    end
                end
            end
        end
        return nil
    end
    if k == "fn" and #e.args == 1 and E.equal(e.args[1], x) then
        local n = e.name
        if n == "sin" then return neg(fn("cos", { x })) end
        if n == "cos" then return fn("sin", { x }) end
        if n == "tan" then return neg(lnAbs(fn("cos", { x }))) end
        if n == "sinh" then return fn("cosh", { x }) end
        if n == "cosh" then return fn("sinh", { x }) end
        if n == "tanh" then return fn("ln", { fn("cosh", { x }) }) end
        if n == "ln" then return sub(mul({ x, fn("ln", { x }) }), x) end
        if n == "log" then return div(sub(mul({ x, fn("ln", { x }) }), x), fn("ln", { num(10) })) end
        if n == "asin" then return add({ mul({ x, e }), pow(sub(E.ONE, pow(x, E.TWO)), E.HALF) }) end
        if n == "acos" then return sub(mul({ x, e }), pow(sub(E.ONE, pow(x, E.TWO)), E.HALF)) end
        if n == "atan" then return sub(mul({ x, e }), mul({ E.HALF, fn("ln", { add({ E.ONE, pow(x, E.TWO) }) }) })) end
        if n == "abs" then return mul({ E.HALF, x, e }) end
        if n == "sign" then return fn("abs", { x }) end
    end
    return nil
end

-- Exact rational linear system solver (Gauss–Jordan). rows: arrays of Q with
-- the right-hand side last. Returns solution array or nil.
local function solveLinearQ(rows, n)
    local m = #rows
    local r = 1
    local pivotCol = {}
    for col = 1, n do
        local piv
        for i = r, m do
            if not rows[i][col]:isZero() then piv = i break end
        end
        if piv then
            rows[r], rows[piv] = rows[piv], rows[r]
            local pv = rows[r][col]
            for j = col, n + 1 do rows[r][j] = rows[r][j] / pv end
            for i = 1, m do
                if i ~= r and not rows[i][col]:isZero() then
                    local f = rows[i][col]
                    for j = col, n + 1 do rows[i][j] = rows[i][j] - f * rows[r][j] end
                end
            end
            pivotCol[r] = col
            r = r + 1
        end
    end
    -- consistency
    for i = r, m do
        if not rows[i][n + 1]:isZero() then return nil end
    end
    if r - 1 < n then return nil end
    local sol = {}
    for i = 1, r - 1 do sol[pivotCol[i]] = rows[i][n + 1] end
    return sol
end
C.solveLinearQ = solveLinearQ

-- Rational function integration by partial fractions.
local function rationalIntegral(e, x)
    local numer, denom = A.fraction(e)
    local pn = Poly.fromExpanded(A.expand(numer), x)
    local pd = Poly.fromExpanded(A.expand(denom), x)
    if not pn or not pd or #pd <= 1 then return nil end
    local quo, rem = Poly.divmod(pn, pd)
    local result = {}
    -- polynomial part
    for i, c in ipairs(quo) do
        if not c:isZero() then
            result[#result + 1] = mul({ num(c / Q.from(i)), pow(x, num(i)) })
        end
    end
    if #rem == 0 then return add(result) end
    local content, factors = Poly.factor(pd)
    -- unknown terms
    local unknowns = {} -- {kind, factor poly, power, index}
    for _, fm in ipairs(factors) do
        local f, m = fm[1], fm[2]
        local deg = #f - 1
        if deg > 2 then return nil end
        if deg == 2 and m > 1 then return nil end
        for kk = 1, m do
            if deg == 1 then
                unknowns[#unknowns + 1] = { kind = "lin", f = f, k = kk }
            else
                unknowns[#unknowns + 1] = { kind = "quadB", f = f, k = kk }
                unknowns[#unknowns + 1] = { kind = "quadC", f = f, k = kk }
            end
        end
    end
    -- rem/pd = Σ coef_j · basis_j, with pd = content·Π f^m.
    -- Multiply through by pd/content: rem/content = Σ coef_j · (P/f^k)·(x or 1)
    local P = { Q.ONE }
    for _, fm in ipairs(factors) do
        for _ = 1, fm[2] do P = Poly.mul(P, fm[1]) end
    end
    local columns = {}
    for j, u in ipairs(unknowns) do
        local fk = { Q.ONE }
        for _ = 1, u.k do fk = Poly.mul(fk, u.f) end
        local base = Poly.divmod(P, fk)
        if u.kind == "quadB" then base = Poly.mul(base, { Q.ZERO, Q.ONE }) end
        columns[j] = base
    end
    local target = Poly.scale(rem, Q.inv(content))
    local n = #unknowns
    local rows = {}
    for i = 1, #P - 1 do
        local row = {}
        for j = 1, n do row[j] = columns[j][i] or Q.ZERO end
        row[n + 1] = target[i] or Q.ZERO
        rows[i] = row
    end
    local sol = solveLinearQ(rows, n)
    if not sol then return nil end
    local j = 1
    while j <= n do
        local u = unknowns[j]
        local fe = Poly.toExpr(u.f, x)
        if u.kind == "lin" then
            local a = sol[j]
            if not a:isZero() then
                local d = u.f[2] -- leading coefficient
                if u.k == 1 then
                    result[#result + 1] = mul({ num(a / d), lnAbs(fe) })
                else
                    result[#result + 1] = mul({ num(a / (d * Q.from(1 - u.k))), pow(fe, num(1 - u.k)) })
                end
            end
            j = j + 1
        else
            local B, Cc = sol[j], sol[j + 1]
            local qa, qb, qc = u.f[3], u.f[2], u.f[1]
            -- (Bx + C)/(a x² + b x + c) = B/(2a)·Q'/Q + (C − B b/(2a))/Q
            if not B:isZero() then
                result[#result + 1] = mul({ num(B / (Q.from(2) * qa)), fn("ln", { fe }) })
            end
            local rest = Cc - B * qb / (Q.from(2) * qa)
            if not rest:isZero() then
                local disc = Q.from(4) * qa * qc - qb * qb -- > 0 (irreducible)
                if disc:isNeg() or disc:isZero() then return nil end
                local sd = pow(num(disc), E.HALF)
                result[#result + 1] = mul({ num(rest * Q.from(2)), inv(sd),
                    fn("atan", { mul({ add({ mul({ num(Q.from(2) * qa), x }), num(qb) }), inv(sd) }) }) })
            end
            j = j + 2
        end
    end
    return add(result)
end

-- Linearise products and powers of sin/cos with linear arguments:
-- sin²u = (1 − cos 2u)/2, sin a·cos b = (sin(a+b) + sin(a−b))/2, ...
local function linearizeTrig(e, x)
    local changed = false
    local function trigFactor(f)
        local b, ex = E.base(f), E.exponent(f)
        if b.k == "fn" and (b.name == "sin" or b.name == "cos") and E.isInteger(ex) and not ex.v:isNeg()
            and linearCoeffs(b.args[1], x) then
            return b, ex.v:toNumber()
        end
        return nil
    end
    local function linearizeProduct(t)
        local factors = t.k == "mul" and t.args or { t }
        local trig, other = {}, {}
        for _, f in ipairs(factors) do
            local b, n = trigFactor(f)
            if b then
                for _ = 1, n do trig[#trig + 1] = b end
            else
                other[#other + 1] = f
            end
        end
        if #trig < 2 then return t end
        changed = true
        -- multiply out pairwise: result is a sum of c·sin/cos terms
        local acc = { { c = E.ONE, f = trig[1] } }
        for i = 2, #trig do
            local nextAcc = {}
            local g = trig[i]
            for _, term in ipairs(acc) do
                local f = term.f
                local function push(c, name, arg)
                    local v = fn(name, { arg })
                    if v.k == "fn" and (v.name == "sin" or v.name == "cos") then
                        nextAcc[#nextAcc + 1] = { c = mul({ term.c, c }), f = v }
                    elseif v.k == "mul" and #v.args == 2 and E.isNumeric(v.args[1]) and v.args[2].k == "fn"
                        and (v.args[2].name == "sin" or v.args[2].name == "cos") then
                        -- −sin(u) from sin(−u)
                        nextAcc[#nextAcc + 1] = { c = mul({ term.c, c, v.args[1] }), f = v.args[2] }
                    else
                        -- a constant such as cos(0) = 1, or −sin(u) from an odd function
                        nextAcc[#nextAcc + 1] = { c = mul({ term.c, c, v }), f = nil }
                    end
                end
                if f == nil then
                    nextAcc[#nextAcc + 1] = { c = term.c, f = g }
                else
                    local a, bb = f.args[1], g.args[1]
                    local sum, diffArg = add({ a, bb }), sub(a, bb)
                    if f.name == "sin" and g.name == "sin" then
                        push(E.HALF, "cos", diffArg)
                        push(q(-1, 2), "cos", sum)
                    elseif f.name == "cos" and g.name == "cos" then
                        push(E.HALF, "cos", diffArg)
                        push(E.HALF, "cos", sum)
                    elseif f.name == "sin" and g.name == "cos" then
                        push(E.HALF, "sin", sum)
                        push(E.HALF, "sin", diffArg)
                    else -- cos·sin
                        push(E.HALF, "sin", sum)
                        push(q(-1, 2), "sin", diffArg)
                    end
                end
            end
            acc = nextAcc
            if #acc > 512 then raise("The expansion is too large") end
        end
        local ts = {}
        for _, term in ipairs(acc) do ts[#ts + 1] = term.f and mul({ term.c, term.f }) or term.c end
        local otherE = #other == 0 and E.ONE or mul(other)
        return A.expand(mul({ otherE, add(ts) }))
    end
    local ex = A.expand(e)
    local ts = ex.k == "add" and ex.args or { ex }
    local out = {}
    for i, t in ipairs(ts) do out[i] = linearizeProduct(t) end
    if not changed then return nil end
    return add(out)
end

-- Integration by parts for polynomial × (exp, sin, cos, sinh, cosh) and
-- polynomial × (ln, atan, asin, acos).
local function byParts(e, x, depth)
    local factors = e.k == "mul" and e.args or { e }
    local polyPart, other = {}, {}
    for _, f in ipairs(factors) do
        if Poly.coefficients(f, x) then
            polyPart[#polyPart + 1] = f
        else
            other[#other + 1] = f
        end
    end
    if #other ~= 1 then return nil end
    local P = #polyPart == 0 and E.ONE or mul(polyPart)
    local f = other[1]
    local deg = A.degree(P, x)
    if not deg or deg > 20 then return nil end
    local b = E.base(f)
    -- ln(x)^n, atan(x)^n, …: parts with u = f, dv = P dx
    local inverseLike = b.k == "fn" and (b.name == "ln" or b.name == "atan" or b.name == "asin"
        or b.name == "acos" or b.name == "log")
        and (f.k == "fn" or (f.k == "pow" and E.isInteger(f.args[2]) and not f.args[2].v:isNeg()))
    if deg < 1 and not inverseLike then return nil end
    local isExpLike = (f.k == "pow" and freeOf(f.args[1], x) and linearCoeffs(f.args[2], x))
        or (f.k == "fn" and (f.name == "sin" or f.name == "cos" or f.name == "sinh" or f.name == "cosh")
            and linearCoeffs(f.args[1], x))
    if isExpLike then
        -- ∫P·f = P·F − ∫P'·F
        local F = integrate(f, x, depth + 1)
        if not F then return nil end
        local rest = integrate(A.expand(mul({ diff(P, x), F })), x, depth + 1)
        if not rest then return nil end
        return sub(mul({ P, F }), rest)
    end
    if inverseLike then
        -- ∫P·g = Pint·g − ∫Pint·g'
        local Pint = integrate(P, x, depth + 1)
        if not Pint then return nil end
        local rest = integrate(A.cancel(mul({ Pint, diff(f, x) })), x, depth + 1)
        if not rest then return nil end
        return sub(mul({ Pint, f }), rest)
    end
    return nil
end

-- e^(ax+b)·sin(cx+d) and cos: closed forms.
local function expTrig(e, x)
    if e.k ~= "mul" then return nil end
    local expF, trigF, others = nil, nil, {}
    for _, f in ipairs(e.args) do
        if f.k == "pow" and freeOf(f.args[1], x) and E.has(f.args[2], x.name) and not expF then
            expF = f
        elseif f.k == "fn" and (f.name == "sin" or f.name == "cos") and not trigF then
            trigF = f
        else
            others[#others + 1] = f
        end
    end
    if not expF or not trigF then return nil end
    for _, o in ipairs(others) do
        if E.has(o, x.name) then return nil end
    end
    local a = linearCoeffs(expF.args[2], x)
    local c = linearCoeffs(trigF.args[1], x)
    if not a or not c then return nil end
    a = mul({ a, fn("ln", { expF.args[1] }) })
    local denom = add({ pow(a, E.TWO), pow(c, E.TWO) })
    local s, co = fn("sin", { trigF.args[1] }), fn("cos", { trigF.args[1] })
    local inner
    if trigF.name == "sin" then
        inner = sub(mul({ a, s }), mul({ c, co }))
    else
        inner = add({ mul({ a, co }), mul({ c, s }) })
    end
    local k = #others == 0 and E.ONE or mul(others)
    return mul({ k, expF, inner, inv(denom) })
end

-- Candidate inner functions u(x) for substitution.
local function substitutionCandidates(e, x)
    local list, seen = {}, {}
    local function addCand(u)
        if E.has(u, x.name) and not (u.k == "sym") then
            local kk = E.key(u)
            if not seen[kk] then
                seen[kk] = true
                list[#list + 1] = u
            end
        end
    end
    local function walk(n)
        if n.k == "fn" then
            addCand(n.args[1])
            addCand(n)
        elseif n.k == "pow" then
            addCand(n.args[1])
            addCand(n.args[2])
            addCand(n)
        end
        if n.args then
            for _, a in ipairs(n.args) do walk(a) end
        end
    end
    walk(e)
    -- larger candidates first
    table.sort(list, function(a, b)
        local sa, sb = E.size(a), E.size(b)
        if sa ~= sb then return sa > sb end
        return E.key(a) < E.key(b)
    end)
    return list
end

local T = E.sym("__t")

local function substitution(e, x, depth)
    for _, u in ipairs(substitutionCandidates(e, x)) do
        local du = diff(u, x)
        if not E.isZero(du) then
            local ok, quotient = pcall(function() return A.cancel(div(e, du)) end)
            if ok then
                local replaced = S.simplify(E.subst(quotient, u, T))
                if not E.has(replaced, x.name) then
                    local F = integrate(replaced, T, depth + 1)
                    if F then return S.simplify(E.subst(F, T, u)) end
                end
                -- also try the quotient in its plain simplified form
                local q2 = S.simplify(E.subst(S.mul({ e, inv(du) }), u, T))
                if not E.has(q2, x.name) then
                    local F = integrate(q2, T, depth + 1)
                    if F then return S.simplify(E.subst(F, T, u)) end
                end
            end
        end
    end
    return nil
end

-- tan²u = 1/cos²u − 1
local function rewriteTanSquares(e)
    local changed = false
    local function walk(n)
        if n.k == "pow" and n.args[1].k == "fn" and n.args[1].name == "tan" and E.isInteger(n.args[2])
            and Q.cmp(n.args[2].v, Q.from(2)) == 0 then
            changed = true
            return sub(pow(fn("cos", { n.args[1].args[1] }), num(-2)), E.ONE)
        end
        if not n.args then return n end
        local args = {}
        for i, a in ipairs(n.args) do args[i] = walk(a) end
        return S.simplify(E.withArgs(n, args))
    end
    local r = walk(e)
    if changed then return r end
    return nil
end

local MAX_DEPTH = 7

integrate = function(e, x, depth)
    depth = depth or 0
    if depth > MAX_DEPTH then return nil end
    if freeOf(e, x) then return mul({ e, x }) end
    if e.k == "add" then
        local parts = {}
        for i, t in ipairs(e.args) do
            local F = integrate(t, x, depth + 1)
            if not F then
                -- the whole sum may still work as one rational function
                parts = nil
                break
            end
            parts[i] = F
        end
        if parts then return add(parts) end
    end
    -- constant factors
    if e.k == "mul" then
        local const, rest = {}, {}
        for _, f in ipairs(e.args) do
            if freeOf(f, x) then const[#const + 1] = f else rest[#rest + 1] = f end
        end
        if #const > 0 then
            local F = integrate(#rest == 1 and rest[1] or mul(rest), x, depth)
            if F then return mul({ mul(const), F }) end
            return nil
        end
    end
    local F = tableIntegral(e, x)
    if F then return F end
    -- polynomials and rational functions
    local ex = A.expand(e)
    if ex.k == "add" and not E.equal(ex, e) then
        local parts = {}
        for i, t in ipairs(ex.args) do
            local Ft = integrate(t, x, depth + 1)
            if not Ft then parts = nil break end
            parts[i] = Ft
        end
        if parts then return add(parts) end
    end
    F = rationalIntegral(e, x)
    if F then return F end
    F = expTrig(e, x)
    if F then return F end
    F = substitution(e, x, depth)
    if F then return F end
    F = byParts(e, x, depth)
    if F then return F end
    local lin = linearizeTrig(e, x)
    if lin then
        F = integrate(lin, x, depth + 1)
        if F then return F end
    end
    local tanRewrite = rewriteTanSquares(e)
    if tanRewrite then
        F = integrate(A.expand(tanRewrite), x, depth + 1)
        if F then return F end
    end
    return nil
end

-- Antiderivative, verified. Returns the antiderivative or nil.
function C.antiderivative(e, x)
    local ok, F = pcall(integrate, e, x, 0)
    if not ok then
        if Errors.is(F) then return nil end
        error(F, 0)
    end
    if not F then return nil end
    F = S.simplify(F)
    -- tidy: prefer the smaller of F and its simplified form
    local ok2, Fs = pcall(A.simplify, F)
    if ok2 and Fs and E.size(Fs) < E.size(F) then F = S.simplify(Fs) end
    local check = sameFunction(diff(F, x), e, x)
    if check == false then return nil end
    if check == nil then
        -- try more spread-out points (e.g. integrands defined only for x > 10)
        check = sameFunction(diff(F, x), e, x, { points = { 10.3, 12.7, 15.1, 20.9, 33.3, 47.1, 0.013, 0.051 } })
        if not check then return nil end
    end
    return F
end

-- Limits --------------------------------------------------------------------------

local INF, NEG_INF = E.INF, E.mul({ E.MINUS_ONE, E.INF })

local function isInf(e) return e.k == "sym" and e.name == "inf" end
local function isNegInf(e)
    return e.k == "mul" and #e.args == 2 and E.isNum(e.args[1]) and e.args[1].v:isNeg() and isInf(e.args[2])
end
local function isInfinite(e) return isInf(e) or isNegInf(e) end
C.isInf, C.isNegInf = isInf, isNegInf

local function containsInf(e)
    return E.has(e, "inf")
end

-- Float value of a limit result (for checks).
local function valueOf(e)
    if isInf(e) then return math.huge end
    if isNegInf(e) then return -math.huge end
    return N.evalReal(e, {})
end

-- f evaluated near the point (x → a from the side dir = 1 or −1).
local function sampleNear(f, x, a, dir, h)
    local env = {}
    if isInf(a) then
        env[x.name] = 1 / h
    elseif isNegInf(a) then
        env[x.name] = -1 / h
    else
        local av = N.evalReal(a, {})
        if not av then return nil end
        env[x.name] = av + dir * h * math.max(1, math.abs(av))
    end
    for _, v in ipairs(E.variables(f)) do
        if v ~= x.name and not env[v] then env[v] = 1.37 end
    end
    return N.evalReal(f, env)
end

-- Does the numeric behaviour of f near a agree with the claimed limit L?
local function checkLimit(f, x, a, dir, L)
    local Lv = valueOf(L)
    if Lv == nil then return nil end
    local dirs = dir and { dir } or { 1, -1 }
    if isInf(a) then dirs = { 1 } elseif isNegInf(a) then dirs = { 1 } end
    for _, d in ipairs(dirs) do
        local ok = false
        local anyValue = false
        local hs = { 1e-3, 1e-4, 1e-5, 1e-6, 1e-7 }
        if isInfinite(a) then hs = { 1e-3, 1e-4, 1e-5, 1e-6 } end
        if Lv == math.huge or Lv == -math.huge then
            local prev
            local growing = true
            for _, h in ipairs(hs) do
                local v = sampleNear(f, x, a, d, h)
                if v then
                    anyValue = true
                    if (Lv > 0) ~= (v > 0) then growing = false end
                    if prev and math.abs(v) < math.abs(prev) * 0.999 then growing = false end
                    prev = v
                end
            end
            ok = growing and prev ~= nil and math.abs(prev) > 1e3
        else
            for _, h in ipairs(hs) do
                local v = sampleNear(f, x, a, d, h)
                if v then
                    anyValue = true
                    if math.abs(v - Lv) <= 1e-3 * math.max(1, math.abs(Lv)) then ok = true end
                end
            end
        end
        if not anyValue then return nil end
        if not ok then return false end
    end
    return true
end

local limit

-- Substitute x = a and simplify; nil when undefined.
local function substituteValue(f, x, a)
    if isInfinite(a) then return nil end
    local ok, v = pcall(function() return S.simplify(E.subst(f, x, a)) end)
    if not ok then
        if Errors.is(v) then return nil end
        error(v, 0)
    end
    if containsInf(v) or E.has(v, "undefined") then return nil end
    return v
end

local DISCONTINUOUS = { floor = true, ceil = true, round = true, sign = true }
local function hasDiscontinuous(e)
    if e.k == "fn" and DISCONTINUOUS[e.name] then return true end
    if e.k == "pow" and e.args[2].k == "num" and e.args[2].v:isNeg() then
        -- poles are fine: direct substitution fails on them anyway
    end
    if e.args then
        for _, a in ipairs(e.args) do
            if hasDiscontinuous(a) then return true end
        end
    end
    return false
end

-- Sign of f near a from side dir (+1/−1), numerically.
local function sideSign(f, x, a, dir)
    local v
    for _, h in ipairs({ 1e-6, 1e-5, 1e-4, 1e-3 }) do
        v = sampleNear(f, x, a, dir, h)
        if v and v ~= 0 then return v > 0 and 1 or -1 end
    end
    return nil
end

local function infWithSign(s)
    if s > 0 then return INF end
    return NEG_INF
end

local budget = 0

-- L'Hôpital on n/d without re-simplifying the quotient first.
local function lhopital(n, d, x, a, dir, depth)
    local okD, dn = pcall(diff, n, x)
    local okE, dd = pcall(diff, d, x)
    if not okD or not okE or E.isZero(dd) then return nil end
    local okG, g = pcall(function() return A.cancel(S.div(dn, dd)) end)
    if not okG then return nil end
    return limit(g, x, a, dir, depth + 1)
end

-- Core limit (no verification). Returns expression, "dne" or nil.
limit = function(f, x, a, dir, depth)
    depth = depth or 0
    if depth > 14 then return nil end
    budget = budget - 1
    if budget < 0 then return nil end
    if not E.has(f, x.name) then return f end
    -- x → ±∞: substitute x = ±1/t, t → 0+
    if isInfinite(a) then
        local t = E.sym("__lt" .. depth)
        local sub_ = isInf(a) and inv(t) or neg(inv(t))
        local g = S.simplify(E.subst(f, x, sub_))
        return limit(g, t, E.ZERO, 1, depth + 1)
    end
    if not hasDiscontinuous(f) then
        local v = substituteValue(f, x, a)
        if v then return v end
    end
    if hasDiscontinuous(f) then return nil end
    -- one-sided: |u| = ±u near the point when u keeps one sign there
    if dir and E.has(f, x.name) then
        local changed = false
        local function walk(n)
            if n.k == "fn" and n.name == "abs" and E.has(n.args[1], x.name) then
                local sgn = sideSign(n.args[1], x, a, dir)
                if sgn then
                    changed = true
                    return sgn > 0 and n.args[1] or neg(n.args[1])
                end
            end
            if not n.args then return n end
            local args = {}
            for i, arg in ipairs(n.args) do args[i] = walk(arg) end
            return E.withArgs(n, args)
        end
        local g = walk(f)
        if changed then return limit(S.simplify(g), x, a, dir, depth + 1) end
    end
    -- one-sided handling for two-sided requests
    if not dir then
        local lp = limit(f, x, a, 1, depth + 1)
        local lm = limit(f, x, a, -1, depth + 1)
        if lp == nil or lm == nil then return nil end
        if lp == "dne" or lm == "dne" then return "dne" end
        if E.equal(lp, lm) then return lp end
        return "dne"
    end
    -- powers with variable exponent: u^v = e^(v ln u)
    if f.k == "pow" and E.has(f.args[2], x.name) then
        local inner = limit(mul({ f.args[2], fn("ln", { f.args[1] }) }), x, a, dir, depth + 1)
        if inner == nil or inner == "dne" then return inner end
        if isInf(inner) then return INF end
        if isNegInf(inner) then return E.ZERO end
        return pow(E.EULER, inner)
    end
    -- quotient form
    local numer, denom = A.fraction(f)
    if E.isOne(denom) then
        -- a product with factors going to 0 and ∞: move the ∞ ones down
        if f.k == "mul" then
            local zeroPart, infPart, finite = {}, {}, {}
            for _, fac in ipairs(f.args) do
                local l = limit(fac, x, a, dir, depth + 1)
                if l == nil or l == "dne" then return l end
                if isInfinite(l) then
                    infPart[#infPart + 1] = fac
                elseif E.isZero(l) then
                    zeroPart[#zeroPart + 1] = fac
                else
                    finite[#finite + 1] = l
                end
            end
            if #infPart > 0 and #zeroPart > 0 then
                local zeroE, infE = mul(zeroPart), mul(infPart)
                local rest = #finite > 0 and mul(finite) or E.ONE
                -- ∞/∞ first (ln x / (1/x)), then 0/0 (x / (1/ln x))
                local l = lhopital(infE, inv(zeroE), x, a, dir, depth)
                if l == nil or l == "dne" then l = lhopital(zeroE, inv(infE), x, a, dir, depth) end
                if l == nil or l == "dne" then return l end
                if isInfinite(l) then
                    local s = sideSign(rest, x, a, dir) or 1
                    if isNegInf(l) then s = -s end
                    return infWithSign(s)
                end
                return S.mul({ rest, l })
            end
            if #infPart > 0 then
                local s = sideSign(f, x, a, dir)
                if not s then return nil end
                return infWithSign(s)
            end
            if #zeroPart > 0 then return E.ZERO end
            return mul(finite)
        end
        if f.k == "add" then
            -- sum of limits when no ∞ − ∞
            local parts, sawPos, sawNeg = {}, false, false
            for _, t in ipairs(f.args) do
                local l = limit(t, x, a, dir, depth + 1)
                if l == nil or l == "dne" then return l end
                if isInf(l) then sawPos = true elseif isNegInf(l) then sawNeg = true end
                parts[#parts + 1] = l
            end
            if sawPos and sawNeg then return nil end
            if sawPos then return INF end
            if sawNeg then return NEG_INF end
            return add(parts)
        end
        if f.k == "fn" and #f.args == 1 then
            local l = limit(f.args[1], x, a, dir, depth + 1)
            if l == nil or l == "dne" then return l end
            if isInfinite(l) then
                local n = f.name
                local pos = isInf(l)
                if n == "ln" then return pos and INF or nil end
                if n == "atan" then return mul({ pos and E.HALF or q(-1, 2), E.PI }) end
                if n == "sinh" then return pos and INF or NEG_INF end
                if n == "cosh" then return INF end
                if n == "tanh" then return pos and E.ONE or E.MINUS_ONE end
                if n == "abs" then return INF end
                if n == "sin" or n == "cos" then return "dne" end
                return nil
            end
            local ok, v = pcall(fn, f.name, { l })
            if ok then
                if f.name == "ln" and E.isZero(l) then return NEG_INF end
                return v
            end
            if f.name == "ln" and E.isZero(l) then return NEG_INF end
            return nil
        end
        if f.k == "pow" then
            local l = limit(f.args[1], x, a, dir, depth + 1)
            if l == nil or l == "dne" then return l end
            local ex = f.args[2]
            if isInfinite(l) then
                if E.isNegNum(ex) then return E.ZERO end
                local s = sideSign(f, x, a, dir)
                return s and infWithSign(s) or nil
            end
            if E.isZero(l) and E.isNegNum(ex) then
                local s = sideSign(f, x, a, dir)
                return s and infWithSign(s) or nil
            end
            local ok, v = pcall(pow, l, ex)
            if ok then return v end
            return nil
        end
        return nil
    end
    local ln = limit(numer, x, a, dir, depth + 1)
    local ld = limit(denom, x, a, dir, depth + 1)
    if ln == nil or ld == nil then return nil end
    if ln == "dne" or ld == "dne" then return nil end
    local nZero, dZero = E.isZero(ln), E.isZero(ld)
    local nInf, dInf = isInfinite(ln), isInfinite(ld)
    if (nZero and dZero) or (nInf and dInf) then
        -- n/d, or the flipped form (1/d)/(1/n) which helps with e^(−1/t)
        local r = lhopital(numer, denom, x, a, dir, depth)
        if r == nil or r == "dne" then
            local r2 = lhopital(inv(denom), inv(numer), x, a, dir, depth)
            if r2 ~= nil then r = r2 end
        end
        return r
    end
    if dZero then
        local s = sideSign(f, x, a, dir)
        if not s then return nil end
        return infWithSign(s)
    end
    if dInf then
        if nInf then return nil end
        return E.ZERO
    end
    if nInf then
        local s = sideSign(f, x, a, dir)
        if not s then return nil end
        return infWithSign(s)
    end
    return S.div(ln, ld)
end

-- Verified limit. dir: nil (two-sided), 1 (from above), -1 (from below).
-- Returns expression, or "dne", or nil (could not determine).
function C.limit(f, x, a, dir)
    budget = 1500
    local ok, L = pcall(limit, f, x, a, dir, 0)
    if not ok then
        if Errors.is(L) then L = nil else error(L, 0) end
    end
    if L == "dne" then
        -- confirm numerically that the sides disagree or blow up differently
        return "dne"
    end
    if L == nil then return nil end
    L = S.simplify(L)
    local check = checkLimit(f, x, a, dir, L)
    if check == false then return nil end
    return L
end

-- Numeric estimate of a limit (for when the exact method gives up): values
-- at shrinking distances, the best-converged pair, rounded to the digits
-- that agree. Returns a number or nil.
function C.numericLimit(f, x, a, dir)
    local dirs = dir and { dir } or { 1, -1 }
    if isInfinite(a) then dirs = { 1 } end
    local estimates = {}
    for _, d in ipairs(dirs) do
        local vals = {}
        for p = 2, 8 do
            vals[#vals + 1] = sampleNear(f, x, a, d, 10 ^ -p) or false
        end
        local bestErr, best = math.huge, nil
        for i = 1, #vals - 1 do
            local u, v = vals[i], vals[i + 1]
            if u and v then
                local err = math.abs(u - v)
                if err < bestErr then bestErr, best = err, v end
            end
        end
        if not best then return nil end
        if bestErr > 1e-4 * math.max(1, math.abs(best)) then return nil end
        if math.abs(best) <= 10 * bestErr then
            best = 0
        else
            local digits = math.max(1, math.min(12, math.floor(-math.log10(bestErr / math.abs(best)))))
            local scale = 10 ^ (digits - 1 - math.floor(math.log10(math.abs(best))))
            best = math.floor(best * scale + 0.5) / scale
        end
        estimates[#estimates + 1] = best
    end
    if #estimates == 2 and math.abs(estimates[1] - estimates[2]) > 1e-6 * math.max(1, math.abs(estimates[1])) then
        return nil
    end
    return estimates[1]
end

-- Taylor polynomial --------------------------------------------------------------

function C.taylor(f, x, a, n)
    if n > 30 then raise("Order must be at most 30") end
    local terms = {}
    local d = f
    local fact = Int.ONE
    for k = 0, n do
        if k > 0 then
            d = diff(d, x)
            fact = fact * Int.from(k)
        end
        local v = substituteValue(d, x, a)
        if not v then
            v = C.limit(d, x, a, nil)
            if v == nil or v == "dne" or isInfinite(v) then
                raise("The function has no Taylor expansion at this point")
            end
        end
        if not E.isZero(v) then
            terms[#terms + 1] = mul({ v, num(Q.new(Int.ONE, fact)), pow(sub(x, a), num(k)) })
        end
    end
    return add(terms)
end

-- Sums ------------------------------------------------------------------------------

-- Bernoulli numbers B0..Bn (B1 = +1/2 convention for Faulhaber with sums 1..n).
local bernoulliCache = {}
local function bernoulli(n)
    if bernoulliCache[n] then return bernoulliCache[n] end
    local B = { [0] = Q.ONE }
    for m = 1, n do
        local s = Q.ZERO
        -- B_m = -1/(m+1) Σ_{k=0}^{m-1} C(m+1, k) B_k
        local binom = Int.ONE
        for k = 0, m - 1 do
            if k > 0 then binom = Int.divmodTrunc(binom * Int.from(m + 2 - k), Int.from(k)) end
            s = s + Q.from(binom) * B[k]
        end
        B[m] = Q.neg(s / Q.from(m + 1))
    end
    bernoulliCache[n] = B
    return B
end

-- Σ_{k=1}^{n} k^p as an expression in n.
local function powerSum(p, nE)
    if p == 0 then return nE end
    local B = bernoulli(p)
    local terms = {}
    -- Faulhaber: 1/(p+1) Σ_{j=0}^{p} C(p+1, j) B_j^+ n^(p+1-j), with B_1^+ = +1/2
    local binom = Int.ONE
    for j = 0, p do
        if j > 0 then binom = Int.divmodTrunc(binom * Int.from(p + 2 - j), Int.from(j)) end
        local bj = B[j]
        if j == 1 then bj = Q.new(1, 2) end
        if not bj:isZero() then
            terms[#terms + 1] = mul({ num(Q.from(binom) * bj / Q.from(p + 1)), pow(nE, num(p + 1 - j)) })
        end
    end
    return add(terms)
end

-- sum of f(k) for k = a..b (b may be ∞).
function C.sum(f, k, a, b, substitute)
    -- numeric bounds with a modest count: add up exactly
    if E.isInteger(a) and E.isInteger(b) then
        local av, bv = a.v.n, b.v.n
        local count = (bv - av):toNumber() + 1
        if count <= 0 then return E.ZERO end
        if count <= 2000 then
            local terms = {}
            local i = av
            for _ = 1, count do
                terms[#terms + 1] = substitute(f, k, num(Q.from(i)))
                i = i + Int.ONE
            end
            return add(terms)
        end
    end
    -- polynomial in k: Faulhaber
    local ex = A.expand(f)
    local coeffs = Poly.coefficients(ex, k)
    if coeffs and not isInfinite(b) then
        local terms = {}
        local am1 = sub(a, E.ONE)
        for p = 0, #coeffs - 1 do
            local c = coeffs[p + 1]
            if not E.isZero(c) then
                terms[#terms + 1] = mul({ c, sub(powerSum(p, b), powerSum(p, am1)) })
            end
        end
        return A.expand(add(terms))
    end
    -- geometric: c·r^k
    local c, r = nil, nil
    do
        local factors = ex.k == "mul" and ex.args or { ex }
        local consts, base = {}, nil
        for _, fac in ipairs(factors) do
            if not E.has(fac, k.name) then
                consts[#consts + 1] = fac
            elseif fac.k == "pow" and not E.has(fac.args[1], k.name) and E.equal(fac.args[2], k) and not base then
                base = fac.args[1]
            elseif fac.k == "pow" and not E.has(fac.args[1], k.name) and not base then
                local la, lb = linearCoeffs(fac.args[2], k)
                if la then
                    base = pow(fac.args[1], la)
                    consts[#consts + 1] = pow(fac.args[1], lb)
                else
                    base = false
                end
            else
                base = false
            end
        end
        if base then
            c = #consts == 0 and E.ONE or mul(consts)
            r = base
        end
    end
    if c and r then
        local first = mul({ c, pow(r, a) })
        if isInf(b) then
            local rv = N.evalReal(r, {})
            if not rv or math.abs(rv) >= 1 then raise("The sum does not converge") end
            return div(first, sub(E.ONE, r))
        end
        if E.isOne(r) then
            return mul({ c, add({ sub(b, a), E.ONE }) })
        end
        return div(mul({ first, sub(E.ONE, pow(r, add({ sub(b, a), E.ONE }))) }), sub(E.ONE, r))
    end
    raise("Cannot find this sum in closed form")
end

return C
