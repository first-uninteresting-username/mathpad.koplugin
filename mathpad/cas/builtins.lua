--[[
Built-in commands of the calculator: name → {args signature, help, impl}.

impl(ctx, args) receives evaluated arguments (except those listed in `hold`,
which arrive unevaluated) and returns an expression. Commands that take a
variable (diff, integrate, solve, ...) evaluate their expression argument with
that variable left symbolic, even if it has been assigned a value.
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local Int = require("mathpad.cas.bigint")
local S = require("mathpad.cas.simplify")
local A = require("mathpad.cas.algebra")
local C = require("mathpad.cas.calculus")
local Solve = require("mathpad.cas.solve")
local M = require("mathpad.cas.matrix")
local N = require("mathpad.cas.numeric")
local Printer = require("mathpad.cas.printer")
local Errors = require("mathpad.cas.errors")

local raise = Errors.raise

local B = {}

-- Helpers ---------------------------------------------------------------------------

local function needInt(e, what)
    if not E.isInteger(e) then raise((what or "This argument") .. " must be a whole number") end
    return e.v.n
end

local function needSmallInt(e, what, lo, hi)
    local n = needInt(e, what)
    if not n:fitsNumber() then raise((what or "The number") .. " is too large") end
    local v = n:toNumber()
    if (lo and v < lo) or (hi and v > hi) then
        raise((what or "The number") .. " must be between " .. lo .. " and " .. hi)
    end
    return v
end

local function needVar(e, what)
    if e.k ~= "sym" or E.CONSTANTS[e.name] then
        raise((what or "The variable") .. " must be a name like x")
    end
    return e
end

local function listItems(e, what)
    if e.k == "list" then return e.args end
    if e.k == "mat" then return M.vectorEntries(e) end
    raise((what or "This") .. " must be a list like {1, 2, 3}")
end

local function numericValue(e, what)
    local v = N.evalReal(e, {})
    if not v then raise((what or "This") .. " must be a real number") end
    return v
end

-- The only variable in e, or x if there are several/none.
local function guessVar(e)
    local vars = E.variables(e)
    if #vars == 1 then return E.sym(vars[1]) end
    for _, v in ipairs(vars) do
        if v == "x" then return E.sym("x") end
    end
    if #vars == 0 then return E.sym("x") end
    raise("Say which variable to use, e.g. …, x)")
end
B.guessVar = guessVar

local function eqList(var, values)
    local items = {}
    for i, v in ipairs(values) do items[i] = E.eq(var, v) end
    return E.list(items)
end

-- Commands ---------------------------------------------------------------------------

local commands = {}
B.commands = commands

local function def(name, spec)
    spec.name = name
    commands[name] = spec
end

-- Algebra
def("simplify", { sig = "simplify(expr)", help = "Simplest equivalent form", min = 1, max = 1,
    impl = function(_, a) return A.simplify(a[1]) end })
def("expand", { sig = "expand(expr)", help = "Multiply out products and powers", min = 1, max = 1,
    impl = function(_, a) return A.expand(a[1]) end })
def("factor", { sig = "factor(expr)", help = "Factor a polynomial or an integer", min = 1, max = 1,
    raw = true, impl = function(_, a) return A.factor(a[1]) end })
def("together", { sig = "together(expr)", help = "Combine fractions over a common denominator", min = 1, max = 1,
    impl = function(_, a) return A.together(a[1]) end })
def("cancel", { sig = "cancel(expr)", help = "Cancel common factors of a fraction", min = 1, max = 1,
    impl = function(_, a) return A.cancel(a[1]) end })
def("numer", { sig = "numer(expr)", help = "Numerator", min = 1, max = 1,
    impl = function(_, a) local n = A.fraction(a[1]) return n end })
def("denom", { sig = "denom(expr)", help = "Denominator", min = 1, max = 1,
    impl = function(_, a) local _, d = A.fraction(a[1]) return d end })
def("subst", { sig = "subst(expr, x = value)", help = "Replace a variable by a value", min = 2, max = 2,
    impl = function(ctx, a)
        local eq = a[2]
        if eq.k ~= "eq" then raise("Write the replacement as x = value") end
        return S.simplify(E.subst(a[1], eq.args[1], eq.args[2]))
    end })
def("coeff", { sig = "coeff(poly, x, n)", help = "Coefficient of xⁿ", min = 3, max = 3,
    impl = function(_, a)
        local x = needVar(a[2])
        local n = needSmallInt(a[3], "The power", 0, 10000)
        local c = require("mathpad.cas.poly").coefficients(A.expand(a[1]), x)
        if not c then raise("Not a polynomial in " .. x.name) end
        return c[n + 1] or E.ZERO
    end })
def("degree", { sig = "degree(poly, x)", help = "Degree of a polynomial", min = 1, max = 2,
    impl = function(_, a)
        local x = a[2] and needVar(a[2]) or guessVar(a[1])
        local d = A.degree(a[1], x)
        if not d then raise("Not a polynomial in " .. x.name) end
        return E.num(d)
    end })

-- Calculus
def("diff", { sig = "diff(expr, x, [n])", help = "Derivative (n-th derivative)", min = 1, max = 3, var = 2,
    impl = function(_, a)
        local x = a[2] and needVar(a[2]) or guessVar(a[1])
        local n = a[3] and needSmallInt(a[3], "The order", 0, 50) or 1
        return C.nthDiff(a[1], x, n)
    end })
def("integrate", { sig = "integrate(expr, x, [a, b])", help = "Antiderivative or definite integral", min = 1, max = 4, var = 2,
    impl = function(ctx, a) return B.integrate(ctx, a) end })
def("nintegrate", { sig = "nintegrate(expr, x, a, b)", help = "Numeric definite integral", min = 4, max = 4, var = 2,
    impl = function(ctx, a)
        local x = needVar(a[2])
        local v, ok = B.numericIntegral(a[1], x, a[3], a[4])
        if not ok then raise("The integral does not converge") end
        return E.flt(v)
    end })
def("limit", { sig = "limit(expr, x, a, [dir])", help = "Limit as x → a; dir = 1 (from above) or −1", min = 3, max = 4, var = 2,
    impl = function(ctx, a)
        local x = needVar(a[2])
        local dir = nil
        if a[4] then
            local d = numericValue(a[4], "The direction")
            dir = d > 0 and 1 or -1
        end
        local L = C.limit(a[1], x, a[3], dir)
        if L == "dne" then
            raise("The limit does not exist (the two sides differ); try limit(…, 1) or limit(…, −1)")
        end
        if L == nil then
            local est = C.numericLimit(a[1], x, a[3], dir)
            if est then
                ctx.note("numeric estimate: the exact limit was not found")
                return E.flt(est)
            end
            raise("Could not find the limit")
        end
        return L
    end })
def("taylor", { sig = "taylor(expr, x, a, n)", help = "Taylor polynomial of order n around a", min = 1, max = 4, var = 2,
    impl = function(_, a)
        local x = a[2] and needVar(a[2]) or guessVar(a[1])
        local at = a[3] or E.ZERO
        local n = a[4] and needSmallInt(a[4], "The order", 0, 30) or 5
        return C.taylor(a[1], x, at, n)
    end })
def("sum", { sig = "sum(expr, k, a, b)", help = "Sum for k from a to b (b may be ∞)", min = 4, max = 4, var = 2,
    impl = function(ctx, a)
        local k = needVar(a[2])
        return C.sum(a[1], k, a[3], a[4], function(f, var, v) return ctx.substitute(f, var, v) end)
    end })
def("product", { sig = "product(expr, k, a, b)", help = "Product for k from a to b", min = 4, max = 4, var = 2,
    impl = function(ctx, a)
        local k = needVar(a[2])
        local lo = needInt(a[3], "The start")
        local hi = needInt(a[4], "The end")
        local count = (hi - lo):toNumber() + 1
        if count > 2000 then raise("At most 2000 factors") end
        local fs = {}
        local i = lo
        for _ = 1, math.max(count, 0) do
            fs[#fs + 1] = ctx.substitute(a[1], k, E.num(Q.from(i)))
            i = i + Int.ONE
        end
        if #fs == 0 then return E.ONE end
        return S.mul(fs)
    end })

-- Equations
def("solve", { sig = "solve(equation, x)", help = "Solve an equation (or a list of equations)", min = 1, max = 2, var = 2,
    impl = function(ctx, a) return B.solve(ctx, a) end })
def("nsolve", { sig = "nsolve(equation, x, guess | a, b)", help = "Numeric solution near a guess, or all in [a, b]", min = 2, max = 4, var = 2,
    impl = function(_, a)
        local x = needVar(a[2])
        local f = a[1].k == "eq" and S.sub(a[1].args[1], a[1].args[2]) or a[1]
        local roots
        if a[4] then
            roots = Solve.nsolve(f, x, numericValue(a[3], "The start"), numericValue(a[4], "The end"))
        else
            roots = Solve.nsolve(f, x, a[3] and numericValue(a[3], "The guess") or 0)
        end
        if #roots == 0 then raise("No solution found") end
        if #roots == 1 then return E.eq(x, roots[1]) end
        return eqList(x, roots)
    end })

-- Numbers
def("gcd", { sig = "gcd(a, b, …)", help = "Greatest common divisor", min = 1, max = 99,
    impl = function(_, a)
        local items = (#a == 1 and a[1].k == "list") and a[1].args or a
        local g = Int.ZERO
        for _, v in ipairs(items) do g = Int.gcd(g, needInt(v, "gcd’s arguments")) end
        return E.num(Q.from(g))
    end })
def("lcm", { sig = "lcm(a, b, …)", help = "Least common multiple", min = 1, max = 99,
    impl = function(_, a)
        local items = (#a == 1 and a[1].k == "list") and a[1].args or a
        local l = Int.ONE
        for _, v in ipairs(items) do l = Int.lcm(l, needInt(v, "lcm’s arguments")) end
        return E.num(Q.from(l))
    end })
def("isprime", { sig = "isprime(n)", help = "Is n a prime number?", min = 1, max = 1,
    impl = function(_, a) return E.str(Int.isPrime(needInt(a[1])) and "true" or "false") end })
def("ifactor", { sig = "ifactor(n)", help = "Prime factorisation of an integer", min = 1, max = 1, raw = true,
    impl = function(_, a) return A.factorInteger(needInt(a[1])) end })
def("nCr", { sig = "nCr(n, r)", help = "Binomial coefficient", min = 2, max = 2,
    impl = function(_, a)
        local n = needSmallInt(a[1], "n", 0, 100000)
        local r = needSmallInt(a[2], "r", 0, 100000)
        if r > n then return E.ZERO end
        if r > n - r then r = n - r end
        local v = Int.ONE
        for i = 1, r do v = Int.divmodTrunc(v * Int.from(n - r + i), Int.from(i)) end
        return E.num(Q.from(v))
    end })
def("nPr", { sig = "nPr(n, r)", help = "Number of arrangements", min = 2, max = 2,
    impl = function(_, a)
        local n = needSmallInt(a[1], "n", 0, 100000)
        local r = needSmallInt(a[2], "r", 0, 100000)
        if r > n then return E.ZERO end
        local v = Int.ONE
        for i = n - r + 1, n do v = v * Int.from(i) end
        return E.num(Q.from(v))
    end })
def("mod", { sig = "mod(a, b)", help = "Remainder of a ÷ b", min = 2, max = 2,
    impl = function(_, a)
        if a[1].k == "num" and a[2].k == "num" then
            if a[2].v:isZero() then raise("Division by zero") end
            local qv = Q.floor(a[1].v / a[2].v)
            return E.num(a[1].v - a[2].v * Q.from(qv))
        end
        local x, y = numericValue(a[1]), numericValue(a[2])
        if y == 0 then raise("Division by zero") end
        return E.flt(x - y * math.floor(x / y))
    end })
def("iquo", { sig = "iquo(a, b)", help = "Integer quotient", min = 2, max = 2,
    impl = function(_, a)
        local x, y = needInt(a[1]), needInt(a[2])
        if y:isZero() then raise("Division by zero") end
        return E.num(Q.from((Int.divmod(x, y))))
    end })
def("max", { sig = "max(a, b, …)", help = "Largest value", min = 1, max = 99,
    impl = function(_, a) return B.extreme(a, 1) end })
def("min", { sig = "min(a, b, …)", help = "Smallest value", min = 1, max = 99,
    impl = function(_, a) return B.extreme(a, -1) end })
def("approx", { sig = "approx(expr)", help = "Decimal value", min = 1, max = 1,
    impl = function(ctx, a) return ctx.approx(a[1]) end })
def("exact", { sig = "exact(expr)", help = "Turn decimals into fractions", min = 1, max = 1,
    impl = function(_, a) return B.exact(a[1]) end })
def("re", { sig = "re(z)", help = "Real part", min = 1, max = 1,
    impl = function(_, a)
        local re = S.gaussian(a[1])
        if re then return E.num(re) end
        local v = N.eval(a[1], {})
        return E.flt(v[1])
    end })
def("im", { sig = "im(z)", help = "Imaginary part", min = 1, max = 1,
    impl = function(_, a)
        local _, im = S.gaussian(a[1])
        if im then return E.num(im) end
        local v = N.eval(a[1], {})
        return E.flt(v[2])
    end })
def("conj", { sig = "conj(z)", help = "Complex conjugate", min = 1, max = 1,
    impl = function(_, a) return S.simplify(E.subst(a[1], E.I, S.neg(E.I))) end })

-- Lists and statistics
local function numbersOf(a)
    local items = (#a == 1 and (a[1].k == "list" or a[1].k == "mat")) and listItems(a[1]) or a
    if #items == 0 then raise("The list is empty") end
    return items
end
def("mean", { sig = "mean(list)", help = "Average", min = 1, max = 99,
    impl = function(_, a)
        local items = numbersOf(a)
        return S.div(S.add(items), E.num(#items))
    end })
def("median", { sig = "median(list)", help = "Middle value", min = 1, max = 99,
    impl = function(_, a)
        local items = numbersOf(a)
        local sorted = {}
        for i, v in ipairs(items) do sorted[i] = { e = v, v = numericValue(v, "Each value") } end
        table.sort(sorted, function(p, q) return p.v < q.v end)
        local n = #sorted
        if n % 2 == 1 then return sorted[(n + 1) / 2].e end
        return S.div(S.add({ sorted[n / 2].e, sorted[n / 2 + 1].e }), E.TWO)
    end })
local function variance(items, sample)
    local n = #items
    if sample and n < 2 then raise("Need at least two values") end
    local mean = S.div(S.add(items), E.num(n))
    local terms = {}
    for i, v in ipairs(items) do terms[i] = S.pow(S.sub(v, mean), E.TWO) end
    return A.simplify(S.div(S.add(terms), E.num(sample and n - 1 or n)))
end
def("variance", { sig = "variance(list)", help = "Sample variance", min = 1, max = 99,
    impl = function(_, a) return variance(numbersOf(a), true) end })
def("stdev", { sig = "stdev(list)", help = "Sample standard deviation", min = 1, max = 99,
    impl = function(_, a) return S.pow(variance(numbersOf(a), true), E.HALF) end })
def("pvariance", { sig = "pvariance(list)", help = "Population variance", min = 1, max = 99,
    impl = function(_, a) return variance(numbersOf(a), false) end })
def("pstdev", { sig = "pstdev(list)", help = "Population standard deviation", min = 1, max = 99,
    impl = function(_, a) return S.pow(variance(numbersOf(a), false), E.HALF) end })
def("total", { sig = "total(list)", help = "Sum of the elements", min = 1, max = 1,
    impl = function(_, a) return S.add(listItems(a[1])) end })
def("length", { sig = "length(list)", help = "Number of elements", min = 1, max = 1,
    impl = function(_, a) return E.num(#listItems(a[1])) end })
def("seq", { sig = "seq(expr, k, a, b, [step])", help = "List of values", min = 4, max = 5, var = 2,
    impl = function(ctx, a)
        local k = needVar(a[2])
        local lo, hi = numericValue(a[3]), numericValue(a[4])
        local step = a[5] and numericValue(a[5]) or 1
        if step == 0 then raise("The step cannot be 0") end
        local count = math.floor((hi - lo) / step + 1e-9) + 1
        if count > 1000 then raise("At most 1000 elements") end
        local items = {}
        for i = 0, count - 1 do
            local v
            if a[3].k == "num" and (not a[5] or a[5].k == "num") then
                v = E.num(a[3].v + (a[5] and a[5].v or Q.ONE) * Q.from(i))
            else
                v = E.flt(lo + i * step)
            end
            items[#items + 1] = ctx.substitute(a[1], k, v)
        end
        return E.list(items)
    end })
def("sort", { sig = "sort(list)", help = "Sort ascending", min = 1, max = 1,
    impl = function(_, a)
        local items = {}
        for i, v in ipairs(listItems(a[1])) do items[i] = { e = v, v = numericValue(v, "Each value") } end
        table.sort(items, function(p, q) return p.v < q.v end)
        local out = {}
        for i, it in ipairs(items) do out[i] = it.e end
        return E.list(out)
    end })

-- Matrices
local function needMat(e)
    if e.k ~= "mat" then raise("Expected a matrix like [[1, 2], [3, 4]]") end
    return e
end
def("det", { sig = "det(matrix)", help = "Determinant", min = 1, max = 1,
    impl = function(_, a) return M.det(needMat(a[1])) end })
def("inv", { sig = "inv(matrix)", help = "Inverse matrix", min = 1, max = 1,
    impl = function(_, a) return M.inverse(needMat(a[1])) end })
def("transpose", { sig = "transpose(matrix)", help = "Transpose", min = 1, max = 1,
    impl = function(_, a) return M.transpose(needMat(a[1])) end })
def("rref", { sig = "rref(matrix)", help = "Reduced row echelon form", min = 1, max = 1,
    impl = function(_, a) return M.rref(needMat(a[1])) end })
def("rank", { sig = "rank(matrix)", help = "Rank", min = 1, max = 1,
    impl = function(_, a) return E.num(M.rank(needMat(a[1]))) end })
def("identity", { sig = "identity(n)", help = "n×n identity matrix", min = 1, max = 1,
    impl = function(_, a) return M.identity(needSmallInt(a[1], "The size", 1, 20)) end })
def("dot", { sig = "dot(u, v)", help = "Dot product", min = 2, max = 2,
    impl = function(_, a) return M.dot(a[1], a[2]) end })
def("cross", { sig = "cross(u, v)", help = "Cross product", min = 2, max = 2,
    impl = function(_, a) return M.cross(a[1], a[2]) end })
def("norm", { sig = "norm(v)", help = "Length of a vector", min = 1, max = 1,
    impl = function(_, a) return M.norm(a[1]) end })

-- Session helpers (implemented by the session)
def("clear", { sig = "clear(name)", help = "Forget a variable or function", min = 1, max = 99, hold = true,
    impl = function(ctx, a) return ctx.clear(a) end })
def("plot", { sig = "plot(expr, …)", help = "Draw on the Graph tab", min = 1, max = 6, hold = true,
    impl = function(ctx, a) return ctx.plot(a) end })

-- Elementary function signatures (for hints; evaluation is in cas.simplify)
B.functionSigs = {
    sin = "sin(x)", cos = "cos(x)", tan = "tan(x)", sec = "sec(x)", csc = "csc(x)", cot = "cot(x)",
    asin = "asin(x)", acos = "acos(x)", atan = "atan(x)",
    sinh = "sinh(x)", cosh = "cosh(x)", tanh = "tanh(x)", asinh = "asinh(x)", acosh = "acosh(x)", atanh = "atanh(x)",
    ln = "ln(x)", log = "log(x, [base])", exp = "exp(x)", sqrt = "sqrt(x)", cbrt = "cbrt(x)",
    root = "root(x, n)", abs = "abs(x)", sign = "sign(x)", floor = "floor(x)", ceil = "ceil(x)",
    round = "round(x)", factorial = "factorial(n)",
}
-- Functions evaluated by the simplifier and their arities
B.ELEMENTARY = {
    sin = 1, cos = 1, tan = 1, sec = 1, csc = 1, cot = 1, asin = 1, acos = 1, atan = 1,
    sinh = 1, cosh = 1, tanh = 1, asinh = 1, acosh = 1, atanh = 1,
    ln = 1, exp = 1, sqrt = 1, cbrt = 1, abs = 1, sign = 1, floor = 1, ceil = 1, round = 1, factorial = 1,
    log = { 1, 2 }, root = 2,
}

function B.signature(name)
    local c = commands[name]
    if c then return c.sig end
    return B.functionSigs[name]
end

function B.isBuiltin(name)
    return commands[name] ~= nil or B.ELEMENTARY[name] ~= nil
end

-- Implementations needing more code -------------------------------------------------------

function B.extreme(a, sign)
    local items = (#a == 1 and a[1].k == "list") and a[1].args or a
    if #items == 0 then raise("The list is empty") end
    local best, bestV
    for _, v in ipairs(items) do
        local x = numericValue(v, "Each value")
        if not best or (sign > 0 and x > bestV) or (sign < 0 and x < bestV) then
            best, bestV = v, x
        end
    end
    return best
end

function B.exact(e)
    local function walk(n)
        if n.k == "flt" then
            -- the simplest fraction within float precision (continued fractions)
            local v = n.v
            if v ~= v or math.abs(v) == math.huge then raise("Cannot make this exact") end
            local sign = v < 0 and -1 or 1
            v = math.abs(v)
            local h0, h1, k0, k1 = 0, 1, 1, 0
            local x = v
            for _ = 1, 40 do
                local a = math.floor(x)
                h0, h1 = h1, a * h1 + h0
                k0, k1 = k1, a * k1 + k0
                if h1 > 2^52 or k1 > 2^52 then
                    h1, k1 = h0, k0
                    break
                end
                if math.abs(h1 / k1 - v) <= 1e-12 * math.max(1, v) then break end
                local frac = x - a
                if frac < 1e-15 then break end
                x = 1 / frac
            end
            return E.num(Q.new(Int.from(sign * h1), Int.from(k1)))
        end
        if not n.args then return n end
        local args = {}
        for i, a in ipairs(n.args) do args[i] = walk(a) end
        return S.simplify(E.withArgs(n, args))
    end
    return walk(e)
end

function B.numericIntegral(f, x, a, b)
    local function bound(e)
        if C.isInf(e) then return math.huge end
        if C.isNegInf(e) then return -math.huge end
        return numericValue(e, "The limit of integration")
    end
    local g = N.compile(f, { x.name })
    local lo, hi = bound(a), bound(b)
    local v, _, ok = N.integrate(function(t)
        local okc, r = pcall(g, t)
        if not okc then return 0 / 0 end
        return r
    end, lo, hi)
    return v, ok
end

-- Points inside (a, b) where f blows up (roots of 1/f), as floats.
function B.singularPoints(f, x, a, b)
    local lo = C.isNegInf(a) and -1000 or N.evalReal(a, {})
    local hi = C.isInf(b) and 1000 or N.evalReal(b, {})
    if not lo or not hi then return {} end
    if lo > hi then lo, hi = hi, lo end
    local okc, g = pcall(N.compile, f, { x.name })
    if not okc then return {} end
    local function recip(t)
        local ok, v = pcall(g, t)
        if not ok or v ~= v then return 0 / 0 end
        if v == math.huge or v == -math.huge then return 0 end
        return 1 / v
    end
    local out = {}
    for _, r in ipairs(N.allRoots(recip, lo, hi, 2000)) do
        local margin = 1e-9 * math.max(1, math.abs(r))
        if r > lo + margin and r < hi - margin then out[#out + 1] = r end
    end
    return out
end

function B.integrate(ctx, a)
    local f = a[1]
    local x = a[2] and needVar(a[2]) or guessVar(f)
    if a[3] and not a[4] then raise("Give both limits: integrate(f, x, a, b)") end
    local F = C.antiderivative(f, x)
    if not a[3] then
        if not F then
            raise("Cannot find an antiderivative of this (it may not have one in elementary functions)")
        end
        return F
    end
    local lo, hi = a[3], a[4]
    -- numeric value for checking and as a fallback
    local numericOK, nv, nok = pcall(B.numericIntegral, f, x, lo, hi)
    if not numericOK then nv, nok = nil, false end
    if F then
        -- one-sided limits at the ends, from inside the interval
        local loV, hiV = N.evalReal(lo, {}), N.evalReal(hi, {})
        if C.isNegInf(lo) then loV = -math.huge end
        if C.isInf(hi) then hiV = math.huge end
        if C.isInf(lo) then loV = math.huge end
        if C.isNegInf(hi) then hiV = -math.huge end
        local inward = 1
        if loV and hiV and loV > hiV then inward = -1 end
        local function at(v, dir)
            if C.isInf(v) or C.isNegInf(v) then
                local L = C.limit(F, x, v, nil)
                if L == nil or L == "dne" then return nil end
                return L
            end
            local ok, r = pcall(function() return S.simplify(E.subst(F, x, v)) end)
            if ok and not E.has(r, "inf") then return r end
            local L = C.limit(F, x, v, dir)
            if L == nil or L == "dne" then return nil end
            return L
        end
        local Fb, Fa = at(hi, -inward), at(lo, inward)
        if Fb and Fa then
            if C.isInf(Fb) or C.isNegInf(Fb) or C.isInf(Fa) or C.isNegInf(Fa) then
                raise("The integral diverges")
            end
            local exact = A.simplify(S.sub(Fb, Fa))
            local ev = N.evalReal(exact, {})
            if not ev then
                if #E.variables(exact) > 0 then return exact end
            elseif nv and nok then
                -- an antiderivative with a jump inside [a, b] gives a wrong
                -- difference; the numeric value tells
                if math.abs(ev - nv) <= 1e-6 * math.max(1, math.abs(nv)) then return exact end
                ctx.note("numeric value (the antiderivative is not continuous on the interval)")
                return E.flt(nv)
            else
                -- the numeric method failed: look for singular points inside
                local inside = B.singularPoints(f, x, lo, hi)
                if #inside == 0 then return exact end
                local G = N.compile(F, { x.name })
                for _, sp in ipairs(inside) do
                    local function Fv(t)
                        local okc, r = pcall(G, t)
                        if okc then return r end
                        return 0 / 0
                    end
                    local e1, e2 = 1e-6 * math.max(1, math.abs(sp)), 1e-9 * math.max(1, math.abs(sp))
                    local l1, l2, r1, r2 = Fv(sp - e1), Fv(sp - e2), Fv(sp + e1), Fv(sp + e2)
                    local function settled(u, v) return u == u and v == v and math.abs(u - v) < 1e-4 * math.max(1, math.abs(u)) end
                    if not (settled(l1, l2) and settled(r1, r2)) then raise("The integral diverges") end
                    if math.abs(l2 - r2) > 1e-4 * math.max(1, math.abs(l2)) then
                        raise("Could not evaluate this integral (the function is singular inside the interval)")
                    end
                end
                return exact
            end
        end
    end
    if nv and nok then
        if not F then ctx.note("numeric value (no exact antiderivative found)") end
        return E.flt(nv)
    end
    if #E.variables(f) > 1 then raise("Cannot integrate this exactly") end
    raise("The integral does not converge")
end

function B.solve(ctx, a)
    local eq = a[1]
    -- systems
    if eq.k == "list" then
        local vars
        if a[2] then
            if a[2].k ~= "list" then raise("For a system give a list of variables, e.g. {x, y}") end
            vars = {}
            for i, v in ipairs(a[2].args) do vars[i] = needVar(v) end
        else
            local names = E.variables(eq)
            vars = {}
            for i, n in ipairs(names) do vars[i] = E.sym(n) end
        end
        if #vars == 0 then raise("No variables to solve for") end
        local r = Solve.system(eq.args, vars)
        if r.inconsistent then return E.str("no solution") end
        local items = {}
        for i, v in ipairs(vars) do items[i] = E.eq(v, r.values[i]) end
        return E.list(items)
    end
    local x = a[2] and needVar(a[2]) or guessVar(eq.k == "eq" and S.sub(eq.args[1], eq.args[2]) or eq)
    local r = Solve.solve(eq, x)
    if r.all then return E.str("true for every " .. x.name) end
    if #r.solutions == 0 then
        if r.complex then
            ctx.note("No real solutions; complex solutions shown")
            return eqList(x, r.complex)
        end
        return E.str("no real solution")
    end
    if r.note then ctx.note(r.note) end
    return eqList(x, r.solutions)
end

return B
