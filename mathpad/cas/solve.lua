--[[
Equation solving.

  Solve.solve(eq, x)        real solutions of one equation in one variable
  Solve.system(eqs, vars)   linear systems (any size, exact)
  Solve.nsolve(f, x, ...)   numeric roots

Exact candidates are always substituted back into the equation; candidates
that do not satisfy it (extraneous roots from squaring, zeros of a
denominator) are dropped. A result table is:
  { solutions = {expr, ...}, approx = bool, note = string|nil }
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local S = require("mathpad.cas.simplify")
local A = require("mathpad.cas.algebra")
local Poly = require("mathpad.cas.poly")
local N = require("mathpad.cas.numeric")
local Errors = require("mathpad.cas.errors")

local raise = Errors.raise
local add, mul, pow, fn = S.add, S.mul, S.pow, S.fn
local num = E.num

local Solve = {}

local function sub(a, b) return S.sub(a, b) end
local function div(a, b) return S.div(a, b) end
local function neg(a) return S.neg(a) end

-- Is `value` a solution of f(x) = 0? true, false, or nil (cannot tell).
local function satisfies(f, x, value)
    local ok, v = pcall(function() return S.simplify(E.subst(f, x, value)) end)
    if not ok then
        if Errors.is(v) then return false end -- undefined there
        error(v, 0)
    end
    if E.isZero(v) then return true end
    -- radicals and trig values may not cancel symbolically; check numerically
    local env = {}
    for i, name in ipairs(E.variables(add({ f, value }))) do
        if name ~= x.name then env[name] = 1.13 + 0.71 * i end
    end
    local okN, c = pcall(N.eval, v, env)
    if not okN then return nil end
    if c[1] ~= c[1] or c[2] ~= c[2] then return false end
    -- scale: size of the terms of f at the solution
    local scale = 1
    local okX, xv = pcall(N.eval, value, env)
    if okX then
        env[x.name] = xv
        local ts = f.k == "add" and f.args or { f }
        for _, t in ipairs(ts) do
            local okT, tv = pcall(N.eval, t, env)
            if okT and tv[1] == tv[1] then scale = scale + N.cabs(tv) end
        end
    end
    return math.abs(c[1]) + math.abs(c[2]) <= 1e-9 * scale
end

-- Real value of an expression if it is a real number (no variables), else nil.
local function realValue(e)
    if #E.variables(e) > 0 then return nil end
    local ok, v = pcall(N.eval, e, {})
    if not ok then return nil end
    if math.abs(v[2]) > 1e-12 * math.max(1, math.abs(v[1])) then return false end
    return v[1]
end

local function isReal(e)
    local v = realValue(e)
    if v == nil then return true end -- symbolic: assume real
    return v ~= false
end

-- Roots of a x² + b x + c (expressions). Returns list (real if determinable).
local function quadraticRoots(a, b, c, wantComplex)
    local disc = S.simplify(sub(pow(b, E.TWO), mul({ num(4), a, c })))
    local dv = realValue(disc)
    local twoA = mul({ E.TWO, a })
    if dv and dv ~= false and math.abs(dv) < 1e-300 and E.isZero(disc) then
        return { div(neg(b), twoA) }
    end
    if dv and dv ~= false and dv < 0 and not wantComplex then return {}, true end
    local root = pow(disc, E.HALF)
    local r1 = A.simplify(div(sub(neg(b), root), twoA))
    local r2 = A.simplify(div(add({ neg(b), root }), twoA))
    r1, r2 = S.simplify(r1), S.simplify(r2)
    return { r1, r2 }
end

local function sortSolutions(list)
    local withVal = {}
    for i, s in ipairs(list) do
        local v = realValue(s)
        withVal[i] = { s = s, v = (v and v ~= false) and v or math.huge, i = i }
    end
    table.sort(withVal, function(a, b)
        if a.v ~= b.v then return a.v < b.v end
        return a.i < b.i
    end)
    local out = {}
    for i, w in ipairs(withVal) do out[i] = w.s end
    return out
end

local function dedupe(list)
    local seen, out = {}, {}
    for _, s in ipairs(list) do
        local kk = E.key(s)
        if not seen[kk] then
            seen[kk] = true
            out[#out + 1] = s
        end
    end
    return out
end

-- Numeric real roots of f on a range.
local function numericRoots(f, x, lo, hi)
    local ok, g = pcall(N.compile, f, { x.name })
    if not ok then return {} end
    local safe = function(v)
        local okc, r = pcall(g, v)
        if not okc then return 0 / 0 end
        return r
    end
    local roots = N.allRoots(safe, lo, hi, 2000)
    local out = {}
    for _, r in ipairs(roots) do
        if math.abs(r) < 1e-13 then r = 0 end
        out[#out + 1] = E.flt(r)
    end
    return out
end

local solveZero

-- Solve u = rhs for x where u contains x (isolation step by step).
local function isolate(u, rhs, x, depth, notes)
    if depth > 20 then return nil end
    local name = x.name
    if u.k == "sym" and u.name == name then return { rhs } end
    if u.k == "add" then
        local withX, without = {}, {}
        for _, t in ipairs(u.args) do
            if E.has(t, name) then withX[#withX + 1] = t else without[#without + 1] = t end
        end
        if #withX == 1 then
            return isolate(withX[1], sub(rhs, add(without)), x, depth + 1, notes)
        end
        return nil
    end
    if u.k == "mul" then
        local withX, without = {}, {}
        for _, f in ipairs(u.args) do
            if E.has(f, name) then withX[#withX + 1] = f else without[#without + 1] = f end
        end
        if #withX == 1 and #without > 0 then
            return isolate(withX[1], div(rhs, mul(without)), x, depth + 1, notes)
        end
        return nil
    end
    if u.k == "pow" then
        local b, ex = u.args[1], u.args[2]
        if not E.has(ex, name) then
            -- b^n = r
            if E.isInteger(ex) then
                local n = ex.v:toNumber()
                if n == 0 then return nil end
                local r = pow(rhs, num(Q.new(1, math.abs(n))))
                if n < 0 then r = pow(r, E.MINUS_ONE) end
                if n % 2 == 0 then
                    local rv = realValue(rhs)
                    if rv and rv ~= false and rv < 0 then return {} end
                    local out = {}
                    for _, s in ipairs(isolate(b, r, x, depth + 1, notes) or {}) do out[#out + 1] = s end
                    for _, s in ipairs(isolate(b, neg(r), x, depth + 1, notes) or {}) do out[#out + 1] = s end
                    return out
                end
                return isolate(b, r, x, depth + 1, notes)
            end
            -- b^(p/q) = r  →  b = r^(q/p) (checked afterwards)
            return isolate(b, pow(rhs, pow(ex, E.MINUS_ONE)), x, depth + 1, notes)
        end
        if not E.has(b, name) then
            -- c^u = r → u = ln r / ln c
            local rv = realValue(rhs)
            if rv and rv ~= false and rv <= 0 then return {} end
            local lnr = fn("ln", { rhs })
            local target = (b.k == "sym" and b.name == "e") and lnr or div(lnr, fn("ln", { b }))
            return isolate(ex, target, x, depth + 1, notes)
        end
        return nil
    end
    if u.k == "fn" and #u.args == 1 then
        local arg = u.args[1]
        local n = u.name
        local function one(v) return isolate(arg, v, x, depth + 1, notes) end
        if n == "ln" then return one(pow(E.EULER, rhs)) end
        if n == "log" then return one(pow(num(10), rhs)) end
        if n == "sqrt" then return one(pow(rhs, E.TWO)) end
        if n == "abs" then
            local rv = realValue(rhs)
            if rv and rv ~= false and rv < 0 then return {} end
            local out = {}
            for _, s in ipairs(one(rhs) or {}) do out[#out + 1] = s end
            for _, s in ipairs(one(neg(rhs)) or {}) do out[#out + 1] = s end
            return out
        end
        if n == "sin" or n == "cos" or n == "tan" then
            local rv = realValue(rhs)
            if (n == "sin" or n == "cos") and rv and rv ~= false and math.abs(rv) > 1 + 1e-12 then return {} end
            local out = {}
            local base
            if n == "sin" then
                base = fn("asin", { rhs })
                for _, s in ipairs(one(base) or {}) do out[#out + 1] = s end
                for _, s in ipairs(one(sub(E.PI, base)) or {}) do out[#out + 1] = s end
                notes.periodic = "2π"
            elseif n == "cos" then
                base = fn("acos", { rhs })
                for _, s in ipairs(one(base) or {}) do out[#out + 1] = s end
                for _, s in ipairs(one(neg(base)) or {}) do out[#out + 1] = s end
                notes.periodic = "2π"
            else
                for _, s in ipairs(one(fn("atan", { rhs })) or {}) do out[#out + 1] = s end
                notes.periodic = "π"
            end
            notes.periodicArg = arg
            return out
        end
        if n == "asin" then return one(fn("sin", { rhs })) end
        if n == "acos" then return one(fn("cos", { rhs })) end
        if n == "atan" then return one(fn("tan", { rhs })) end
        if n == "sinh" then return one(fn("ln", { add({ rhs, pow(add({ pow(rhs, E.TWO), E.ONE }), E.HALF) }) })) end
        if n == "cosh" then
            local r = fn("ln", { add({ rhs, pow(sub(pow(rhs, E.TWO), E.ONE), E.HALF) }) })
            local out = {}
            for _, s in ipairs(one(r) or {}) do out[#out + 1] = s end
            for _, s in ipairs(one(neg(r)) or {}) do out[#out + 1] = s end
            return out
        end
        if n == "tanh" then
            return one(mul({ E.HALF, fn("ln", { div(add({ E.ONE, rhs }), sub(E.ONE, rhs)) }) }))
        end
    end
    return nil
end

-- Polynomial in some inner expression u(x): find u, solve for t, then u = t.
local function substitutionSolve(f, x, depth, notes)
    local name = x.name
    -- exponentials b^(k·x): t = b^(g·x)
    local candidates = {}
    local seen = {}
    local function addCand(u)
        local kk = E.key(u)
        if not seen[kk] and E.has(u, name) and u.k ~= "sym" then
            seen[kk] = true
            candidates[#candidates + 1] = u
        end
    end
    local expBases = {}
    local function walk(n)
        if n.k == "pow" and not E.has(n.args[1], name) and E.has(n.args[2], name) then
            local c = Poly.coefficients(A.expand(n.args[2]), x)
            if c and #c == 2 and E.isZero(c[1]) and c[2].k == "num" then
                local bk = E.key(n.args[1])
                expBases[bk] = expBases[bk] or { base = n.args[1], ks = {} }
                table.insert(expBases[bk].ks, c[2].v)
            end
        end
        if n.k == "fn" then addCand(n) end
        if n.k == "pow" and E.has(n.args[1], name) and not E.has(n.args[2], name) then addCand(n.args[1]) end
        if n.args then for _, a in ipairs(n.args) do walk(a) end end
    end
    walk(f)
    local T = E.sym("__s")
    -- exponential substitutions
    for _, info in pairs(expBases) do
        -- g = gcd of the rational exponent multipliers
        local g = info.ks[1]
        for i = 2, #info.ks do
            local a, b = g, info.ks[i]
            local gn = require("mathpad.cas.bigint").gcd(a.n * b.d, b.n * a.d)
            g = Q.new(gn, a.d * b.d)
        end
        g = Q.abs(g)
        local u = pow(info.base, mul({ num(g), x }))
        local function replace(n)
            if n.k == "pow" and E.equal(n.args[1], info.base) and E.has(n.args[2], name) then
                local c = Poly.coefficients(A.expand(n.args[2]), x)
                if c and #c == 2 and E.isZero(c[1]) and c[2].k == "num" then
                    return pow(T, num(c[2].v / g))
                end
            end
            if not n.args then return n end
            local args = {}
            for i, a in ipairs(n.args) do args[i] = replace(a) end
            return S.simplify(E.withArgs(n, args))
        end
        local g2 = replace(f)
        if not E.has(g2, name) then
            local tSol = solveZero(g2, T, depth + 1, notes)
            if tSol then
                local out = {}
                for _, t in ipairs(tSol) do
                    for _, s in ipairs(isolate(u, t, x, depth + 1, notes) or {}) do out[#out + 1] = s end
                end
                return out
            end
        end
    end
    for _, u in ipairs(candidates) do
        local g2 = S.simplify(E.subst(f, u, T))
        if not E.has(g2, name) and E.has(g2, T.name) then
            local c = Poly.coefficients(A.expand(g2), T)
            if c and #c > 2 then
                local tSol = solveZero(g2, T, depth + 1, notes)
                if tSol then
                    local out = {}
                    for _, t in ipairs(tSol) do
                        for _, s in ipairs(isolate(u, t, x, depth + 1, notes) or {}) do out[#out + 1] = s end
                    end
                    return out
                end
            end
        end
    end
    return nil
end

-- Candidate solutions of f = 0 (not yet verified). Returns list or nil when
-- no exact method applies.
solveZero = function(f, x, depth, notes)
    depth = depth or 0
    if depth > 8 then return nil end
    local name = x.name
    if not E.has(f, name) then
        if E.isZero(f) then
            notes.allValues = true
            return {}
        end
        return {}
    end
    local numer = A.fraction(f)
    numer = A.expand(numer)
    -- polynomial in x
    local coeffs = Poly.coefficients(numer, x)
    if coeffs then
        local deg = #coeffs - 1
        local p = Poly.fromExpanded(numer, x)
        if p then
            local content, factors = Poly.factor(p)
            local _ = content
            local out = {}
            for _, fm in ipairs(factors) do
                local fp = fm[1]
                local d = #fp - 1
                if d == 1 then
                    out[#out + 1] = num(Q.neg(fp[1]) / fp[2])
                elseif d == 2 then
                    local roots, complexOnly = quadraticRoots(num(fp[3]), num(fp[2]), num(fp[1]), false)
                    if complexOnly then notes.complexFactors = (notes.complexFactors or 0) + 1 end
                    for _, r in ipairs(roots) do out[#out + 1] = r end
                elseif (function()
                        for i = 2, d do
                            if not fp[i]:isZero() then return false end
                        end
                        return true
                    end)() then
                    -- a·x^d + b: exact real roots x = (−b/a)^(1/d)
                    for _, r in ipairs(isolate(pow(x, num(d)), num(Q.neg(fp[1]) / fp[d + 1]), x, depth + 1, notes) or {}) do
                        out[#out + 1] = r
                    end
                else
                    -- numeric real roots of an irreducible factor
                    local cf = {}
                    for i, c in ipairs(fp) do cf[i] = c:toNumber() end
                    for _, z in ipairs(N.polyRoots(cf)) do
                        if math.abs(z[2]) <= 1e-9 * math.max(1, math.abs(z[1])) then
                            -- polish on the real line with Brent around the estimate
                            local g = function(v) return Poly.evalFloat(fp, v) end
                            local h = 1e-6 * math.max(1, math.abs(z[1]))
                            local r = N.findRoot(g, z[1] - h, z[1] + h) or z[1]
                            out[#out + 1] = E.flt(r)
                            notes.approx = true
                        end
                    end
                end
            end
            return out
        end
        if deg == 1 then
            return { S.simplify(div(neg(coeffs[1]), coeffs[2])) }
        end
        if deg == 2 then
            return (quadraticRoots(coeffs[3], coeffs[2], coeffs[1], false))
        end
        -- symbolic coefficients of higher degree: try factoring
        local factored = A.factor(numer)
        if factored.k == "mul" then
            local out = {}
            local any = false
            for _, fac in ipairs(factored.args) do
                local base = E.base(fac)
                if E.has(base, name) then
                    local sols = solveZero(S.simplify(base), x, depth + 1, notes)
                    if not sols then return nil end
                    any = true
                    for _, s in ipairs(sols) do out[#out + 1] = s end
                end
            end
            if any then return out end
        end
        return nil
    end
    -- zero product
    local factored = S.simplify(numer)
    if factored.k == "mul" then
        local out = {}
        local handled = true
        for _, fac in ipairs(factored.args) do
            local base = E.base(fac)
            local ex = E.exponent(fac)
            if E.has(base, name) and not (ex.k == "num" and ex.v:isNeg()) then
                local sols = solveZero(base, x, depth + 1, notes)
                if not sols then
                    handled = false
                    break
                end
                for _, s in ipairs(sols) do out[#out + 1] = s end
            end
        end
        if handled then return out end
    end
    -- several logarithms: Σ cᵢ·ln(uᵢ) + C = 0  →  Π uᵢ^cᵢ = e^(−C)
    if numer.k == "add" then
        local logs, rest, ok = {}, {}, true
        for _, t in ipairs(numer.args) do
            local c, r = S.splitCoef(t)
            if r.k == "fn" and r.name == "ln" and E.has(r, name) and E.isInteger(c) then
                logs[#logs + 1] = pow(r.args[1], c)
            elseif E.has(t, name) then
                ok = false
            else
                rest[#rest + 1] = t
            end
        end
        if ok and #logs >= 2 then
            local combined = sub(mul(logs), pow(E.EULER, neg(add(rest))))
            local sols = solveZero(A.expand(A.fraction(combined)), x, depth + 1, notes)
            if sols then return sols end
        end
    end
    -- isolation
    local iso = isolate(numer, E.ZERO, x, depth, notes)
    if iso then return iso end
    -- one square root: c·√g + rest = 0  →  c²·g = rest²  (checked afterwards)
    if numer.k == "add" then
        local radical, rest = nil, {}
        for _, t in ipairs(numer.args) do
            local c, r = S.splitCoef(t)
            local isRad = r.k == "pow" and r.args[2].k == "num" and Q.cmp(r.args[2].v, Q.new(1, 2)) == 0
                and E.has(r, name)
            if isRad and not radical then
                radical = { c = c, g = r.args[1] }
            else
                rest[#rest + 1] = t
            end
        end
        if radical then
            local restE = add(rest)
            if not E.has(restE, name) or not (function()
                    -- rest must not contain another root of x
                    local found = false
                    local function walk(n)
                        if n.k == "pow" and n.args[2].k == "num" and not n.args[2].v:isInteger() and E.has(n, name) then
                            found = true
                        end
                        if n.args then for _, a in ipairs(n.args) do walk(a) end end
                    end
                    walk(restE)
                    return found
                end)() then
                local squared = A.expand(sub(mul({ pow(radical.c, E.TWO), radical.g }), pow(restE, E.TWO)))
                local sols = solveZero(squared, x, depth + 1, notes)
                if sols then return sols end
            end
        end
    end
    -- substitution u = g(x)
    local subs = substitutionSolve(numer, x, depth, notes)
    if subs then return subs end
    return nil
end

-- Real solutions of eq (equation or expression = 0) for variable x.
function Solve.solve(eq, x)
    local f
    if eq.k == "eq" then f = S.sub(eq.args[1], eq.args[2]) else f = eq end
    if f.k == "list" or f.k == "mat" then raise("Use a list of equations and a list of variables for systems") end
    local notes = {}
    local candidates = solveZero(f, x, 0, notes)
    if notes.allValues then
        return { solutions = {}, all = true }
    end
    local result = {}
    local approx = false
    if candidates then
        for _, c in ipairs(candidates) do
            c = S.simplify(c)
            if c.k == "flt" then
                -- numeric candidates: verify by evaluating f
                local v = N.evalReal(f, { [x.name] = c.v })
                if v and math.abs(v) < 1e-6 * math.max(1, math.abs(c.v)) then
                    result[#result + 1] = c
                    approx = true
                end
            elseif isReal(c) then
                local ok = satisfies(f, x, c)
                if ok then result[#result + 1] = c end
            end
        end
    else
        -- no exact method: numeric scan
        result = numericRoots(f, x, -100, 100)
        approx = true
        if #result == 0 then
            result = numericRoots(f, x, -10000, 10000)
        end
        notes.numericRange = true
    end
    result = sortSolutions(dedupe(result))
    local note
    if notes.periodic and #result > 0 then
        note = "plus any multiple of " .. notes.periodic .. " (in the argument)"
    end
    if notes.numericRange then
        note = "found numerically" .. (#result > 0 and "; there may be others outside −100…100" or " (searched −10000…10000)")
    end
    -- complex roots when there are no real ones (polynomials)
    local complexRoots = nil
    if #result == 0 and candidates and not notes.numericRange then
        local numer = A.expand(A.fraction(f))
        local p = Poly.fromExpanded(numer, x)
        if p and #p >= 3 then
            complexRoots = {}
            local _, factors = Poly.factor(p)
            for _, fm in ipairs(factors) do
                local fp = fm[1]
                if #fp == 3 then
                    for _, r in ipairs(quadraticRoots(num(fp[3]), num(fp[2]), num(fp[1]), true)) do
                        complexRoots[#complexRoots + 1] = r
                    end
                end
            end
            complexRoots = dedupe(complexRoots)
            if #complexRoots == 0 then complexRoots = nil end
        end
    end
    return { solutions = result, approx = approx, note = note, complex = complexRoots }
end

-- Linear systems: eqs and vars are arrays. Solved by Gaussian elimination
-- with exact (possibly symbolic) coefficients.
function Solve.system(eqs, vars)
    local n = #vars
    local rows = {}
    for i, eq in ipairs(eqs) do
        local f = eq.k == "eq" and S.sub(eq.args[1], eq.args[2]) or eq
        f = A.expand(f)
        local row = {}
        local rest = f
        for j, v in ipairs(vars) do
            local c = Poly.coefficients(rest, v)
            if not c then raise("The system is not linear in " .. v.name) end
            if #c > 2 then raise("The system is not linear in " .. v.name) end
            row[j] = c[2] or E.ZERO
            rest = c[1]
        end
        for _, v in ipairs(vars) do
            if E.has(rest, v.name) then raise("The system is not linear") end
        end
        for j = 1, n do
            if E.has(row[j], vars[j].name) then raise("The system is not linear") end
        end
        row[n + 1] = S.neg(rest)
        rows[i] = row
    end
    local m = #rows
    local r = 1
    local pivots = {}
    for col = 1, n do
        local piv
        for i = r, m do
            if not E.isZero(A.cancel(rows[i][col])) then piv = i break end
        end
        if piv then
            rows[r], rows[piv] = rows[piv], rows[r]
            local pv = rows[r][col]
            for j = col, n + 1 do rows[r][j] = A.cancel(S.div(rows[r][j], pv)) end
            for i = 1, m do
                if i ~= r then
                    local factor = rows[i][col]
                    if not E.isZero(factor) then
                        for j = col, n + 1 do
                            rows[i][j] = A.cancel(S.sub(rows[i][j], S.mul({ factor, rows[r][j] })))
                        end
                    end
                end
            end
            pivots[#pivots + 1] = { row = r, col = col }
            r = r + 1
        end
    end
    for i = r, m do
        if not E.isZero(rows[i][n + 1]) then
            return { inconsistent = true }
        end
    end
    local solution = {}
    local free = {}
    local pivotOfCol = {}
    for _, pv in ipairs(pivots) do pivotOfCol[pv.col] = pv.row end
    for col = 1, n do
        if not pivotOfCol[col] then free[#free + 1] = vars[col] end
    end
    for col = 1, n do
        local pr = pivotOfCol[col]
        if pr then
            -- x_col = rhs − Σ (free columns)
            local terms = { rows[pr][n + 1] }
            for c2 = 1, n do
                if c2 ~= col and not pivotOfCol[c2] and not E.isZero(rows[pr][c2]) then
                    terms[#terms + 1] = S.neg(S.mul({ rows[pr][c2], vars[c2] }))
                end
            end
            solution[col] = A.simplify(S.add(terms))
        else
            solution[col] = vars[col]
        end
    end
    return { values = solution, free = free }
end

-- Numeric root near a guess (Newton with fallback to bracketing), or all
-- roots on [a, b].
function Solve.nsolve(f, x, a, b)
    local g = N.compile(f, { x.name })
    local function safe(v)
        local ok, r = pcall(g, v)
        if not ok then return 0 / 0 end
        return r
    end
    if b then
        local roots = N.allRoots(safe, a, b, 4000)
        local out = {}
        for _, r in ipairs(roots) do out[#out + 1] = E.flt(r) end
        return out
    end
    -- expanding bracket search around the guess
    local x0 = a
    local h = math.max(1e-3, math.abs(x0) * 1e-3)
    for _ = 1, 60 do
        local lo, hi = x0 - h, x0 + h
        local roots = N.allRoots(safe, lo, hi, 200)
        if #roots > 0 then
            table.sort(roots, function(p, q2) return math.abs(p - x0) < math.abs(q2 - x0) end)
            return { E.flt(roots[1]) }
        end
        h = h * 2
        if h > 1e8 then break end
    end
    return {}
end

Solve.satisfies = satisfies

return Solve
