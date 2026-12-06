--[[
Floating-point numerics.

  N.eval(e, env)        complex value {re, im} of an expression (env: name → number)
  N.compile(e, vars)    a fast real Lua function of the given variables (NaN when
                        the value is not real or not defined) for plotting
  N.polyRoots(coeffs)   all complex roots of a polynomial (Aberth–Ehrlich)
  N.integrate(f, a, b)  adaptive Gauss–Kronrod 7/15 quadrature
  N.findRoot(f, a, b)   Brent's method on a bracket
  N.minimize(f, a, b)   Brent's method for a local minimum on [a, b]
]]

local E = require("mathpad.cas.expr")
local Errors = require("mathpad.cas.errors")

local N = {}

local abs, sqrt, floor = math.abs, math.sqrt, math.floor
local huge = math.huge

-- Complex arithmetic on {re, im} pairs ---------------------------------------

local function C(re, im) return { re, im or 0 } end
N.C = C

local function cadd(a, b) return { a[1] + b[1], a[2] + b[2] } end
-- Real operands stay real (so ∞·0.5 does not produce a NaN imaginary part).
local function cmul(a, b)
    if a[2] == 0 then
        if b[2] == 0 then return { a[1] * b[1], 0 } end
        return { a[1] * b[1], a[1] * b[2] }
    end
    if b[2] == 0 then return { a[1] * b[1], a[2] * b[1] } end
    return { a[1] * b[1] - a[2] * b[2], a[1] * b[2] + a[2] * b[1] }
end
local function cdiv(a, b)
    if b[2] == 0 then
        if a[2] == 0 then return { a[1] / b[1], 0 } end
        return { a[1] / b[1], a[2] / b[1] }
    end
    local d = b[1] * b[1] + b[2] * b[2]
    if d == 0 then return { 0 / 0, 0 / 0 } end
    return { (a[1] * b[1] + a[2] * b[2]) / d, (a[2] * b[1] - a[1] * b[2]) / d }
end
local function cabs(a)
    local x, y = abs(a[1]), abs(a[2])
    if x == 0 then return y end
    if y == 0 then return x end
    if x > y then return x * sqrt(1 + (y / x) ^ 2) end
    return y * sqrt(1 + (x / y) ^ 2)
end
local function cexp(a)
    local m = math.exp(a[1])
    if a[2] == 0 then return { m, 0 } end
    return { m * math.cos(a[2]), m * math.sin(a[2]) }
end
local function clog(a)
    if a[2] == 0 and a[1] > 0 then return { math.log(a[1]), 0 } end
    return { math.log(cabs(a)), math.atan2(a[2], a[1]) }
end
local function csqrt(a)
    if a[2] == 0 then
        if a[1] >= 0 then return { sqrt(a[1]), 0 } end
        return { 0, sqrt(-a[1]) }
    end
    local r = cabs(a)
    local re = sqrt((r + a[1]) / 2)
    local im = sqrt((r - a[1]) / 2)
    if a[2] < 0 then im = -im end
    return { re, im }
end
N.cadd, N.cmul, N.cdiv, N.cabs = cadd, cmul, cdiv, cabs

local function isReal(a) return a[2] == 0 end

-- a^b with the calculator's real-mode convention for odd roots.
local function cpow(a, b, exactExp)
    if b[2] == 0 then
        local y = b[1]
        if a[2] == 0 then
            local x = a[1]
            if x >= 0 or y == floor(y) then
                return { x ^ y, 0 }
            end
            -- negative base, fractional exponent
            if exactExp and exactExp.d % 2 == 1 then
                local r = (-x) ^ y
                if exactExp.n % 2 ~= 0 then r = -r end
                return { r, 0 }
            end
        end
        if y == floor(y) and abs(y) <= 64 then
            -- exact repeated multiplication keeps i^2 = -1 exactly
            local n = abs(y)
            local r, base = { 1, 0 }, a
            while n > 0 do
                if n % 2 == 1 then r = cmul(r, base) end
                n = floor(n / 2)
                if n > 0 then base = cmul(base, base) end
            end
            if y < 0 then r = cdiv({ 1, 0 }, r) end
            return r
        end
        if y == 0.5 then return csqrt(a) end
    end
    if a[1] == 0 and a[2] == 0 then
        if b[1] > 0 then return { 0, 0 } end
        return { 0 / 0, 0 / 0 }
    end
    return cexp(cmul(b, clog(a)))
