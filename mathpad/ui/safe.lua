--[[
Run UI callbacks so that an unexpected error shows a message instead of
crashing KOReader (an error escaping an event handler or a paint ends the
program).
]]

local logger = require("logger")

local Safe = {}

local function shortMessage(err)
    local msg = tostring(err):match("^[^\n]*") or "?"
    return (msg:gsub("^[^:]*%.lua:%d+: ", ""))
end

function Safe.call(fn, ...)
    local args = { n = select("#", ...), ... }
    local ok, res = xpcall(function() return fn(unpack(args, 1, args.n)) end, debug.traceback)
    if not ok then
        logger.err("MathPad:", res)
        local UIManager = require("ui/uimanager")
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{ text = "MathPad: something went wrong.\n\n" .. shortMessage(res) })
        return nil
    end
    return res
end

-- Wrap a function: Safe.wrap(fn)(...) behaves like Safe.call(fn, ...).
function Safe.wrap(fn)
    return function(...) return Safe.call(fn, ...) end
end

-- Make a widget class's paintTo fail safe: on error, paint a short note in
-- its area instead of ending KOReader.
function Safe.guardPaint(class)
    local paint = class.paintTo
    class.paintTo = function(self, bb, x, y)
        local ok, err = xpcall(function() return paint(self, bb, x, y) end, debug.traceback)
        if not ok then
            logger.err("MathPad paint:", err)
            pcall(function()
                local Blitbuffer = require("ffi/blitbuffer")
                local Font = require("ui/font")
                local RenderText = require("ui/rendertext")
                local d = self.dimen or { w = 300, h = 40 }
                bb:paintRect(x, y, d.w, math.min(d.h, 60), Blitbuffer.COLOR_WHITE)
                local face = Font:getFace("x_smallinfofont", 14)
                local _, asc = face.ftsize:getHeightAndAscender()
                RenderText:renderUtf8Text(bb, x + 8, y + 8 + asc, face, "⚠ " .. shortMessage(err), true, false,
                    Blitbuffer.COLOR_BLACK, d.w - 16)
            end)
        end
    end
    return class
end

return Safe
