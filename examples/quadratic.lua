-- Solve a·x² + b·x + c = 0 exactly (asks for a, b and c)
local a = input("a = ?")
local b = input("b = ?")
local c = input("c = ?")
local eq = expr(a .. "*x^2 + (" .. b .. ")*x + (" .. c .. ")")
print("Equation:", eq, "= 0")
local roots = solve(eq, "x")
if #roots == 0 then
  print("No real solutions.")
end
for i, r in ipairs(roots) do
  print("x" .. i .. " =", r, "≈", fmt(r:value(), 10))
end
plot(eq)
