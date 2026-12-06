-- Prints "input ⟶ output" for a fixed list of calculator lines; spec/run.sh
-- compares it with spec/golden.txt. Regenerate after an intended change:
--   luajit spec/golden_gen.lua > spec/golden.txt   (and review the diff)
package.path = "./?.lua;" .. package.path
local Session = require("mathpad.cas.session")
local Pr = require("mathpad.cas.printer")
local s = Session.new()
local lines = {
 "diff(x^3*sin(x), x)", "diff(e^(2x))", "diff(ln(x^2+1))", "diff(sqrt(x))", "diff(x^x)", "diff(tan(x))", "diff(atan(x))", "diff(sin(x),x,2)",
 "integrate(x^2)", "integrate(x^2, x, 0, 1)", "integrate(sin(x), x, 0, pi)", "integrate(1/x)", "integrate(x*e^x)", "integrate(ln(x))",
 "integrate(1/(1+x^2))", "integrate(1/(x^2-1))", "integrate(x*sin(x))", "integrate(sin(x)^2)", "integrate(2x*cos(x^2))", "integrate(e^x*sin(x))",
 "integrate(1/sqrt(1-x^2))", "integrate(sqrt(1-x^2))", "integrate(tan(x))", "integrate(x/(x^2+1))", "integrate(1/(x^2+2x+5))", "integrate(e^(-x^2))",
 "integrate(e^(-x^2), x, -inf, inf)", "integrate(1/x^2, x, 1, inf)", "integrate(1/x, x, -1, 1)", "integrate(x^3*e^(x^2))", "integrate(sec(x)^2)",
 "integrate((x^3+1)/(x^2-4))", "integrate(sin(x)*cos(x))", "integrate(cos(x)^3)", "integrate(atan(x))", "integrate(x^2*ln(x))",
 "limit(sin(x)/x, x, 0)", "limit((1-cos(x))/x^2, x, 0)", "limit(1/x, x, 0)", "limit(1/x, x, 0, 1)", "limit((1+1/n)^n, n, inf)", "limit(x*ln(x), x, 0, 1)",
 "limit((x^2-1)/(x-1), x, 1)", "limit(e^x/x^2, x, inf)", "limit(sqrt(x^2+x)-x, x, inf)", "limit(x^2, x, 3)",
 "taylor(e^x, x, 0, 4)", "taylor(sin(x), x, 0, 7)", "taylor(ln(x), x, 1, 3)",
 "solve(x^2=2)", "solve(x^2-5x+6=0)", "solve(2x+3=7)", "solve(x^3-6x^2+11x-6)", "solve(x^2+1=0)", "solve(e^x=5)", "solve(sin(x)=1/2)",
 "solve(sqrt(x)=x-2)", "solve(x^3-2=0)", "solve(x^4-5x^2+4=0)", "solve(e^(2x)-3e^x+2=0)", "solve(ln(x)=2)", "solve(a*x+b=0, x)",
 "solve(x^2+b*x+c=0, x)", "solve({x+y=3, x-y=1}, {x,y})", "solve({2x+3y=5, 4x+6y=10}, {x,y})", "solve(x^5-x-1)", "solve(abs(x-1)=3)", "solve(1/x=2)",
 "solve(cos(x)=x)", "solve((x-1)/(x-1)=1)", "nsolve(cos(x)=x, x, 1)",
 "sum(k, k, 1, n)", "sum(k^2, k, 1, 10)", "sum(1/2^k, k, 0, inf)", "sum(k^3, k, 1, n)", "product(k, k, 1, 10)",
 "det([[1,2],[3,4]])", "inv([[1,2],[3,4]])", "[[1,2],[3,4]]*[[5],[6]]", "[[1,2],[3,4]]^2", "transpose([1,2,3])", "rref([[1,2,3],[4,5,6]])", "det([[a,b],[c,d]])",
 "gcd(12, 18)", "lcm(4,6)", "isprime(97)", "ifactor(360)", "nCr(10,3)", "nPr(5,2)", "mod(17,5)", "mean({1,2,3,4})", "median({3,1,2})", "stdev({2,4,4,4,5,5,7,9})",
 "a = 5", "a^2", "f(x) = x^2+1", "f(3)", "f(t)", "diff(f(x))", "x = 2", "diff(x^2, x)", "x+1", "clear(x)", "x+1",
 "sin(30)", "factor(x^2-1)", "simplify(sin(x)^2+cos(x)^2)", "expand((x+1)^3)", "2^100", "100!", "sqrt(-1)", "(2+3i)/(1-i)", "e^(i*pi)", "ln(-1)",
 "1/0", "sn(x)", "sin(", "2+*3", "solve(x^2)", "approx(pi)", "exact(0.75)", "abs(3-4i)", "seq(k^2, k, 1, 5)", "{1,2,3}*2", "{1,2}+{3,4}",
 "ans", "integrate(x^2, x, a, b)", "limit(x, x, inf)", "diff(abs(x))", "sin(pi/4)^2", "cos(pi)", "tan(pi/2)", "log(2, 8)", "log(8, 2)", "0.1*3",
}
for _, l in ipairs(lines) do
  if l == "sin(30)" then s.angle = "deg" end
  if l == "factor(x^2-1)" then s.angle = "rad" end
  local r = s:evaluate(l)
  local out
  if r.error then out = "ERROR: " .. r.error .. (r.errorPos and (" @" .. r.errorPos) or "")
  else
    out = Pr.linear(r.display)
    if r.approx then out = out .. "   ≈ " .. Pr.linear(r.approx, {digits=7}) end
    if r.notes then out = out .. "   [" .. table.concat(r.notes, "; ") .. "]" end
  end
  print(l .. " ⟶ " .. out)
end
