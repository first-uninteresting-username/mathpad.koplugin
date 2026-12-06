--[[
Errors meant for the user. raise() throws a table so callers can tell them
apart from bugs (plain string errors), which are reported as internal errors.
]]

local Errors = {}

local MT = {
    __tostring = function(e) return e.msg end,
}

function Errors.raise(msg, pos)
    error(setmetatable({ mathpad = true, msg = msg, pos = pos }, MT), 0)
end

function Errors.is(err)
    return type(err) == "table" and err.mathpad == true
end

-- Message for any error value: user errors as they are, others marked internal.
function Errors.message(err)
    if Errors.is(err) then return err.msg end
    local s = tostring(err)
    -- strip "file.lua:123: " prefixes from internal errors
    s = s:gsub("^[^:]*%.lua:%d+: ", "")
    return "Internal error: " .. s
end

return Errors
