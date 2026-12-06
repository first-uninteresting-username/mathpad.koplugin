-- Sampling checks for the plot (runs without KOReader by stubbing modules).
package.path = "./?.lua;" .. package.path
local stub = function(t) return setmetatable(t or {}, { __index = function() return function() end end }) end
package.loaded["ffi/blitbuffer"] = stub{ COLOR_BLACK = 0 }
package.loaded["device"] = { screen = { scaleBySize = function(_, v) return v end, isColorEnabled = function() return false end,
  getWidth = function() return 1264 end } }
package.loaded["ui/font"] = { getFace = function() return {} end }
package.loaded["ui/geometry"] = { new = function(_, t) return t end }
package.loaded["ui/gesturerange"] = { new = function(_, t) return t end }
local IC = {}
IC.extend = function(self, t) t.__index = t; return setmetatable(t, { __index = self }) end
IC.new = function(self, o) o = o or {}; setmetatable(o, { __index = self }); if o.init then o:init() end; return o end
package.loaded["ui/widget/container/inputcontainer"] = IC
package.loaded["ui/rendertext"] = {}
package.loaded["ui/uimanager"] = {}
package.loaded["logger"] = stub()
local Plot = require("mathpad.ui.plot")
local p = Plot:new{ width = 1264, height = 1350, xmin = -10, xmax = 10, ymin = -10.7, ymax = 10.7 }
local function check(name, f, expectBreaksMin, expectBreaksMax)
  local t = os.clock()
  local pieces = p:sampleFx(f)
  local dt = os.clock() - t
  -- no segment may cross the whole view vertically (an asymptote line)
  local bad = 0
  for _, pts in ipairs(pieces) do
    for i = 1, #pts - 2, 2 do
      local y0, y1 = pts[i + 1], pts[i + 3]
      -- a segment from above the view to below it (or back): an asymptote line
      if (y0 < 0 and y1 > 1350) or (y1 < 0 and y0 > 1350) then bad = bad + 1 end
    end
  end
  local ok = bad == 0 and #pieces >= expectBreaksMin and #pieces <= expectBreaksMax
  print(string.format("%-8s %s pieces=%d crossings=%d %.3fs", name, ok and "ok  " or "FAIL", #pieces, bad, dt))
end
check("tan", math.tan, 7, 7)
check("1/x", function(x) return 1 / x end, 2, 2)
check("floor", math.floor, 20, 21)
check("sqrt", function(x) return x >= 0 and math.sqrt(x) or 0 / 0 end, 1, 1)
check("sin", math.sin, 1, 1)
check("x^2", function(x) return x * x end, 1, 1)
check("1/x^2", function(x) return 1 / (x * x) end, 2, 2)
check("ln", function(x) return x > 0 and math.log(x) or 0 / 0 end, 1, 1)
check("sin(1/x)", function(x) return math.sin(1 / x) end, 1, 3)
check("x·ln x", function(x) return x > 0 and x * math.log(x) or 0 / 0 end, 1, 1)
check("√(1-x²)", function(x) return 1 - x * x >= 0 and math.sqrt(1 - x * x) or 0 / 0 end, 1, 1)
check("tan(5x)", function(x) return math.tan(5 * x) end, 32, 33)
check("1/(x-1)", function(x) return 1 / (x - 1) end, 2, 2)
check("sign", function(x) return x > 0 and 1 or (x < 0 and -1 or 0) end, 2, 3)
check("cbrt", function(x) return x < 0 and -(-x) ^ (1 / 3) or x ^ (1 / 3) end, 1, 1)