end

local function csin(a)
    if a[2] == 0 then return { math.sin(a[1]), 0 } end
    return { math.sin(a[1]) * math.cosh(a[2]), math.cos(a[1]) * math.sinh(a[2]) }
end
local function ccos(a)
    if a[2] == 0 then return { math.cos(a[1]), 0 } end
    return { math.cos(a[1]) * math.cosh(a[2]), -math.sin(a[1]) * math.sinh(a[2]) }
end

local function realOnly(f)
    return function(a)
        if a[2] ~= 0 then
            if abs(a[2]) > 1e-12 * math.max(1, abs(a[1])) then return { 0 / 0, 0 / 0 } end
        end
        return { f(a[1]), 0 }
    end
end

local function asinh(x) return math.log(x + sqrt(x * x + 1)) end
local function acosh(x) return math.log(x + sqrt(x * x - 1)) end
local function atanh(x) return 0.5 * math.log((1 + x) / (1 - x)) end
local function sign(x) return x > 0 and 1 or (x < 0 and -1 or 0) end
local function round(x) return x >= 0 and floor(x + 0.5) or -floor(-x + 0.5) end
local function gamma(x)
    -- Lanczos approximation
    if x < 0.5 then return math.pi / (math.sin(math.pi * x) * gamma(1 - x)) end
    x = x - 1
    local g = 7
    local c = { 0.99999999999980993, 676.5203681218851, -1259.1392167224028, 771.32342877765313,
        -176.61503916999185, 12.507343278686905, -0.13857109526572012, 9.9843695780195716e-6,
        1.5056327351493116e-7 }
    local a = c[1]
    local t = x + g + 0.5
    for i = 1, 8 do a = a + c[i + 1] / (x + i) end
    return sqrt(2 * math.pi) * t ^ (x + 0.5) * math.exp(-t) * a
end
N.gamma = gamma

local FUNCS = {
    sin = csin,
    cos = ccos,
    tan = function(a) return cdiv(csin(a), ccos(a)) end,
    asin = function(a)
        if a[2] == 0 and abs(a[1]) <= 1 then return { math.asin(a[1]), 0 } end
        -- -i·ln(i·a + √(1−a²))
        local ia = { -a[2], a[1] }
        local r = clog(cadd(ia, csqrt(cadd({ 1, 0 }, cmul({ -1, 0 }, cmul(a, a))))))
        return { r[2], -r[1] }
    end,
    acos = function(a)
        if a[2] == 0 and abs(a[1]) <= 1 then return { math.acos(a[1]), 0 } end
        local s = N.FUNCS.asin(a)
        return { math.pi / 2 - s[1], -s[2] }
    end,
    atan = realOnly(math.atan),
    sinh = realOnly(math.sinh), cosh = realOnly(math.cosh), tanh = realOnly(math.tanh),
    asinh = realOnly(asinh), acosh = realOnly(acosh), atanh = realOnly(atanh),
    ln = function(a)
        if a[1] == 0 and a[2] == 0 then return { -huge, 0 } end
        return clog(a)
    end,
    log = function(a)
        if a[1] == 0 and a[2] == 0 then return { -huge, 0 } end
        local l = clog(a)
        return { l[1] / math.log(10), l[2] / math.log(10) }
    end,
    abs = function(a) return { cabs(a), 0 } end,
    sign = realOnly(sign),
    floor = realOnly(floor), ceil = realOnly(math.ceil), round = realOnly(round),
    factorial = realOnly(function(x)
        if x < 0 or x ~= floor(x) then return 0 / 0 end
        if x > 170 then return huge end
        local r = 1
        for i = 2, x do r = r * i end
        return r
    end),
    gamma = realOnly(gamma),
}
N.FUNCS = FUNCS

