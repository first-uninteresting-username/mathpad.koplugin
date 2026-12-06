-- Emits random bigint operations and results; spec/check_bigint.py verifies them.
package.path = "./?.lua;" .. package.path
local Int = require("mathpad.cas.bigint")
math.randomseed(tonumber(arg[1]) or 1)
local function rnd()
  local len = math.random(1, 60)
  local t = {}
  for i = 1, len do t[i] = tostring(math.random(0, 9)) end
  if math.random() < 0.3 then -- runs of 9s and 0s stress carries
    for i = 1, len do t[i] = math.random() < 0.5 and "9" or "0" end
  end
  local s = table.concat(t):gsub("^0+", "")
  if s == "" then s = "0" end
  if math.random() < 0.5 then s = "-" .. s end
  return s
end
for _ = 1, 3000 do
  local a, b = rnd(), rnd()
  local A, B = Int.from(a), Int.from(b)
  local line = { a, b, tostring(A + B), tostring(A - B), tostring(A * B), tostring(Int.cmp(A, B)) }
  if not B:isZero() then
    local q, r = Int.divmod(A, B)
    local tq, tr = Int.divmodTrunc(A, B)
    line[#line+1] = tostring(q); line[#line+1] = tostring(r)
    line[#line+1] = tostring(tq); line[#line+1] = tostring(tr)
  else
    for _ = 1, 4 do line[#line+1] = "-" end
  end
  line[#line+1] = tostring(Int.gcd(A, B))
  line[#line+1] = tostring(Int.iroot(Int.abs(A), 2))
  line[#line+1] = tostring(Int.iroot(Int.abs(A), 3))
  print(table.concat(line, " "))
end
-- primes / factor
for _ = 1, 300 do
  local n = math.random(2, 2^40)
  local f = Int.factor(Int.from(n))
  local parts = {}
  for _, pe in ipairs(f) do parts[#parts+1] = tostring(pe[1]) .. "^" .. pe[2] end
  print("F", n, tostring(Int.isPrime(Int.from(n))), table.concat(parts, "*"))
end
