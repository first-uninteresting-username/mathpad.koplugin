--[[
Runs user programs (Lua) in a sandbox.

  local sb = Sandbox.new(session, { timeLimit = 10, memoryLimitKB = 65536 })
  local st = sb:run(code, "name.lua")
  while st.state == "input" do st = sb:resume(answer_text) end
  -- st.state: "done" | "error" | "stopped"; st.output, st.error, st.line,
  -- st.plots (list of plot requests), st.points

The program gets: print, input, plot, point, the calculator's commands
(diff, integrate, solve, …) working on exact expression objects, the usual
string/table/math libraries, and nothing that reaches files, the OS, the
debugger or FFI.

Infinite loops: the program's functions run with the JIT off and a count
hook checks the time and memory limits. LuaJIT has one hook for the whole
VM (the thread argument of debug.sethook is ignored), so the hook is set
only while program code runs and removed as soon as it yields or returns.
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local S = require("mathpad.cas.simplify")
local P = require("mathpad.cas.parser")
local N = require("mathpad.cas.numeric")
local B = require("mathpad.cas.builtins")
local Printer = require("mathpad.cas.printer")
local Errors = require("mathpad.cas.errors")

local Sandbox = {}
Sandbox.__index = Sandbox

local STOP = setmetatable({}, { __tostring = function() return "stopped" end })
local MAX_OUTPUT = 512 * 1024
local MAX_STRING = 4 * 1024 * 1024

-- Expression objects --------------------------------------------------------------

local Expr = {}
Expr.__index = Expr

local function isExpr(v) return getmetatable(v) == Expr end

local function wrap(e)
    return setmetatable({ __expr = e }, Expr)
end
Sandbox.wrap = wrap

-- Lua value → expression.
local function toExpr(v, what)
    local tv = type(v)
    if tv == "number" then
        if v ~= v then Errors.raise("NaN is not a number") end
        if v == math.floor(v) and math.abs(v) < 2^53 then return E.num(v) end
        return E.flt(v)
    end
    if isExpr(v) then return v.__expr end
    if tv == "string" then return S.simplify(P.parse(v)) end
    if tv == "table" then
        local items = {}
        for i, item in ipairs(v) do items[i] = toExpr(item, what) end
        -- a table of tables is a matrix
        if #items > 0 and items[1].k == "list" then
            return E.mat(items)
        end
        return E.list(items)
    end
    if tv == "boolean" then return E.str(v and "true" or "false") end
    Errors.raise("Expected a number or an expression" .. (what and (" for " .. what) or "") .. ", got " .. tv)
end
Sandbox.toExpr = toExpr

-- expression → Lua value (numbers become Lua numbers only when asked)
local function fromExpr(e)
    if e.k == "list" then
        local t = {}
        for i, a in ipairs(e.args) do t[i] = fromExpr(a) end
        return t
    end
    if e.k == "str" then
        if e.v == "true" then return true end
        if e.v == "false" then return false end
        return e.v
    end
    return wrap(e)
end

local function binop(op)
    return function(a, b)
        local x, y = toExpr(a), toExpr(b)
        if op == "add" then return wrap(S.add({ x, y })) end
        if op == "sub" then return wrap(S.sub(x, y)) end
        if op == "mul" then return wrap(S.mul({ x, y })) end
        if op == "div" then return wrap(S.div(x, y)) end
        if op == "pow" then return wrap(S.pow(x, y)) end
    end
end
Expr.__add = binop("add")
Expr.__sub = binop("sub")
Expr.__mul = binop("mul")
Expr.__div = binop("div")
Expr.__pow = binop("pow")
Expr.__unm = function(a) return wrap(S.neg(a.__expr)) end
Expr.__tostring = function(a) return Printer.linear(a.__expr) end
Expr.__concat = function(a, b)
    local function s(v) return isExpr(v) and Printer.linear(v.__expr) or tostring(v) end
    return s(a) .. s(b)
end
Expr.__eq = function(a, b) return E.key(a.__expr) == E.key(b.__expr) end
Expr.__lt = function(a, b)
    local x, y = N.evalReal(toExpr(a), {}), N.evalReal(toExpr(b), {})
    if not x or not y then Errors.raise("Cannot compare these values") end
    return x < y
end
Expr.__le = function(a, b)
    local x, y = N.evalReal(toExpr(a), {}), N.evalReal(toExpr(b), {})
    if not x or not y then Errors.raise("Cannot compare these values") end
    return x <= y
end

-- Methods
function Expr:value(vars)
    local env = {}
    for k, v in pairs(vars or {}) do env[k] = type(v) == "number" and v or N.evalReal(toExpr(v), {}) end
    local r = N.evalReal(self.__expr, env)
    if r == nil then Errors.raise("Not a real number: " .. Printer.linear(self.__expr)) end
    return r
end
function Expr:subs(name, value)
    local sym = type(name) == "string" and E.sym(name) or toExpr(name)
    return wrap(S.simplify(E.subst(self.__expr, sym, toExpr(value))))
end
function Expr:str() return Printer.linear(self.__expr) end
function Expr:exact() return wrap(B.exact(self.__expr)) end

-- Sandbox ------------------------------------------------------------------------------

function Sandbox.new(session, opts)
    local self = setmetatable({}, Sandbox)
    self.session = session
    self.opts = opts or {}
    self.timeLimit = self.opts.timeLimit or 10
    self.memoryLimitKB = self.opts.memoryLimitKB or 65536
    session.wrap = wrap
    return self
end

local function safeFormat(fmt, ...)
    local args = { ... }
    for i = 1, select("#", ...) do
        if isExpr(args[i]) then args[i] = Printer.linear(args[i].__expr) end
    end
    return string.format(fmt, unpack(args, 1, select("#", ...)))
end

local function display(v)
    if isExpr(v) then return Printer.linear(v.__expr) end
    if type(v) == "number" then
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return Printer.formatFloat(v, 14)
    end
    if type(v) == "table" and getmetatable(v) == nil then
        local parts = {}
        local n = 0
        for i, item in ipairs(v) do
            n = i
            parts[i] = display(item)
            if i > 200 then parts[i] = "…" break end
        end
        local extra = {}
        for k, item in pairs(v) do
            if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
                extra[#extra + 1] = tostring(k) .. " = " .. display(item)
                if #extra > 50 then break end
            end
        end
        table.sort(extra)
        for _, s in ipairs(extra) do parts[#parts + 1] = s end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    return tostring(v)
end
Sandbox.display = display

-- Copy of a library table (programs cannot change the real one).
local function copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

function Sandbox:makeEnv()
    local sb = self
    local session = self.session
    local env = {}
    env._G = env
    for _, name in ipairs({ "assert", "error", "ipairs", "next", "pairs", "select",
        "tonumber", "type", "unpack", "rawequal", "rawget", "rawset" }) do
        env[name] = _G[name]
    end
    -- pcall must not swallow the stop signal of the time limit
    local function passStop(ok, err, ...)
        if not ok and err == STOP then error(STOP, 0) end
        return ok, err, ...
    end
    env.pcall = function(f, ...) return passStop(pcall(f, ...)) end
    env.xpcall = function(f, handler, ...)
        local args = { ... }
        return passStop(xpcall(function() return f(unpack(args, 1, table.maxn(args))) end, function(e)
            if e == STOP then return STOP end
            return handler(e)
        end))
    end
    env.tostring = function(v) return display(v) end
    env.setmetatable = function(t, mt)
        if type(t) ~= "table" then error("setmetatable needs a table", 2) end
        return setmetatable(t, mt)
    end
    env.getmetatable = function(t)
        if type(t) ~= "table" then return nil end
        return getmetatable(t)
    end
    local str = copy(string)
    str.rep = function(s, n, sep)
        if #s * n > MAX_STRING then error("string.rep: result too long", 2) end
        return string.rep(s, n, sep)
    end
    str.format = safeFormat
    str.dump = nil
    env.string = str
    env.table = copy(table)
    env.math = copy(math)
    env.os = { clock = os.clock, time = os.time, date = os.date, difftime = os.difftime }
    -- coroutines that keep the time limit
    local co = copy(coroutine)
    co.create = function(f)
        if type(f) == "function" and jit then jit.off(f, true) end
        return coroutine.create(f)
    end
    co.resume = function(c, ...)
        local res = { coroutine.resume(c, ...) }
        if not res[1] and res[2] == STOP then error(STOP, 0) end
        return unpack(res, 1, table.maxn(res))
    end
    co.wrap = function(f)
        local c = co.create(f)
        return function(...)
            local res = { coroutine.resume(c, ...) }
            if not res[1] then error(res[2], 0) end
            return unpack(res, 2, table.maxn(res))
        end
    end
    env.coroutine = co

    -- output
    env.print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = display((select(i, ...))) end
        -- values separated by a space (tabs spread out too far on screen)
        sb:write(table.concat(parts, " ") .. "\n")
    end
    env.printf = function(fmt, ...) sb:write(safeFormat(fmt, ...)) end
    env.fmt = function(v, digits)
        if type(v) == "number" then return Printer.formatFloat(v, digits or 10) end
        if isExpr(v) then return Printer.linear(v.__expr, { digits = digits }) end
        return display(v)
    end
    env.input = function(prompt)
        local answer = coroutine.yield("input", prompt and display(prompt) or "")
        if answer == nil then error(STOP, 0) end
        local n = tonumber(answer)
        if n then return n end
        return answer
    end
    -- graphs
    env.plot = function(...)
        for i = 1, select("#", ...) do
            local f = select(i, ...)
            if type(f) == "function" then
                sb.plots[#sb.plots + 1] = { fn = sb:guardFunction(f) }
            else
                sb.plots[#sb.plots + 1] = { expr = toExpr(f, "plot") }
            end
        end
    end
    env.point = function(px, py, label)
        if type(px) ~= "number" or type(py) ~= "number" then error("point(x, y) needs two numbers", 2) end
        sb.points[#sb.points + 1] = { x = px, y = py, label = label and display(label) or nil }
    end
    -- expressions
    env.expr = function(s) return wrap(toExpr(s)) end
    env.var = function(name) return wrap(E.sym(name)) end
    env.num = function(s)
        if type(s) == "number" then return wrap(toExpr(s)) end
        local e = S.simplify(P.parse(tostring(s)))
        return wrap(e)
    end
    env.isexpr = isExpr
    env.pi = math.pi
    -- calculator commands and functions
    local function callCas(name)
        return function(...)
            local args = {}
            local count = select("#", ...)
            while count > 0 and select(count, ...) == nil do count = count - 1 end
            for i = 1, count do
                local v = select(i, ...)
                if type(v) == "string" and (name == "diff" or name == "integrate" or name == "solve"
                    or name == "limit" or name == "taylor" or name == "sum" or name == "nsolve")
                    and i >= 2 and v:match("^[%a_][%w_]*$") then
                    args[i] = E.sym(v)
                else
                    args[i] = toExpr(v, name)
                end
            end
            local node = E.fn(name, args)
            local r = session:eval(node, {})
            if name == "solve" or name == "nsolve" then
                -- values of the solutions, as a Lua list
                local out = {}
                local items = r.k == "list" and r.args or { r }
                for _, it in ipairs(items) do
                    if it.k == "eq" then out[#out + 1] = wrap(it.args[2])
                    elseif it.k == "list" then out[#out + 1] = fromExpr(it) end
                end
                return out
            end
            return fromExpr(r)
        end
    end
    for name in pairs(B.commands) do
        if name ~= "plot" and name ~= "clear" then env[name] = callCas(name) end
    end
    for name in pairs(B.ELEMENTARY) do
        local casF = callCas(name)
        env[name] = function(a, b)
            if type(a) == "number" and b == nil then
                local mf = math[name] or (name == "ln" and math.log) or (name == "log" and math.log10)
                if name == "factorial" then
                    if a < 0 or a ~= math.floor(a) then error("factorial needs a whole number", 2) end
                    if a <= 20 then
                        local r = 1
                        for k = 2, a do r = r * k end
                        return r
                    end
                    return casF(a)
                end
                if mf then return mf(a) end
                local nf = S.FLOAT_FN[name]
                if nf then return nf(a) end
            end
            if b == nil then return casF(a) end
            return casF(a, b)
        end
    end
    return env
end

function Sandbox:write(s)
    self.outputSize = self.outputSize + #s
    if self.outputSize > MAX_OUTPUT then
        if not self.truncated then
            self.truncated = true
            self.output[#self.output + 1] = "\n… output truncated\n"
        end
        return
    end
    self.output[#self.output + 1] = s
end

function Sandbox:makeHook()
    local sb = self
    return function()
        if sb.stopRequested then error(STOP, 0) end
        if os.clock() > sb.deadline then
            sb.timedOut = true
            error(STOP, 0)
        end
        if collectgarbage("count") > sb.memoryBaseKB + sb.memoryLimitKB then
            collectgarbage()
            if collectgarbage("count") > sb.memoryBaseKB + sb.memoryLimitKB then
                sb.outOfMemory = true
                error(STOP, 0)
            end
        end
    end
end

-- Resume a coroutine with the limit hook installed, then restore whatever
-- hook was there before.
function Sandbox:resumeHooked(c, ...)
    local prevHook, prevMask, prevCount = debug.gethook()
    debug.sethook(self.hook, "", 1000)
    local res = { coroutine.resume(c, ...) }
    if prevHook then
        debug.sethook(prevHook, prevMask, prevCount)
    else
        debug.sethook()
    end
    return res
end

-- A program function made safe to call later (plots, calculator calls):
-- runs in its own coroutine with the hook and a short time limit.
function Sandbox:guardFunction(f)
    local sb = self
    return function(...)
        local args = { ... }
        local c = coroutine.create(function() return f(unpack(args, 1, table.maxn(args))) end)
        local savedDeadline, savedBase = sb.deadline, sb.memoryBaseKB
        local nested = sb.deadline ~= nil and sb.running
        if not nested then
            sb.deadline = os.clock() + math.min(sb.timeLimit, 5)
            sb.memoryBaseKB = collectgarbage("count")
        end
        local wasRunning = sb.running
        sb.running = true
        local res = sb:resumeHooked(c)
        sb.running = wasRunning
        sb.deadline, sb.memoryBaseKB = savedDeadline, savedBase
        if not res[1] then
            if res[2] == STOP then error("the function took too long", 0) end
            error(res[2], 0)
        end
        if coroutine.status(c) ~= "dead" then error("input() cannot be used here", 0) end
        return unpack(res, 2, table.maxn(res))
    end
end

local function errorLine(msg, chunkName)
    if type(msg) ~= "string" then return nil end
    local line = msg:match("^" .. chunkName:gsub("%p", "%%%0") .. ":(%d+):")
    return tonumber(line)
end

local function cleanMessage(msg, chunkName)
    if Errors.is(msg) then return msg.msg end
    msg = tostring(msg)
    return msg
end

function Sandbox:run(code, name)
    name = name or "program"
    self.chunkName = name
    self.output, self.outputSize, self.truncated = {}, 0, false
    self.plots, self.points = {}, {}
    self.stopRequested, self.timedOut, self.outOfMemory = false, false, false
    local chunk, err = loadstring(code, "=" .. name)
    if not chunk then
        return { state = "error", error = err, line = errorLine(err, name), output = "" }
    end
    self.env = self:makeEnv()
    setfenv(chunk, self.env)
    if jit then jit.off(chunk, true) end
    self.hook = self:makeHook()
    self.co = coroutine.create(chunk)
    self.memoryBaseKB = collectgarbage("count")
    return self:resume(nil, true)
end

function Sandbox:stop()
    self.stopRequested = true
end

function Sandbox:resume(value, first)
    local co = self.co
    self.deadline = os.clock() + self.timeLimit
    local res
    self.running = true
    if first then
        res = self:resumeHooked(co)
    else
        res = self:resumeHooked(co, value)
    end
    self.running = false
    local output = table.concat(self.output)
    if not res[1] then
        local err = res[2]
        if err == STOP then
            local why = "Stopped"
            if self.timedOut then why = "Stopped after the " .. self.timeLimit .. " s time limit" end
            if self.outOfMemory then why = "Stopped: the program used too much memory" end
            if value == nil and not first and not self.timedOut and not self.outOfMemory then why = "Stopped" end
            return { state = "stopped", error = why, output = output, plots = self.plots, points = self.points }
        end
        local msg = cleanMessage(err, self.chunkName)
        -- the line in the program where it failed (may be in a traceback)
        local line = errorLine(msg, self.chunkName)
        if not line then line = self:lineFromTraceback(co) end
        return { state = "error", error = msg, line = line, output = output, plots = self.plots, points = self.points }
    end
    if coroutine.status(co) == "suspended" then
        if res[2] == "input" then
            return { state = "input", prompt = res[3], output = output }
        end
        -- a bare coroutine.yield() in the main program: just continue
        return self:resume(nil, false)
    end
    self:exportFunctions()
    return { state = "done", output = output, plots = self.plots, points = self.points }
end

function Sandbox:lineFromTraceback(co)
    for level = 0, 20 do
        local info = debug.getinfo(co, level, "Sl")
        if not info then break end
        if info.source == "=" .. self.chunkName and info.currentline and info.currentline > 0 then
            return info.currentline
        end
    end
    return nil
end

-- Global functions the program defined become calculator functions.
function Sandbox:exportFunctions()
    local env = self.env
    local base = self:makeEnv()
    for name, v in pairs(env) do
        if type(v) == "function" and base[name] == nil and type(name) == "string"
            and name:match("^[%a_][%w_]*$") and not B.isBuiltin(name) and not E.CONSTANTS[name] then
            local info = debug.getinfo(v, "u")
            self.session.funcs[name] = {
                lua = self:guardFunction(v),
                nparams = info and info.nparams,
                program = self.chunkName,
            }
            self.session.vars[name] = nil
        end
    end
end

return Sandbox
