-- Graphs from a program: functions, an expression and marked points
plot(function(x) return math.sin(x) * math.exp(-x / 5) end)
plot("x^2/10 - 2")
-- mark the roots of the parabola
for _, r in ipairs(solve("x^2/10 - 2 = 0", "x")) do
  point(r:value(), 0, "x = " .. tostring(r))
end
print("Tap “Show graph” to see the curves.")