local CONSTS = { pi = { math.pi, 0 }, e = { math.exp(1), 0 }, i = { 0, 1 }, inf = { huge, 0 } }

-- Complex value of e. env maps variable names to numbers or {re, im};
-- fnenv maps user function names to Lua functions taking complex args.
-- Raises a user error for unknown variables.
function N.eval(e, env, fnenv)
    env = env or {}
    local function ev(n)
        local k = n.k
        if k == "num" then return { n.v:toNumber(), 0 } end
        if k == "flt" then return { n.v, 0 } end
        if k == "sym" then
            local v = env[n.name]
            if v ~= nil then
                if type(v) == "number" then return { v, 0 } end
                return v
            end
            local c = CONSTS[n.name]
            if c then return c end
            Errors.raise("“" .. n.name .. "” has no value")
        end
        if k == "add" then
            local r = { 0, 0 }
            for _, a in ipairs(n.args) do r = cadd(r, ev(a)) end
            return r
        end
        if k == "mul" then
            local r = { 1, 0 }
            for _, a in ipairs(n.args) do r = cmul(r, ev(a)) end
            return r
        end
        if k == "pow" then
            local x = n.args[2]
            local exact = nil
            if x.k == "num" and not x.v:isInteger() and x.v.d:fitsNumber() and x.v.n:fitsNumber() then
                exact = { n = x.v.n:toNumber(), d = x.v.d:toNumber() }
            end
            return cpow(ev(n.args[1]), ev(x), exact)
        end
        if k == "fn" then
            local f = FUNCS[n.name]
            if f and #n.args == 1 then return f(ev(n.args[1])) end
            if fnenv and fnenv[n.name] then
                local args = {}
                for i, a in ipairs(n.args) do args[i] = ev(a) end
                return fnenv[n.name](args)
            end
            Errors.raise("Cannot evaluate " .. n.name .. "() numerically")
        end
        Errors.raise("Cannot evaluate this numerically")
    end
    return ev(e)
end

-- Real value or nil (when not real, not finite, or undefined).
function N.evalReal(e, env, fnenv)
    local ok, v = pcall(N.eval, e, env, fnenv)
    if not ok then return nil end
    if v[1] ~= v[1] or v[2] ~= v[2] then return nil end
    if abs(v[2]) > 1e-9 * math.max(1, abs(v[1])) then return nil end
    return v[1]
end

-- Compilation to Lua -------------------------------------------------------------
-- Real-valued; NaN for non-real or undefined values.

local REAL_SRC = {
    sin = "sin", cos = "cos", tan = "tan", asin = "asin_", acos = "acos_", atan = "atan",
    sinh = "sinh", cosh = "cosh", tanh = "tanh", asinh = "asinh", acosh = "acosh", atanh = "atanh",
    ln = "ln_", log = "log10_", abs = "abs", sign = "sign", floor = "floor", ceil = "ceil",
    round = "round", factorial = "fact", gamma = "gamma",
}

local function realPow(x, y, odd)
    if x >= 0 or y == floor(y) then return x ^ y end
    if odd == 1 then return -((-x) ^ y) end
    if odd == 2 then return (-x) ^ y end
    return 0 / 0
end

