--[[
Exact rational numbers: immutable {n = Int, d = Int} with d > 0 and
gcd(n, d) = 1.
]]

local Int = require("mathpad.cas.bigint")

local Q = {}
Q.__index = Q

local function isQ(v) return getmetatable(v) == Q end
Q.isQ = isQ

local function raw(n, d)
    return setmetatable({ n = n, d = d }, Q)
end

-- Build n/d from Ints (or Lua integers), normalising sign and common factors.
local function new(n, d)
    n = Int.from(n)
    d = d and Int.from(d) or Int.ONE
    assert(not d:isZero(), "division by zero")
    if d:isNeg() then
        n, d = -n, -d
    end
    if d:isOne() then return raw(n, d) end
    local g = Int.gcd(n, d)
    if not g:isOne() then
        n = Int.divmodTrunc(n, g)
        d = Int.divmodTrunc(d, g)
    end
    return raw(n, d)
end
Q.new = new

local function from(v)
    if isQ(v) then return v end
    if Int.isInt(v) then return raw(v, Int.ONE) end
    if type(v) == "number" then return raw(Int.from(v), Int.ONE) end
    error("rational: cannot convert " .. tostring(v))
end
Q.from = from

-- Parse a decimal literal like "12", "0.25", "1.5e-3", ".5" exactly.
function Q.fromDecimal(s)
    local int, frac, exp = s:match("^(%d*)%.?(%d*)[eE]([+-]?%d+)$")
    if not int then
        int, frac = s:match("^(%d*)%.?(%d*)$")
        exp = "0"
    end
    if not int or (int == "" and frac == "") then return nil end
    local digits = (int or "") .. (frac or "")
    if digits == "" then digits = "0" end
    local n = Int.fromString(digits)
    local e = tonumber(exp) - #frac
    if e >= 0 then
        return new(n * Int.pow(10, e))
    else
        return new(n, Int.pow(10, -e))
    end
end

Q.ZERO = raw(Int.ZERO, Int.ONE)
Q.ONE = raw(Int.ONE, Int.ONE)
Q.MINUS_ONE = raw(Int.from(-1), Int.ONE)

function Q.isZero(a) return a.n:isZero() end
function Q.isOne(a) return a.n:isOne() and a.d:isOne() end
function Q.isInteger(a) return a.d:isOne() end
function Q.isNeg(a) return a.n:isNeg() end
function Q.sign(a) return a.n.sign end

function Q.__eq(a, b) return a.n == b.n and a.d == b.d end

function Q.add(a, b)
    a, b = from(a), from(b)
    if a.d:isOne() and b.d:isOne() then return raw(a.n + b.n, Int.ONE) end
    return new(a.n * b.d + b.n * a.d, a.d * b.d)
end
function Q.sub(a, b)
    a, b = from(a), from(b)
    return Q.add(a, raw(-b.n, b.d))
end
function Q.mul(a, b)
    a, b = from(a), from(b)
    if a.d:isOne() and b.d:isOne() then return raw(a.n * b.n, Int.ONE) end
    return new(a.n * b.n, a.d * b.d)
end
function Q.div(a, b)
    a, b = from(a), from(b)
    assert(not b.n:isZero(), "division by zero")
    return new(a.n * b.d, a.d * b.n)
end
function Q.neg(a) return raw(-a.n, a.d) end
function Q.abs(a) return a.n:isNeg() and raw(-a.n, a.d) or a end
function Q.inv(a)
    assert(not a.n:isZero(), "division by zero")
    return new(a.d, a.n)
end

Q.__add = Q.add
Q.__sub = Q.sub
Q.__mul = Q.mul
Q.__div = Q.div
Q.__unm = Q.neg

function Q.cmp(a, b)
    a, b = from(a), from(b)
    return Int.cmp(a.n * b.d, b.n * a.d)
end
function Q.__lt(a, b) return Q.cmp(a, b) < 0 end
function Q.__le(a, b) return Q.cmp(a, b) <= 0 end

-- a^k for a Lua integer k (negative allowed when a ~= 0).
function Q.pow(a, k)
    a = from(a)
    if k >= 0 then
        return raw(Int.pow(a.n, k), Int.pow(a.d, k))
    end
    assert(not a.n:isZero(), "division by zero")
    return new(Int.pow(a.d, -k), Int.pow(a.n, -k))
end

function Q.floor(a)
    local q = Int.divmod(a.n, a.d)
    return q
end

-- Nearest float.
function Q.toNumber(a)
    if a.d:isOne() then return a.n:toNumber() end
    local n, d = a.n:toNumber(), a.d:toNumber()
    if n ~= n or d ~= d or math.abs(n) == math.huge or d == math.huge then
        -- scale down both to keep them in float range
        local shift = math.max(a.n:numDigits(), a.d:numDigits()) - 300
        if shift > 0 then
            local p = Int.pow(10, shift)
            n = Int.divmodTrunc(a.n, p):toNumber()
            d = Int.divmodTrunc(a.d, p):toNumber()
            if d == 0 then return n >= 0 and math.huge or -math.huge end
        end
    end
    return n / d
end

function Q.__tostring(a)
    if a.d:isOne() then return tostring(a.n) end
    return tostring(a.n) .. "/" .. tostring(a.d)
end
Q.tostring = Q.__tostring

-- Exact rational from a float (every finite double is a dyadic rational).
function Q.fromFloat(x)
    assert(x == x and x ~= math.huge and x ~= -math.huge, "not a finite number")
    if x == math.floor(x) and math.abs(x) < 2^53 then return from(x) end
    local m, e = math.frexp(x) -- x = m * 2^e, 0.5 <= |m| < 1
    -- scale mantissa to an integer
    local mi = m * 2^53
    e = e - 53
    if e >= 0 then
        return new(Int.from(mi) * Int.pow(2, e))
    end
    return new(Int.from(mi), Int.pow(2, -e))
end

return Q
