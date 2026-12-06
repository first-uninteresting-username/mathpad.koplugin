-- Property tests: random expressions keep their numeric value through
-- simplify, expand, factor, together, and print → parse round trips.
-- usage: luajit spec/fuzz_simplify.lua [seed] [count]
package.path = "./?.lua;" .. package.path
local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local S = require("mathpad.cas.simplify")
local A = require("mathpad.cas.algebra")
local P = require("mathpad.cas.parser")
local N = require("mathpad.cas.numeric")
local Pr = require("mathpad.cas.printer")
local Errors = require("mathpad.cas.errors")
require("mathpad.cas.matrix")

local seed = tonumber(arg[1]) or 1
local count = tonumber(arg[2]) or 2000
math.randomseed(seed)
local R = math.random

local function leaf()
  local r = R()
  if r < 0.3 then return E.num(R(-5, 9)) end
  if r < 0.4 then return E.num(Q.new(R(-7, 7), R(1, 6))) end
  if r < 0.7 then return E.sym("x") end
  if r < 0.82 then return E.sym("y") end
  if r < 0.88 then return E.sym("pi") end
  if r < 0.92 then return E.sym("e") end
  if r < 0.96 then return E.pow(E.num(R(2, 12)), E.num(Q.new(1, R(2, 3)))) end
  return E.sym("i")
end

local FUNS = { "sin", "cos", "ln", "abs", "atan", "exp" }
local function gen(d)
  if d <= 0 or R() < 0.25 then return leaf() end
  local r = R()
  if r < 0.3 then
    local n = R(2, 3)
    local t = {}
    for i = 1, n do t[i] = gen(d - 1) end
    return E.add(t)
  elseif r < 0.55 then
    local n = R(2, 3)
    local t = {}
    for i = 1, n do t[i] = gen(d - 1) end
    return E.mul(t)
  elseif r < 0.62 then
    return E.mul({ gen(d - 1), E.pow(gen(d - 1), E.MINUS_ONE) })
  elseif r < 0.82 then
    local exps = { E.num(2), E.num(3), E.num(-1), E.num(-2), E.num(Q.new(1, 2)), E.num(Q.new(1, 3)), E.num(4), E.num(0), E.num(Q.new(3, 2)) }
    return E.pow(gen(d - 1), exps[R(1, #exps)])
  else
    return E.fn(FUNS[R(1, #FUNS)], { gen(d - 1) })
  end
end

local POINTS = { { x = 0.7, y = 1.3 }, { x = -1.1, y = 0.4 }, { x = 2.3, y = -0.9 }, { x = -0.35, y = -2.1 },
  { x = 1.9, y = 3.1 }, { x = 0.45, y = -1.7 }, { x = -2.6, y = 2.2 } }

-- raw evaluation: exp is not in N.FUNCS, map it
local function rawEval(e, env)
  local function conv(n)
    if n.k == "fn" and n.name == "exp" then return E.pow(E.sym("e"), conv(n.args[1])) end
    if not n.args then return n end
    local a = {}
    for i, v in ipairs(n.args) do a[i] = conv(v) end
    return E.withArgs(n, a)
  end
  return N.eval(conv(e), env)
end

local function close(a, b, scale)
  if a[1] ~= a[1] or a[2] ~= a[2] or b[1] ~= b[1] or b[2] ~= b[2] then return nil end
  for _, v in ipairs({ a[1], a[2], b[1], b[2] }) do
    if v == math.huge or v == -math.huge then return nil end
  end
  local ma = math.max(math.abs(a[1]), math.abs(a[2]), math.abs(b[1]), math.abs(b[2]), scale or 0)
  if ma > 1e8 or ma == math.huge then return nil end
  local d = math.abs(a[1] - b[1]) + math.abs(a[2] - b[2])
  return d <= 1e-7 * math.max(1, ma)
end

-- Magnitude with every sum replaced by the sum of absolute values: the
-- scale of floating-point cancellation errors.
local function termScale(e, env)
  local function absEval(n)
    if n.k == "add" then
      local s = 0
      for _, t in ipairs(n.args) do s = s + absEval(t) end
      return s
    end
    if n.k == "mul" then
      local p = 1
      for _, t in ipairs(n.args) do p = p * absEval(t) end
      return p
    end
    if n.k == "pow" and n.args[2].k == "num" and n.args[2].v:isInteger() and not n.args[2].v:isNeg() then
      return absEval(n.args[1]) ^ n.args[2].v:toNumber()
    end
    local ok, v = pcall(N.eval, n, env)
    if ok and v[1] == v[1] and v[2] == v[2] then return N.cabs(v) end
    return 0
  end
  return absEval(e)
end

-- Do e1 and e2 agree where both are defined? A single mismatching point
-- can be floating-point noise (cancellation, a branch cut hit by rounding,
-- cos of a huge argument); a real error shows at two or more points.
local function agree(e1, e2, raw1)
  local checked, bad, first = 0, 0, nil
  for _, pt in ipairs(POINTS) do
    local ok1, v1 = pcall(raw1 and rawEval or N.eval, e1, pt)
    local ok2, v2 = pcall(N.eval, e2, pt)
    if ok1 and ok2 then
      local c = close(v1, v2, math.max(termScale(e2, pt), termScale(e1, pt)))
      if c == false then
        bad = bad + 1
        first = first or { pt, v1, v2 }
      end
      if c then checked = checked + 1 end
    end
  end
  if bad >= 2 then return false, first[1], first[2], first[3] end
  return true, checked
end

local failures, tested, skipped = 0, 0, 0
local function report(kind, input, out, pt, v1, v2)
  failures = failures + 1
  if failures <= 25 then
    print(string.format("FAIL %s\n  in : %s\n  out: %s\n  at x=%s y=%s: %s%+gi vs %s%+gi", kind,
      Pr.linear(input), Pr.linear(out), pt.x, pt.y, v1[1], v1[2], v2[1], v2[2]))
  end
end

for n = 1, count do
  local raw = gen(4)
  local ok, simp = pcall(S.simplify, raw)
  if not ok then
    if not Errors.is(simp) then
      failures = failures + 1
      print("CRASH simplify: " .. tostring(simp) .. "\n  in: " .. Pr.linear(raw))
    end
    skipped = skipped + 1
  else
    tested = tested + 1
    local good, pt, v1, v2 = agree(raw, simp, true)
    if not good then report("simplify", raw, simp, pt, v1, v2) end
    for _, tr in ipairs({ { "expand", A.expand }, { "together", A.together }, { "factor", A.factor },
                          { "simplify+", A.simplify }, { "cancel", A.cancel } }) do
      local okT, out = pcall(tr[2], simp)
      if not okT then
        if not Errors.is(out) then
          failures = failures + 1
          print("CRASH " .. tr[1] .. ": " .. tostring(out) .. "\n  in: " .. Pr.linear(simp))
        end
      else
        local g2, p2, a1, a2 = agree(simp, out, false)
        if not g2 then report(tr[1], simp, out, p2, a1, a2) end
      end
    end
    -- print → parse round trip
    local text = Pr.linear(simp)
    local okP, back = pcall(function() return S.simplify(P.parse(text)) end)
    if not okP then
      failures = failures + 1
      print("ROUNDTRIP parse error: " .. text .. " :: " .. Errors.message(back))
    elseif E.key(back) ~= E.key(simp) then
      local g3, p3, a1, a2 = agree(simp, back, false)
      if not g3 then
        report("roundtrip", simp, back, p3, a1, a2)
      end
    end
  end
end
print(string.format("seed %d: tested %d, skipped %d (errors raised), failures %d", seed, tested, skipped, failures))
