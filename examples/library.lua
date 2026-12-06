-- Functions for the Calc tab: hyp(a, b), compound(c, r, n), tri(n)
-- then type hyp(3, 4) or compound(1000, 0.05, 10) on the Calc tab.

-- length of the hypotenuse
function hyp(a, b)
  return sqrt(a^2 + b^2)
end

-- compound interest: capital after n years at rate r
function compound(capital, r, n)
  return capital * (1 + r)^n
end

-- n-th triangular number, exactly
function tri(n)
  return n * (n + 1) / 2
end

print("Defined hyp, compound and tri for the Calc tab.")
