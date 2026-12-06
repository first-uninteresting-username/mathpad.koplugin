--[[
Arbitrary-precision integers.

A value is an immutable table {sign = -1|0|1, [1..n] = limbs} with limbs in
base 10^7, least significant first, and no leading zero limbs. Zero has
sign 0 and no limbs. Products of two limbs (< 10^14) and the sums used while
multiplying stay below 2^53, so plain Lua numbers hold them exactly.
]]

local floor = math.floor

local BASE = 10000000
local BASE_DIGITS = 7

local Int = {}
Int.__index = Int

local function make(sign, limbs)
    -- strip leading zero limbs
    local n = #limbs
    while n > 0 and limbs[n] == 0 do
        limbs[n] = nil
        n = n - 1
    end
    if n == 0 then sign = 0 end
    limbs.sign = sign
    return setmetatable(limbs, Int)
end

local function isInt(v)
    return getmetatable(v) == Int
end
Int.isInt = isInt

-- From a Lua number that holds an integer exactly.
local function fromNumber(x)
    assert(x == floor(x) and x > -2^53 and x < 2^53, "bigint: not an exact integer")
    local sign = 0
    if x > 0 then sign = 1 elseif x < 0 then sign = -1; x = -x end
    local limbs = {}
    while x > 0 do
        local q = floor(x / BASE)
        limbs[#limbs + 1] = x - q * BASE
        x = q
    end
    return make(sign, limbs)
end

-- From a string of decimal digits with an optional sign. Returns nil if malformed.
local function fromString(s)
    local sign, digits = s:match("^%s*([+-]?)(%d+)%s*$")
    if not digits then return nil end
    digits = digits:gsub("^0+", "")
    local limbs = {}
    local i = #digits
    while i >= 1 do
        local j = math.max(1, i - BASE_DIGITS + 1)
        limbs[#limbs + 1] = tonumber(digits:sub(j, i))
        i = j - 1
    end
    return make(sign == "-" and -1 or 1, limbs)
end

local function from(v)
    if isInt(v) then return v end
    if type(v) == "number" then return fromNumber(v) end
    if type(v) == "string" then return assert(fromString(v), "bigint: bad string") end
    error("bigint: cannot convert " .. type(v))
end
Int.from = from
Int.fromString = fromString
Int.fromNumber = fromNumber

local ZERO = make(0, {})
local ONE = fromNumber(1)
Int.ZERO = ZERO
Int.ONE = ONE

-- magnitude helpers (operate on limb arrays, ignore sign) -------------------

local function cmpAbs(a, b)
    local na, nb = #a, #b
    if na ~= nb then return na < nb and -1 or 1 end
    for i = na, 1, -1 do
        if a[i] ~= b[i] then return a[i] < b[i] and -1 or 1 end
    end
    return 0
end

local function addAbs(a, b)
    local r, carry = {}, 0
    local n = math.max(#a, #b)
    for i = 1, n do
        local s = (a[i] or 0) + (b[i] or 0) + carry
        if s >= BASE then
            r[i] = s - BASE
            carry = 1
        else
            r[i] = s
            carry = 0
        end
    end
    if carry > 0 then r[n + 1] = carry end
    return r
end

-- requires |a| >= |b|
local function subAbs(a, b)
    local r, borrow = {}, 0
    for i = 1, #a do
        local s = a[i] - (b[i] or 0) - borrow
        if s < 0 then
            r[i] = s + BASE
            borrow = 1
        else
            r[i] = s
            borrow = 0
        end
    end
    return r
end

local function mulAbs(a, b)
    local na, nb = #a, #b
    if na == 0 or nb == 0 then return {} end
    local r = {}
    for i = 1, na + nb do r[i] = 0 end
    for i = 1, na do
        local ai = a[i]
        if ai ~= 0 then
            local carry = 0
            for j = 1, nb do
                local cur = r[i + j - 1] + ai * b[j] + carry
                carry = floor(cur / BASE)
                r[i + j - 1] = cur - carry * BASE
            end
            local k = i + nb
            while carry > 0 do
                local cur = r[k] + carry
                carry = floor(cur / BASE)
                r[k] = cur - carry * BASE
                k = k + 1
            end
        end
    end
    return r
end

local function mulSmallAbs(a, m) -- 0 <= m < BASE
    local r, carry = {}, 0
    for i = 1, #a do
        local cur = a[i] * m + carry
        carry = floor(cur / BASE)
        r[i] = cur - carry * BASE
    end
    local k = #a + 1
    while carry > 0 do
        local q = floor(carry / BASE)
        r[k] = carry - q * BASE
        carry = q
        k = k + 1
    end
    return r
end

local function divSmallAbs(a, m) -- 0 < m < BASE; returns quotient limbs, remainder number
    local q, rem = {}, 0
    for i = #a, 1, -1 do
        local cur = rem * BASE + a[i]
        local d = floor(cur / m)
        q[i] = d
        rem = cur - d * m
    end
    return q, rem
end

local function copy(a)
    local r = {}
    for i = 1, #a do r[i] = a[i] end
    return r
end

local function strip(a)
    local n = #a
    while n > 0 and a[n] == 0 do
        a[n] = nil
        n = n - 1
    end
    return a
end

-- Approximate value of a limb array as a float (may lose precision).
local function approxAbs(a)
    local v = 0
    for i = #a, 1, -1 do v = v * BASE + a[i] end
    return v
end

-- Long division of magnitudes: returns quotient, remainder (limb arrays).
local function divmodAbs(a, b)
    if cmpAbs(a, b) < 0 then return {}, copy(a) end
    if #b == 1 then
        local q, r = divSmallAbs(a, b[1])
        return strip(q), r == 0 and {} or { r }
    end
    local q = {}
    local rem = {}
    -- leading part of the divisor as a float, for quotient digit estimates
    local nb = #b
    local btop = b[nb] * BASE + b[nb - 1] + (nb >= 3 and (b[nb - 2] + 1) / BASE or 0)
    for i = #a, 1, -1 do
        -- rem = rem * BASE + a[i]
        table.insert(rem, 1, a[i])
        strip(rem)
        local digit = 0
        if cmpAbs(rem, b) >= 0 then
            -- estimate from the top limbs; aligned so that it is the right magnitude
            local nr = #rem
            local rtop = rem[nr] * BASE + (rem[nr - 1] or 0) + ((rem[nr - 2] or 0)) / BASE
            if nr > nb then rtop = rtop * BASE end
            digit = floor(rtop / btop)
            if digit >= BASE then digit = BASE - 1 end
            if digit < 0 then digit = 0 end
            local prod = mulSmallAbs(b, digit)
            strip(prod)
            -- correct the estimate (it is very close)
            while cmpAbs(prod, rem) > 0 do
                digit = digit - 1
                prod = strip(subAbs(prod, b))
            end
            rem = strip(subAbs(rem, prod))
            while cmpAbs(rem, b) >= 0 do
                digit = digit + 1
                rem = strip(subAbs(rem, b))
            end
        end
        q[i] = digit
    end
    return strip(q), rem
end

-- public API -----------------------------------------------------------------

function Int.__eq(a, b)
    if a.sign ~= b.sign then return false end
    return cmpAbs(a, b) == 0
end

local function cmp(a, b)
    a, b = from(a), from(b)
    if a.sign ~= b.sign then return a.sign < b.sign and -1 or 1 end
    local c = cmpAbs(a, b)
    return a.sign >= 0 and c or -c
end
Int.cmp = cmp

function Int.__lt(a, b) return cmp(a, b) < 0 end
function Int.__le(a, b) return cmp(a, b) <= 0 end

local function neg(a)
    local r = copy(a)
    return make(-a.sign, r)
end
Int.neg = neg
Int.__unm = neg

local function abs(a)
    if a.sign >= 0 then return a end
    return neg(a)
end
Int.abs = abs

local function add(a, b)
    a, b = from(a), from(b)
    if a.sign == 0 then return b end
    if b.sign == 0 then return a end
    if a.sign == b.sign then
        return make(a.sign, addAbs(a, b))
    end
    local c = cmpAbs(a, b)
    if c == 0 then return ZERO end
    if c > 0 then return make(a.sign, subAbs(a, b)) end
    return make(b.sign, subAbs(b, a))
end
Int.add = add
Int.__add = add

local function sub(a, b)
    return add(a, neg(from(b)))
end
Int.sub = sub
Int.__sub = sub

local function mul(a, b)
    a, b = from(a), from(b)
    if a.sign == 0 or b.sign == 0 then return ZERO end
    return make(a.sign * b.sign, mulAbs(a, b))
end
Int.mul = mul
Int.__mul = mul

-- Truncated division: q = trunc(a/b), r = a - q*b (r has the sign of a).
local function divmodTrunc(a, b)
    a, b = from(a), from(b)
    assert(b.sign ~= 0, "division by zero")
    if a.sign == 0 then return ZERO, ZERO end
    local q, r = divmodAbs(a, b)
    return make(a.sign * b.sign, q), make(a.sign, r)
end
Int.divmodTrunc = divmodTrunc

-- Floor division: q = floor(a/b), r = a - q*b (r has the sign of b).
local function divmod(a, b)
    a, b = from(a), from(b)
    local q, r = divmodTrunc(a, b)
    if r.sign ~= 0 and r.sign ~= b.sign then
        q = sub(q, ONE)
        r = add(r, b)
    end
    return q, r
end
Int.divmod = divmod

function Int.__div(a, b)
    local q = divmod(a, b)
    return q
end
function Int.__mod(a, b)
    local _, r = divmod(a, b)
    return r
end

function Int.isZero(a) return a.sign == 0 end
function Int.isOne(a) return a.sign == 1 and #a == 1 and a[1] == 1 end
function Int.isNeg(a) return a.sign < 0 end
function Int.isEven(a) return a.sign == 0 or a[1] % 2 == 0 end

-- Value as a Lua number (exact when |a| < 2^53, rounded otherwise; may be inf).
function Int.toNumber(a)
    local v = approxAbs(a)
    return a.sign < 0 and -v or v
end

-- True when the value fits in a Lua number exactly.
function Int.fitsNumber(a)
    return #a <= 2 or (#a == 3 and a[3] < 90071) -- 2^53 ≈ 9.007e15
end

function Int.__tostring(a)
    if a.sign == 0 then return "0" end
    local parts = { tostring(a[#a]) }
    for i = #a - 1, 1, -1 do
        parts[#parts + 1] = string.format("%07d", a[i])
    end
    local s = table.concat(parts)
    if a.sign < 0 then s = "-" .. s end
    return s
end
Int.tostring = Int.__tostring

function Int.numDigits(a)
    if a.sign == 0 then return 1 end
    return (#a - 1) * BASE_DIGITS + #tostring(a[#a])
end

-- a^n for a non-negative Lua integer n.
function Int.pow(a, n)
    a = from(a)
    assert(n >= 0 and n == floor(n), "bigint pow: bad exponent")
    local result = ONE
    local base = a
    while n > 0 do
        if n % 2 == 1 then result = mul(result, base) end
        n = floor(n / 2)
        if n > 0 then base = mul(base, base) end
    end
    return result
end

function Int.gcd(a, b)
    a, b = abs(from(a)), abs(from(b))
    while b.sign ~= 0 do
        local _, r = divmodTrunc(a, b)
        a, b = b, r
    end
    return a
end

function Int.lcm(a, b)
    a, b = from(a), from(b)
    if a.sign == 0 or b.sign == 0 then return ZERO end
    local g = Int.gcd(a, b)
    return abs(mul(divmodTrunc(a, g), b))
end

-- Remainder of |a| divided by a small positive Lua integer m (< BASE).
function Int.modSmall(a, m)
    local _, r = divSmallAbs(a, m)
    return r
end

-- Floor of the k-th root of a non-negative integer (Newton's method).
function Int.iroot(a, k)
    a = from(a)
    assert(a.sign >= 0, "iroot of negative")
    if a.sign == 0 then return ZERO end
    if k == 1 then return a end
    -- initial guess from the float value, made sure to be >= the true root
    local approx = Int.toNumber(a)
    local x
    if approx < 1e300 then
        local g = math.floor(approx ^ (1 / k)) + 2
        x = from(g < 2^53 and g or 2^53 - 1)
        if g >= 2^53 then
            -- too big for a float guess: use 10^(ceil(digits/k))
            x = Int.pow(from(10), math.ceil(Int.numDigits(a) / k))
        end
    else
        x = Int.pow(from(10), math.ceil(Int.numDigits(a) / k))
    end
    -- make sure x^k >= a
    while cmp(Int.pow(x, k), a) < 0 do x = mul(x, 2) end
    local km1 = from(k - 1)
    local kk = from(k)
    while true do
        -- y = ((k-1)x + a / x^(k-1)) / k
        local y = divmodTrunc(add(mul(km1, x), (divmodTrunc(a, Int.pow(x, k - 1)))), kk)
        if cmp(y, x) >= 0 then break end
        x = y
    end
    return x
end

-- Small primes for trial division.
local small_primes = {}
do
    local limit = 1000
    local sieve = {}
    for i = 2, limit do
        if not sieve[i] then
            small_primes[#small_primes + 1] = i
            for j = i * i, limit, i do sieve[j] = true end
        end
    end
end
Int.small_primes = small_primes

-- Modular exponentiation with bigints.
local function powmod(b, e, m)
    local result = ONE
    b = select(2, divmod(b, m))
    while e.sign > 0 do
        if e[1] % 2 == 1 then
            result = select(2, divmod(mul(result, b), m))
        end
        e = divmodTrunc(e, from(2))
        if e.sign > 0 then b = select(2, divmod(mul(b, b), m)) end
    end
    return result
end
Int.powmod = powmod

-- Deterministic Miller–Rabin for n < 3.3e24, probabilistic (many bases) beyond.
function Int.isPrime(n)
    n = from(n)
    if n.sign <= 0 then return false end
    if Int.fitsNumber(n) and Int.toNumber(n) < 2 then return false end
    for _, p in ipairs(small_primes) do
        local pn = from(p)
        if n == pn then return true end
        if Int.modSmall(n, p) == 0 then return false end
    end
    if Int.fitsNumber(n) and Int.toNumber(n) < 1000 * 1000 then return true end
    local nm1 = sub(n, ONE)
    local d, s = nm1, 0
    local two = from(2)
    while d.sign > 0 and d[1] % 2 == 0 do
        d = divmodTrunc(d, two)
        s = s + 1
    end
    local bases = { 2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41 }
    for _, a in ipairs(bases) do
        local x = powmod(from(a), d, n)
        if not (x:isOne() or x == nm1) then
            local composite = true
            for _ = 1, s - 1 do
                x = select(2, divmod(mul(x, x), n))
                if x == nm1 then
                    composite = false
                    break
                end
            end
            if composite then return false end
        end
    end
    return true
end

-- Factor a positive integer by trial division (and Pollard rho for what is
-- left). Returns a sorted list of {prime, exponent}, and true when complete.
-- Gives up (returning the unfactored rest as one entry and false) when the
-- work budget runs out.
function Int.factor(n, budget)
    n = abs(from(n))
    budget = budget or 200000
    local factors = {}
    local function addFactor(p, e)
        for _, f in ipairs(factors) do
            if f[1] == p then
                f[2] = f[2] + e
                return
            end
        end
        factors[#factors + 1] = { p, e }
    end
    if n.sign == 0 or n:isOne() then return factors, true end
    for _, p in ipairs(small_primes) do
        if n:isOne() then break end
        local e = 0
        while Int.modSmall(n, p) == 0 do
            n = divmodTrunc(n, from(p))
            e = e + 1
        end
        if e > 0 then addFactor(from(p), e) end
    end
    local complete = true
    local pending = {}
    if not n:isOne() then pending[1] = n end
    local work = 0
    -- Pollard's rho (Brent variant is unnecessary for our sizes)
    local function rho(m)
        local c = 1
        while c < 20 do
            local x, y, d = from(2), from(2), ONE
            local cc = from(c)
            local f = function(v) return select(2, divmod(add(mul(v, v), cc), m)) end
            while d:isOne() do
                x = f(x)
                y = f(f(y))
                d = Int.gcd(abs(sub(x, y)), m)
                work = work + 1
                if work > budget then return nil end
            end
            if not (d == m) then return d end
            c = c + 1
        end
        return nil
    end
    while #pending > 0 do
        local m = table.remove(pending)
        if Int.isPrime(m) then
            addFactor(m, 1)
        else
            local d = rho(m)
            if not d then
                addFactor(m, 1)
                complete = false
            else
                pending[#pending + 1] = d
                pending[#pending + 1] = divmodTrunc(m, d)
            end
        end
    end
    table.sort(factors, function(a, b) return cmp(a[1], b[1]) < 0 end)
    return factors, complete
end

-- n! for a non-negative Lua integer.
function Int.factorial(n)
    local r = ONE
    for i = 2, n do r = mul(r, from(i)) end
    return r
end

return Int
