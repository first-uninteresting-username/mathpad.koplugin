package.path = "./?.lua;" .. package.path
local Session = require("mathpad.cas.session")
local Sandbox = require("mathpad.sandbox")
local Printer = require("mathpad.cas.printer")
local s = Session.new()
local sb = Sandbox.new(s, { timeLimit = 5 })
local inputs = { "1", "-3", "2" }
for _, name in ipairs({ "fibonacci", "newton", "quadratic", "primes", "plotting", "library" }) do
  local f = assert(io.open("examples/" .. name .. ".lua"))
  local code = f:read("*a"); f:close()
  local st = sb:run(code, name .. ".lua")
  local k = 1
  while st.state == "input" do st = sb:resume(inputs[k]); k = k + 1 end
  print("== " .. name .. " [" .. st.state .. "]" .. (st.error and (" " .. st.error) or "") ..
    (st.plots and (" plots=" .. #st.plots) or "") .. (st.points and (" points=" .. #st.points) or ""))
  io.write(st.output)
end
for _, l in ipairs({ "hyp(3, 4)", "compound(1000, 0.05, 10)", "tri(n)", "tri(10)", "hyp(1, 1)" }) do
  local r = s:evaluate(l)
  print(l, "→", r.error or Printer.linear(r.display), r.approx and Printer.linear(r.approx) or "")
end
