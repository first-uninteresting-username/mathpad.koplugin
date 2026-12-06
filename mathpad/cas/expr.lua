--[[
Expression trees.

Every node is an immutable table with a kind `k`:
  num   v = rational (exact)            flt  v = Lua number (approximate)
  sym   name = "x", "pi", "e", "i", "inf"
  add   args = {terms...}               mul  args = {factors...}
  pow   args = {base, exponent}
  fn    name = "sin", args = {...}      eq   args = {lhs, rhs}
  list  args = {items...}               mat  args = {row lists...}
  str   v = text (for boolean/text results)

Constructors here do not simplify; use cas.simplify for canonical forms.
Nodes get a structural key (a string) on demand; equal keys mean equal trees.
]]

local Q = require("mathpad.cas.rational")

local E = {}

local function node(t)
    return t
end

function E.num(v)
    return node{ k = "num", v = Q.from(v) }
end
function E.flt(v)
    return node{ k = "flt", v = v }
end
function E.sym(name)
    return node{ k = "sym", name = name }
end
function E.add(args) return node{ k = "add", args = args } end
function E.mul(args) return node{ k = "mul", args = args } end
function E.pow(b, x) return node{ k = "pow", args = { b, x } } end
function E.fn(name, args) return node{ k = "fn", name = name, args = args } end
function E.eq(a, b) return node{ k = "eq", args = { a, b } } end
function E.list(items) return node{ k = "list", args = items } end
function E.mat(rows) return node{ k = "mat", args = rows } end
function E.str(s) return node{ k = "str", v = s } end

E.ZERO = E.num(0)
E.ONE = E.num(1)
E.MINUS_ONE = E.num(-1)
E.TWO = E.num(2)
E.HALF = E.num(Q.new(1, 2))
E.PI = E.sym("pi")
E.EULER = E.sym("e")
E.I = E.sym("i")
E.INF = E.sym("inf")

-- Names that are constants, not variables.
E.CONSTANTS = { pi = true, e = true, i = true, inf = true, undefined = true }

-- Structural key -----------------------------------------------------------

local function fmtFloat(v)
    return string.format("%.17g", v)
end

local key
key = function(e)
    local cached = e.key
    if cached then return cached end
    local k = e.k
    local s
    if k == "num" then
        s = "#" .. tostring(e.v)
    elseif k == "flt" then
        s = "~" .. fmtFloat(e.v)
    elseif k == "sym" then
        s = "$" .. e.name
    elseif k == "str" then
        s = "\"" .. e.v .. "\""
    else
        local parts = {}
        for i, a in ipairs(e.args) do parts[i] = key(a) end
        local head = k
        if k == "fn" then head = "@" .. e.name end
        s = head .. "(" .. table.concat(parts, ",") .. ")"
    end
    e.key = s
    return s
end
E.key = key

function E.equal(a, b)
    if a == b then return true end
    return key(a) == key(b)
end

-- Predicates --------------------------------------------------------------------

function E.isNum(e) return e.k == "num" end
function E.isNumeric(e) return e.k == "num" or e.k == "flt" end
function E.isZero(e)
    return (e.k == "num" and e.v:isZero()) or (e.k == "flt" and e.v == 0)
end
function E.isOne(e)
    return (e.k == "num" and e.v:isOne()) or (e.k == "flt" and e.v == 1)
end
function E.isInteger(e) return e.k == "num" and e.v:isInteger() end
function E.isSym(e, name) return e.k == "sym" and (name == nil or e.name == name) end
function E.isNegNum(e)
    return (e.k == "num" and e.v:isNeg()) or (e.k == "flt" and e.v < 0)
end

-- Numeric value of a num/flt node as a float.
function E.toFloat(e)
    if e.k == "num" then return e.v:toNumber() end
    if e.k == "flt" then return e.v end
    return nil
end

-- Does e contain the symbol `name` (or any of a set of names)?
local function has(e, name)
    if e.k == "sym" then return e.name == name end
    if e.args then
        for _, a in ipairs(e.args) do
            if has(a, name) then return true end
        end
    end
    return false
end
E.has = has

function E.freeOf(e, name) return not has(e, name) end

-- Does e contain any float?
local function hasFloat(e)
    if e.k == "flt" then return true end
    if e.args then
        for _, a in ipairs(e.args) do
            if hasFloat(a) then return true end
        end
    end
    return false
end
E.hasFloat = hasFloat

-- Variables (non-constant symbols) in e, sorted.
function E.variables(e)
    local seen, list = {}, {}
    local function walk(n)
        if n.k == "sym" then
            if not E.CONSTANTS[n.name] and not seen[n.name] then
                seen[n.name] = true
                list[#list + 1] = n.name
            end
        elseif n.args then
            for _, a in ipairs(n.args) do walk(a) end
        end
    end
    walk(e)
    table.sort(list)
    return list
end

-- Base and exponent of e viewed as a power.
function E.base(e)
    if e.k == "pow" then return e.args[1] end
    return e
end
function E.exponent(e)
    if e.k == "pow" then return e.args[2] end
    return E.ONE
end

-- Substitute: replace every subtree equal to `from` by `to` (no simplification).
function E.subst(e, from, to)
    local fk = key(from)
    local function walk(n)
        if key(n) == fk then return to end
        if not n.args then return n end
        local changed = false
        local args = {}
        for i, a in ipairs(n.args) do
            args[i] = walk(a)
            if args[i] ~= a then changed = true end
        end
        if not changed then return n end
        local copy = {}
        for kk, v in pairs(n) do copy[kk] = v end
        copy.args = args
        copy.key = nil
        return copy
    end
    return walk(e)
end

-- Rebuild a node with new arguments (same kind and name, no simplification).
function E.withArgs(e, args)
    local copy = {}
    for kk, v in pairs(e) do copy[kk] = v end
    copy.args = args
    copy.key = nil
    return copy
end

-- Size of the tree (number of nodes), used to compare candidate forms.
local function size(e)
    local n = 1
    if e.k == "num" then
        n = n + math.floor((#tostring(e.v)) / 4)
    end
    if e.args then
        for _, a in ipairs(e.args) do n = n + size(a) end
    end
    return n
end
E.size = size

-- Canonical ordering of the operands of sums and products: numbers first,
-- everything else by structural key. Any deterministic total order gives
-- canonical forms; the printer chooses a readable order for display.
-------------------------------------------------------------------------------

local function before(a, b)
    local na, nb = a.k == "num" or a.k == "flt", b.k == "num" or b.k == "flt"
    if na ~= nb then return na end
    return key(a) < key(b)
end
E.before = before

function E.sortArgs(args)
    table.sort(args, before)
    return args
end

return E
