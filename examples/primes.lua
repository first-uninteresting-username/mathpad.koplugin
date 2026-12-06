-- Primes below 200 (sieve) and the prime factors of a few numbers
local limit = 200
local composite = {}
local primes = {}
for n = 2, limit do
  if not composite[n] then
    primes[#primes + 1] = n
    for m = n * n, limit, n do composite[m] = true end
  end
end
print(#primes .. " primes below " .. limit .. ":")
print(table.concat(primes, " "))
for _, n in ipairs({ 360, 1001, 65537, 2^32 + 1 }) do
  print(n, "=", ifactor(n), isprime(n) and "(prime)" or "")
end
