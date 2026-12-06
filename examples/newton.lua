-- Newton's method for a root of f, with the derivative from the CAS
local f = expr("x^3 - 2*x - 5")
local df = diff(f, "x")
print("f(x)  =", f)
print("f'(x) =", df)

local x = 2
for step = 1, 6 do
  x = x - f:subs("x", x):value() / df:subs("x", x):value()
  printf("step %d: x = %.15f\n", step, x)
end
print("check with nsolve:", nsolve(f, "x", 2)[1])