local RUNTIME = {
    sin = math.sin, cos = math.cos, tan = math.tan, atan = math.atan,
    asin_ = function(x) if x < -1 or x > 1 then return 0 / 0 end return math.asin(x) end,
    acos_ = function(x) if x < -1 or x > 1 then return 0 / 0 end return math.acos(x) end,
    sinh = math.sinh, cosh = math.cosh, tanh = math.tanh,
    asinh = asinh, acosh = function(x) if x < 1 then return 0 / 0 end return acosh(x) end,
    atanh = function(x) if x <= -1 or x >= 1 then return 0 / 0 end return atanh(x) end,
    ln_ = function(x) if x < 0 then return 0 / 0 end return math.log(x) end,
    log10_ = function(x) if x < 0 then return 0 / 0 end return math.log10(x) end,
    abs = math.abs, sign = sign, floor = floor, ceil = math.ceil, round = round,
    fact = function(x)
        if x < 0 or x ~= floor(x) then return 0 / 0 end
        local r = 1
        for i = 2, x do r = r * i end
        return r
    end,
    gamma = gamma,
    pow = realPow,
    pi = math.pi, e = math.exp(1), inf = huge,
}

-- Returns a Lua function f(v1, v2, ...) or raises a user error.
-- fnenv: name → Lua function of real numbers (user-defined functions).
function N.compile(e, vars, fnenv)
    local index = {}
    for i, v in ipairs(vars) do index[v] = i end
    local fnNames = {}
    local function gen(n)
        local k = n.k
        if k == "num" then
            return string.format("(%.17g)", n.v:toNumber())
        end
        if k == "flt" then return string.format("(%.17g)", n.v) end
        if k == "sym" then
            if index[n.name] then return "v" .. index[n.name] end
            if n.name == "pi" or n.name == "e" or n.name == "inf" then return "R." .. n.name end
            if n.name == "i" then return "(0/0)" end
            Errors.raise("“" .. n.name .. "” has no value")
        end
        if k == "add" or k == "mul" then
            local parts = {}
            for i, a in ipairs(n.args) do parts[i] = gen(a) end
            return "(" .. table.concat(parts, k == "add" and "+" or "*") .. ")"
        end
        if k == "pow" then
            local x = n.args[2]
            local b = gen(n.args[1])
            if x.k == "num" and x.v:isInteger() then
                local m = x.v:toNumber()
                if m == 2 then return "(" .. b .. ")^2" end
                if m == -1 then return "(1/" .. b .. ")" end
                return "(" .. b .. ")^(" .. m .. ")"
            end
            local odd = "0"
            if x.k == "num" and x.v.d:fitsNumber() and x.v.d:toNumber() % 2 == 1 then
                odd = (x.v.n:toNumber() % 2 ~= 0) and "1" or "2"
            end
            return "R.pow(" .. b .. "," .. gen(x) .. "," .. odd .. ")"
        end
        if k == "fn" then
            local src = REAL_SRC[n.name]
            if src and #n.args == 1 then
                return "R." .. src .. "(" .. gen(n.args[1]) .. ")"
            end
            if fnenv and fnenv[n.name] then
                fnNames[n.name] = true
                local parts = {}
                for i, a in ipairs(n.args) do parts[i] = gen(a) end
                return "U[\"" .. n.name .. "\"](" .. table.concat(parts, ",") .. ")"
            end
            Errors.raise("Cannot evaluate " .. n.name .. "() numerically")
        end
        Errors.raise("Cannot graph this kind of expression")
    end
    local params = {}
    for i = 1, #vars do params[i] = "v" .. i end
    local src = "local R, U = ...\nreturn function(" .. table.concat(params, ",") .. ")\nreturn " .. gen(e) .. "\nend"
    local chunk = assert(loadstring(src, "=compiled"))
    return chunk(RUNTIME, fnenv or {})
end

-- Polynomial roots (Aberth–Ehrlich) --------------------------------------------
-- coeffs: real numbers, coeffs[1] = constant term, coeffs[n+1] = leading.
-- Returns a list of {re, im}.

