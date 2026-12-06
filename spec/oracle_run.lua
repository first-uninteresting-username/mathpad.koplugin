-- Evaluates the oracle corpus and prints "category|input|output|note".
package.path = "./?.lua;" .. package.path
local Session = require("mathpad.cas.session")
local Printer = require("mathpad.cas.printer")
local s = Session.new()
for line in io.lines(arg[1] or "spec/oracle_corpus.txt") do
  if not line:match("^#") and line:match("%S") then
    local cat, input = line:match("^([^|]+)|(.*)$")
    local r = s:evaluate(input)
    local out, note = "", ""
    if r.error then
      out = "ERROR"
      note = r.error
    else
      out = Printer.linear(r.result, { digits = 15 })
      if r.notes then note = table.concat(r.notes, "; ") end
    end
    print(cat .. "|" .. input .. "|" .. out .. "|" .. note)
  end
end
