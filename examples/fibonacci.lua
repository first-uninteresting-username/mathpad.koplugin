-- Fibonacci numbers, exactly (big integers) and the golden ratio
local a, b = num(0), num(1)
for n = 1, 100 do
  a, b = b, a + b
end
print("F(100) =", a)

-- the ratio of neighbours tends to the golden ratio (1 + √5)/2
local phi = (1 + sqrt(num(5))) / 2
print("golden ratio:", phi, "≈", fmt(phi:value(), 12))
print("F(101)/F(100) ≈", fmt((b / a):value(), 12))