function N.polyRoots(coeffs)
    local n = #coeffs - 1
    while n > 0 and coeffs[n + 1] == 0 do n = n - 1 end
    if n < 1 then return {} end
    local roots = {}
    -- zero roots
    local lowest = 1
    while lowest <= n and coeffs[lowest] == 0 do
        roots[#roots + 1] = { 0, 0 }
        lowest = lowest + 1
    end
    local c = {}
    for i = lowest, n + 1 do c[#c + 1] = coeffs[i] / coeffs[n + 1] end
    local m = #c - 1
    if m == 0 then return roots end
    if m == 1 then
        roots[#roots + 1] = { -c[1], 0 }
        return roots
    end
    -- initial guesses on a circle with radius from the Cauchy bound
    local bound = 0
    for i = 1, m do bound = math.max(bound, abs(c[i])) end
    local radius = math.min(1 + bound, 1e6)
    local geo = abs(c[1]) ^ (1 / m)
    if geo > 0 and geo < radius then radius = geo end
    local z = {}
    for k = 1, m do
        local ang = 2 * math.pi * (k - 1) / m + 0.4
        z[k] = { radius * math.cos(ang), radius * math.sin(ang) }
    end
    local function evalWithDeriv(x)
        local p = { c[m + 1], 0 }
        local d = { 0, 0 }
        for i = m, 1, -1 do
            d = cadd(cmul(d, x), p)
            p = cadd(cmul(p, x), { c[i], 0 })
        end
        return p, d
    end
    for _ = 1, 500 do
        local maxStep = 0
        for k = 1, m do
            local p, d = evalWithDeriv(z[k])
            local ratio = cdiv(p, d)
            if ratio[1] ~= ratio[1] then ratio = p end
            local sum = { 0, 0 }
            for j = 1, m do
                if j ~= k then
                    local diff = { z[k][1] - z[j][1], z[k][2] - z[j][2] }
                    if diff[1] == 0 and diff[2] == 0 then diff = { 1e-12, 1e-12 } end
                    sum = cadd(sum, cdiv({ 1, 0 }, diff))
                end
            end
            local denom = { 1 - (ratio[1] * sum[1] - ratio[2] * sum[2]), -(ratio[1] * sum[2] + ratio[2] * sum[1]) }
            local w = cdiv(ratio, denom)
            if w[1] ~= w[1] then w = ratio end
            z[k] = { z[k][1] - w[1], z[k][2] - w[2] }
            local step = cabs(w) / math.max(1, cabs(z[k]))
            if step > maxStep then maxStep = step end
        end
        if maxStep < 1e-15 then break end
    end
    -- polish with Newton on the original polynomial
    for k = 1, m do
        for _ = 1, 3 do
            local p, d = evalWithDeriv(z[k])
            local w = cdiv(p, d)
            if w[1] == w[1] and cabs(w) < 1e-3 * math.max(1, cabs(z[k])) then
                z[k] = { z[k][1] - w[1], z[k][2] - w[2] }
            end
        end
        roots[#roots + 1] = z[k]
    end
    return roots
end

-- Quadrature ------------------------------------------------------------------

local GK_X = { 0.991455371120812639, 0.949107912342758525, 0.864864423359769073, 0.741531185599394440,
    0.586087235467691130, 0.405845151377397167, 0.207784955007898468, 0 }
local GK_WK = { 0.022935322010529225, 0.063092092629978553, 0.104790010322250184, 0.140653259715525919,
    0.169004726639267903, 0.190350578064785410, 0.204432940075298892, 0.209482141084727828 }
local GK_WG = { 0, 0.129484966168869693, 0, 0.279705391489276668, 0, 0.381830050505118945, 0,
    0.417959183673469388 }

local function gk15(f, a, b)
    local c, h = (a + b) / 2, (b - a) / 2
    local fc = f(c)
    local k = fc * GK_WK[8]
    local g = fc * GK_WG[8]
    for i = 1, 7 do
        local dx = h * GK_X[i]
        local f1, f2 = f(c - dx), f(c + dx)
        k = k + GK_WK[i] * (f1 + f2)
        g = g + GK_WG[i] * (f1 + f2)
    end
    return k * h, abs((k - g) * h)
end

-- Adaptive integral of a real function. Infinite limits use x = t/(1−t²).
-- Returns value, error estimate, ok (false when it did not converge or the
-- integrand was undefined).
function N.integrate(f, a, b, tol)
    tol = tol or 1e-10
    if a == b then return 0, 0, true end
    if a > b then
        local v, err, ok = N.integrate(f, b, a, tol)
        return -v, err, ok
    end
    local g = f
    if a == -huge or b == huge then
        local ta = a == -huge and -1 or nil
        local tb = b == huge and 1 or nil
        local function toT(x)
            -- inverse of x = t/(1-t^2) on (-1, 1)
            if x == 0 then return 0 end
            return (-1 + sqrt(1 + 4 * x * x)) / (2 * x)
        end
        ta = ta or toT(a)
        tb = tb or toT(b)
        g = function(t)
            local d = 1 - t * t
            if d <= 0 then return 0 end
            local x = t / d
            local v = f(x)
            return v * (1 + t * t) / (d * d)
        end
        a, b = ta, tb
    end
    local ok = true
    local evals = 0
    local function safe(x)
        evals = evals + 1
        local v = g(x)
        if v ~= v or v == huge or v == -huge then
            ok = false
            return 0
        end
        return v
    end
    local total, totalErr = 0, 0
    local stack = { { a, b, 0 } }
    while #stack > 0 do
        local seg = table.remove(stack)
        local v, err = gk15(safe, seg[1], seg[2])
        local width = seg[2] - seg[1]
        if err <= math.max(tol * abs(v), tol * 1e-3) * width / (b - a) * 10 or seg[3] >= 40 or evals > 200000 then
            if seg[3] >= 40 or evals > 200000 then
                if err > 1e-6 * math.max(1, abs(v)) then ok = false end
            end
            total = total + v
            totalErr = totalErr + err
        else
            local mid = (seg[1] + seg[2]) / 2
            stack[#stack + 1] = { seg[1], mid, seg[3] + 1 }
            stack[#stack + 1] = { mid, seg[2], seg[3] + 1 }
        end
    end
    return total, totalErr, ok
end

-- Root finding (Brent) -----------------------------------------------------------
-- f(a) and f(b) must have opposite signs (or one is zero).
function N.findRoot(f, a, b, tol)
    tol = tol or 1e-15
    local fa, fb = f(a), f(b)
    if fa == 0 then return a end
    if fb == 0 then return b end
    if fa ~= fa or fb ~= fb or (fa > 0) == (fb > 0) then return nil end
    local c, fc = a, fa
    local d = b - a
    local e = d
    for _ = 1, 200 do
        if (fb > 0) == (fc > 0) then
            c, fc = a, fa
            d = b - a
            e = d
        end
        if abs(fc) < abs(fb) then
            a, b, c = b, c, b
            fa, fb, fc = fb, fc, fb
        end
        local tol1 = 2 * 2.2e-16 * abs(b) + 0.5 * tol
        local xm = 0.5 * (c - b)
        if abs(xm) <= tol1 or fb == 0 then return b end
        if abs(e) >= tol1 and abs(fa) > abs(fb) then
            local s = fb / fa
            local p, q
            if a == c then
                p = 2 * xm * s
                q = 1 - s
            else
                local qq = fa / fc
                local r = fb / fc
                p = s * (2 * xm * qq * (qq - r) - (b - a) * (r - 1))
                q = (qq - 1) * (r - 1) * (s - 1)
            end
            if p > 0 then q = -q end
            p = abs(p)
            if 2 * p < math.min(3 * xm * q - abs(tol1 * q), abs(e * q)) then
                e = d
                d = p / q
            else
                d = xm
                e = d
            end
        else
            d = xm
            e = d
        end
        a, fa = b, fb
        if abs(d) > tol1 then
            b = b + d
        else
            b = b + (xm > 0 and tol1 or -tol1)
        end
        fb = f(b)
        if fb ~= fb then return nil end
    end
    return b
end

-- Local minimum of f on [a, b] (Brent's parabolic interpolation + golden section).
function N.minimize(f, a, b, tol)
    tol = tol or 1e-10
    local golden = 0.3819660112501051
    local x = a + golden * (b - a)
    local w, v = x, x
    local fx = f(x)
    local fw, fv = fx, fx
    local d, e = 0, 0
    for _ = 1, 200 do
        local xm = 0.5 * (a + b)
        local tol1 = tol * abs(x) + 1e-12
        local tol2 = 2 * tol1
        if abs(x - xm) <= tol2 - 0.5 * (b - a) then break end
        local useGolden = true
        if abs(e) > tol1 then
            local r = (x - w) * (fx - fv)
            local q = (x - v) * (fx - fw)
            local p = (x - v) * q - (x - w) * r
            q = 2 * (q - r)
            if q > 0 then p = -p end
            q = abs(q)
            local etemp = e
            e = d
            if not (abs(p) >= abs(0.5 * q * etemp) or p <= q * (a - x) or p >= q * (b - x)) then
                d = p / q
                local u = x + d
                if u - a < tol2 or b - u < tol2 then d = (xm - x >= 0) and tol1 or -tol1 end
                useGolden = false
            end
        end
        if useGolden then
            e = (x >= xm) and (a - x) or (b - x)
            d = golden * e
        end
        local u = (abs(d) >= tol1) and (x + d) or (x + ((d >= 0) and tol1 or -tol1))
        local fu = f(u)
        if fu ~= fu then fu = huge end
        if fu <= fx then
            if u >= x then a = x else b = x end
            v, w, x = w, x, u
            fv, fw, fx = fw, fx, fu
        else
            if u < x then a = u else b = u end
            if fu <= fw or w == x then
                v, w = w, u
                fv, fw = fw, fu
            elseif fu <= fv or v == x or v == w then
                v, fv = u, fu
            end
        end
    end
    return x, fx
end

-- All roots of a real function on [a, b]: sign changes on a grid refined by
-- Brent, plus touching roots found as minima of |f| that reach ~0.
function N.allRoots(f, a, b, n)
    n = n or 400
    local roots = {}
    local h = (b - a) / n
    local function add(r)
        for _, x in ipairs(roots) do
            if abs(x - r) <= 1e-9 * math.max(1, abs(r)) + h * 1e-6 then return end
        end
        roots[#roots + 1] = r
    end
    local prevX, prevY = a, f(a)
    if prevY == 0 then add(a) end
    for i = 1, n do
        local x = (i == n) and b or (a + i * h)
        local y = f(x)
        if y == 0 then
            add(x)
        elseif prevY == prevY and y == y and prevY ~= 0 and (prevY > 0) ~= (y > 0) then
            local r = N.findRoot(f, prevX, x)
            if r then
                -- reject sign changes across poles: |f| must be small near r
                local fr = f(r)
                if fr == fr and abs(fr) < 1e-6 * math.max(1, abs(prevY), abs(y)) then add(r) end
            end
        end
        prevX, prevY = x, y
    end
    -- touching roots (even multiplicity): local minima of |f|
    local g = function(x)
        local v = f(x)
        if v ~= v then return huge end
        return abs(v)
    end
    local ys = {}
    for i = 0, n do ys[i] = g(a + i * h) end
    for i = 1, n - 1 do
        if ys[i] <= ys[i - 1] and ys[i] <= ys[i + 1] and ys[i] < 1e-3 then
            local x, fx = N.minimize(g, a + (i - 1) * h, a + (i + 1) * h, 1e-12)
            if fx < 1e-10 * math.max(1, abs(x)) then add(x) end
        end
    end
    table.sort(roots)
    return roots
end

N.cpow = cpow
N.isReal = isReal

return N
