--[[
Univariate polynomials with rational coefficients.

A polynomial is an array of rationals, p[1] = constant term, p[n+1] = the
coefficient of x^n, with no zero leading coefficient (the zero polynomial is
the empty array).

Factoring over Q: content, square-free decomposition (Yun), rational roots,
then factors of higher degree found from numerically computed complex roots
and confirmed by exact division. Every factor returned divides exactly, so a
result can only miss a factorisation, never be wrong.
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local Int = require("mathpad.cas.bigint")
local S = require("mathpad.cas.simplify")
local N = require("mathpad.cas.numeric")

local Poly = {}

local function trim(p)
    local n = #p
    while n > 0 and p[n]:isZero() do
        p[n] = nil
        n = n - 1
    end
    return p
end
Poly.trim = trim

function Poly.degree(p) return #p - 1 end
function Poly.lead(p) return p[#p] end
function Poly.isZero(p) return #p == 0 end

function Poly.copy(p)
    local r = {}
    for i, c in ipairs(p) do r[i] = c end
    return r
end

function Poly.add(a, b)
    local r = {}
    for i = 1, math.max(#a, #b) do r[i] = (a[i] or Q.ZERO) + (b[i] or Q.ZERO) end
    return trim(r)
end

function Poly.sub(a, b)
    local r = {}
    for i = 1, math.max(#a, #b) do r[i] = (a[i] or Q.ZERO) - (b[i] or Q.ZERO) end
    return trim(r)
end

function Poly.scale(a, c)
    local r = {}
    for i, v in ipairs(a) do r[i] = v * c end
    return trim(r)
end

function Poly.mul(a, b)
    if #a == 0 or #b == 0 then return {} end
    local r = {}
    for i = 1, #a + #b - 1 do r[i] = Q.ZERO end
    for i, x in ipairs(a) do
        if not x:isZero() then
            for j, y in ipairs(b) do
                r[i + j - 1] = r[i + j - 1] + x * y
            end
        end
    end
    return trim(r)
end

-- Quotient and remainder.
function Poly.divmod(a, b)
    assert(#b > 0, "polynomial division by zero")
    local r = Poly.copy(a)
    local q = {}
    local db = #b - 1
    local lb = b[#b]
    for i = 1, math.max(#a - #b + 1, 0) do q[i] = Q.ZERO end
    while #r >= #b do
        local shift = #r - #b
        local c = r[#r] / lb
        q[shift + 1] = c
        for i = 1, #b do
            r[shift + i] = r[shift + i] - c * b[i]
        end
        -- the leading term cancels exactly
        r[#r] = Q.ZERO
        trim(r)
        local _ = db
    end
    return trim(q), r
end

function Poly.monic(p)
    if #p == 0 then return p end
    return Poly.scale(p, Q.inv(p[#p]))
end

function Poly.gcd(a, b)
    while #b > 0 do
        local _, r = Poly.divmod(a, b)
        a, b = b, r
    end
    return Poly.monic(a)
end

function Poly.deriv(p)
    local r = {}
    for i = 2, #p do r[i - 1] = p[i] * Q.from(i - 1) end
    return trim(r)
end

function Poly.eval(p, x)
    local r = Q.ZERO
    for i = #p, 1, -1 do r = r * x + p[i] end
    return r
end

function Poly.evalFloat(p, x)
    local r = 0
    for i = #p, 1, -1 do r = r * x + p[i]:toNumber() end
    return r
end

function Poly.equal(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if not (a[i] == b[i]) then return false end
    end
    return true
end

-- Content (positive rational) and primitive part with integer coefficients.
function Poly.primitive(p)
    if #p == 0 then return Q.ONE, p end
    local lcmD = Int.ONE
    for _, c in ipairs(p) do lcmD = Int.lcm(lcmD, c.d) end
    local g = Int.ZERO
    for _, c in ipairs(p) do
        local v = (c * Q.from(lcmD)).n
        g = Int.gcd(g, v)
    end
    local content = Q.new(g, lcmD)
    if p[#p]:isNeg() then content = Q.neg(content) end
    return content, Poly.scale(p, Q.inv(content))
end

-- Square-free decomposition (Yun): returns {{factor, multiplicity}, ...} of
-- monic factors whose product times lead(p) is p.
function Poly.squarefree(p)
    local result = {}
    if #p <= 2 then
        if #p == 2 then result[1] = { Poly.monic(p), 1 } end
        return result
    end
    local f = Poly.monic(p)
    local df = Poly.deriv(f)
    local a = Poly.gcd(f, df)
    local b = Poly.divmod(f, a)
    local c = Poly.divmod(df, a)
    local d = Poly.sub(c, Poly.deriv(b))
    local i = 1
    while #b > 1 do
        local g = Poly.gcd(b, d)
        if #g > 1 then result[#result + 1] = { g, i } end
        b = Poly.divmod(b, g)
        c = Poly.divmod(d, g)
        d = Poly.sub(c, Poly.deriv(b))
        i = i + 1
        if i > 1000 then break end
    end
    return result
end

-- Positive divisors of a non-zero Int (nil if there would be too many or the
-- number cannot be fully factored quickly).
local function divisors(n, limit)
    n = Int.abs(n)
    local factors, complete = Int.factor(n, 20000)
    if not complete then return nil end
    local count = 1
    for _, pe in ipairs(factors) do count = count * (pe[2] + 1) end
    if count > (limit or 4000) then return nil end
    local divs = { Int.ONE }
    for _, pe in ipairs(factors) do
        local current = #divs
        local pk = Int.ONE
        for _ = 1, pe[2] do
            pk = pk * pe[1]
            for i = 1, current do divs[#divs + 1] = divs[i] * pk end
        end
    end
    return divs
end

-- Rational roots of p (each once). Uses the rational root theorem on the
-- primitive integer polynomial; skips candidates that cannot be roots by a
-- quick float check.
function Poly.rationalRoots(p)
    local roots = {}
    if #p <= 1 then return roots end
    local _, prim = Poly.primitive(p)
    -- zero root
    local low = 1
    while low <= #prim and prim[low]:isZero() do low = low + 1 end
    if low > 1 then roots[#roots + 1] = Q.ZERO end
    local a0 = prim[low].n
    local an = prim[#prim].n
    if low == #prim then return roots end
    local pd = divisors(a0)
    local qd = divisors(an)
    if not pd or not qd or #pd * #qd > 40000 then
        -- too many candidates: test rationals close to the numeric real roots
        local coeffs = {}
        for i, c in ipairs(prim) do coeffs[i] = c:toNumber() end
        for _, z in ipairs(N.polyRoots(coeffs)) do
            if math.abs(z[2]) < 1e-6 * math.max(1, math.abs(z[1])) then
                for _, den in ipairs(qd or { Int.ONE }) do
                    local dn = den:toNumber()
                    local nearest = math.floor(z[1] * dn + 0.5)
                    if math.abs(nearest) < 2^53 then
                        local cand = Q.new(Int.from(nearest), den)
                        if Poly.eval(prim, cand):isZero() then
                            local dup = false
                            for _, r in ipairs(roots) do if r == cand then dup = true end end
                            if not dup then roots[#roots + 1] = cand end
                        end
                    end
                end
            end
        end
        return roots
    end
    for _, num in ipairs(pd) do
        for _, den in ipairs(qd) do
            if Int.gcd(num, den):isOne() then
                for _, s in ipairs({ 1, -1 }) do
                    local cand = Q.new(s == 1 and num or -num, den)
                    local fv = Poly.evalFloat(prim, cand:toNumber())
                    -- cheap float filter, then exact check
                    local scale = 0
                    for _, c in ipairs(prim) do scale = scale + math.abs(c:toNumber()) end
                    local cx = math.abs(cand:toNumber())
                    scale = scale * math.max(1, cx) ^ (#prim - 1)
                    if fv ~= fv or math.abs(fv) <= 1e-6 * scale then
                        if Poly.eval(prim, cand):isZero() then
                            roots[#roots + 1] = cand
                        end
                    end
                end
            end
        end
    end
    return roots
end

-- Try to split an integer-primitive square-free polynomial without rational
-- roots into factors of degree k ≥ 2, using numeric roots: products of k
-- roots give candidate factors, rounded and checked by exact division.
local function splitByRoots(p)
    local deg = #p - 1
    if deg < 4 or deg > 12 then return nil end
    local coeffs = {}
    for i, c in ipairs(p) do coeffs[i] = c:toNumber() end
    local roots = N.polyRoots(coeffs)
    if #roots ~= deg then return nil end
    local lead = p[#p].n
    local leadDivs = divisors(lead, 200) or { Int.ONE }
    local budget = 20000
    for k = 2, math.floor(deg / 2) do
        -- iterate over k-subsets of roots
        local idx = {}
        for i = 1, k do idx[i] = i end
        while true do
            budget = budget - 1
            if budget < 0 then return nil end
            -- polynomial with these roots (monic, complex)
            local poly = { { 1, 0 } }
            for _, ri in ipairs(idx) do
                local r = roots[ri]
                local nextP = {}
                for i = 1, #poly + 1 do nextP[i] = { 0, 0 } end
                for i, c in ipairs(poly) do
                    -- multiply by (x - r)
                    nextP[i + 1] = N.cadd(nextP[i + 1], c)
                    nextP[i] = N.cadd(nextP[i], N.cmul(c, { -r[1], -r[2] }))
                end
                poly = nextP
            end
            local realOK = true
            for _, c in ipairs(poly) do
                if math.abs(c[2]) > 1e-6 * math.max(1, math.abs(c[1])) then realOK = false break end
            end
            if realOK then
                for _, ld in ipairs(leadDivs) do
                    local l = ld:toNumber()
                    local cand = {}
                    local good = true
                    for i, c in ipairs(poly) do
                        local v = c[1] * l
                        local rv = math.floor(v + 0.5)
                        if math.abs(v - rv) > 1e-4 * math.max(1, math.abs(v)) or math.abs(rv) >= 2^53 then
                            good = false
                            break
                        end
                        cand[i] = Q.from(rv)
                    end
                    if good then
                        trim(cand)
                        if #cand == k + 1 then
                            local quo, rem = Poly.divmod(p, cand)
                            if #rem == 0 then return cand, quo end
                        end
                    end
                end
            end
            -- next subset
            local i = k
            while i >= 1 and idx[i] == deg - k + i do i = i - 1 end
            if i < 1 then break end
            idx[i] = idx[i] + 1
            for j = i + 1, k do idx[j] = idx[j - 1] + 1 end
        end
    end
    return nil
end

-- Factor over Q. Returns content (Q) and a list of {poly (primitive, integer
-- coefficients, positive lead), multiplicity}.
function Poly.factor(p)
    if #p == 0 then return Q.ZERO, {} end
    local content, prim = Poly.primitive(p)
    if #prim == 1 then return content * prim[1], {} end
    local out = {}
    local function addFactor(f, m)
        local _, pf = Poly.primitive(f)
        for _, entry in ipairs(out) do
            if Poly.equal(entry[1], pf) then
                entry[2] = entry[2] + m
                return
            end
        end
        out[#out + 1] = { pf, m }
    end
    for _, sf in ipairs(Poly.squarefree(prim)) do
        local f, m = sf[1], sf[2]
        local _, rest = Poly.primitive(f)
        for _, r in ipairs(Poly.rationalRoots(rest)) do
            -- factor (d·x − n)
            local lin = { Q.from(Q.neg(Q.from(r.n))), Q.from(r.d) }
            local quo, rem = Poly.divmod(rest, lin)
            if #rem == 0 then
                addFactor(lin, m)
                rest = quo
            end
        end
        local _, restPrim = Poly.primitive(rest)
        rest = restPrim
        local pending = { rest }
        while #pending > 0 do
            local g = table.remove(pending)
            if #g > 1 then
                local a, b = splitByRoots(g)
                if a then
                    pending[#pending + 1] = a
                    pending[#pending + 1] = b
                else
                    addFactor(g, m)
                end
            end
        end
    end
    -- content: p = content · prim, and prim = lead-adjusted product of factors
    local product = { Q.ONE }
    for _, entry in ipairs(out) do
        for _ = 1, entry[2] do product = Poly.mul(product, entry[1]) end
    end
    local adjust = prim[#prim] / product[#product]
    content = content * adjust
    table.sort(out, function(a, b)
        if #a[1] ~= #b[1] then return #a[1] < #b[1] end
        for i = #a[1], 1, -1 do
            local c = Q.cmp(a[1][i], b[1][i])
            if c ~= 0 then return c < 0 end
        end
        return false
    end)
    return content, out
end

-- Conversion to and from expressions -------------------------------------------

-- Rebuild an expression c0 + c1·x + ... (canonical).
function Poly.toExpr(p, x)
    local terms = {}
    for i, c in ipairs(p) do
        if not c:isZero() then
            terms[#terms + 1] = S.mul({ E.num(c), S.pow(x, E.num(i - 1)) })
        end
    end
    return S.add(terms)
end

-- Collect an expanded expression as a polynomial in x with expression
-- coefficients. Returns array of coefficient expressions (index i ↔ x^(i-1)),
-- or nil if e is not a polynomial in x.
function Poly.coefficients(expanded, x)
    local name = x.name
    local coeffs = {}
    local maxDeg = 0
    local terms = expanded.k == "add" and expanded.args or { expanded }
    for _, t in ipairs(terms) do
        local deg = 0
        local rest = {}
        local factors = t.k == "mul" and t.args or { t }
        for _, f in ipairs(factors) do
            if f.k == "sym" and f.name == name then
                deg = deg + 1
            elseif f.k == "pow" and f.args[1].k == "sym" and f.args[1].name == name then
                local ex = f.args[2]
                if not (ex.k == "num" and ex.v:isInteger() and not ex.v:isNeg()) then return nil end
                local n = ex.v:toNumber()
                if n > 10000 then return nil end
                deg = deg + n
            else
                if E.has(f, name) then return nil end
                rest[#rest + 1] = f
            end
        end
        local c = #rest == 0 and E.ONE or (#rest == 1 and rest[1] or S.mul(rest))
        coeffs[deg + 1] = coeffs[deg + 1] and S.add({ coeffs[deg + 1], c }) or c
        if deg > maxDeg then maxDeg = deg end
    end
    for i = 1, maxDeg + 1 do coeffs[i] = coeffs[i] or E.ZERO end
    -- trim zero leading coefficients
    local n = maxDeg + 1
    while n > 1 and E.isZero(coeffs[n]) do
        coeffs[n] = nil
        n = n - 1
    end
    return coeffs
end

-- As above, but all coefficients must be exact rationals. Returns Poly or nil.
function Poly.fromExpanded(expanded, x)
    local coeffs = Poly.coefficients(expanded, x)
    if not coeffs then return nil end
    local p = {}
    for i, c in ipairs(coeffs) do
        if c.k ~= "num" then return nil end
        p[i] = c.v
    end
    return trim(p)
end

return Poly
