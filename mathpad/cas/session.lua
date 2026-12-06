--[[
A calculator session: variables, user functions, angle mode, and the
evaluator that turns a line of input into a result.

  local s = Session.new()
  local r = s:evaluate("solve(x^2 = 2)")
  -- r.result (expression), r.display (expression to show), r.approx
  -- (expression or nil), r.notes, r.kind ("expr", "assign", "define"),
  -- r.error (message), r.errorPos (character position or nil)
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local S = require("mathpad.cas.simplify")
local P = require("mathpad.cas.parser")
local N = require("mathpad.cas.numeric")
local B = require("mathpad.cas.builtins")
local Printer = require("mathpad.cas.printer")
local Errors = require("mathpad.cas.errors")
require("mathpad.cas.matrix") -- installs matrix arithmetic

local raise = Errors.raise

local Session = {}
Session.__index = Session

function Session.new()
    local self = setmetatable({}, Session)
    self.vars = {}      -- name → expression
    self.funcs = {}     -- name → {params = {...}, body = expr} or {lua = function, sig = string}
    self.angle = "rad"  -- or "deg"
    self.ans = nil
    self.depth = 0
    return self
end

-- Names ------------------------------------------------------------------------------

local function levenshtein(a, b)
    local la, lb = #a, #b
    if math.abs(la - lb) > 3 then return 99 end
    local prev = {}
    for j = 0, lb do prev[j] = j end
    for i = 1, la do
        local cur = { [0] = i }
        for j = 1, lb do
            local cost = (a:sub(i, i) == b:sub(j, j)) and 0 or 1
            cur[j] = math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        end
        prev = cur
    end
    return prev[lb]
end

function Session:allFunctionNames()
    local names = {}
    for n in pairs(B.commands) do names[#names + 1] = n end
    for n in pairs(B.ELEMENTARY) do names[#names + 1] = n end
    for n in pairs(self.funcs) do names[#names + 1] = n end
    table.sort(names)
    return names
end

-- Is a a subsequence of b (b with letters missing gives a)?
local function subsequence(a, b)
    local j = 1
    for i = 1, #b do
        if b:sub(i, i) == a:sub(j, j) then j = j + 1 end
    end
    return j > #a
end

function Session:suggest(name)
    local best, bestScore = nil, 3
    local lname = name:lower()
    for _, n in ipairs(self:allFunctionNames()) do
        local d = levenshtein(lname, n:lower())
        -- prefer names the input is missing letters from ("sn" → "sin")
        local score = d - (subsequence(lname, n:lower()) and 0.5 or 0)
        if score < bestScore or (score == bestScore and best and #n < #best) then best, bestScore = n, score end
    end
    if best and bestScore <= math.min(2, #name - 1) then return best end
    return nil
end

function Session:parserContext()
    return {
        isFunction = function(name)
            return B.isBuiltin(name) or self.funcs[name] ~= nil
        end,
        isVariable = function(name)
            return self.vars[name] ~= nil or name == "ans"
        end,
        isBuiltin = function(name) return B.isBuiltin(name) end,
    }
end

-- Evaluation ---------------------------------------------------------------------------

local TRIG = { sin = true, cos = true, tan = true, sec = true, csc = true, cot = true }
local INV_TRIG = { asin = true, acos = true, atan = true }

-- Replace symbols by expressions simultaneously.
local function substituteNames(e, map)
    local function walk(n)
        if n.k == "sym" then
            local v = map[n.name]
            if v then return v end
            return n
        end
        if not n.args then return n end
        local args, changed = {}, false
        for i, a in ipairs(n.args) do
            args[i] = walk(a)
            if args[i] ~= a then changed = true end
        end
        if not changed then return n end
        return E.withArgs(n, args)
    end
    return walk(e)
end
Session.substituteNames = substituteNames

-- Lua value returned by a program function → expression.
local function fromLua(v)
    if type(v) == "number" then
        if v ~= v then raise("The function returned an undefined number") end
        if v == math.floor(v) and math.abs(v) < 2^53 then return E.num(v) end
        return E.flt(v)
    end
    if type(v) == "boolean" then return E.str(v and "true" or "false") end
    if type(v) == "string" then return E.str(v) end
    if type(v) == "table" and v.__expr then return v.__expr end
    if type(v) == "table" and getmetatable(v) == nil and v.k then return v end
    if v == nil then raise("The function returned nothing") end
    raise("The function returned a " .. type(v))
end
Session.fromLua = fromLua

function Session:eval(e, held)
    held = held or {}
    local k = e.k
    if k == "num" or k == "flt" or k == "str" then return e end
    if k == "sym" then
        if held[e.name] then return e end
        if e.name == "ans" then
            if not self.ans then raise("There is no previous answer yet") end
            return self.ans
        end
        local v = self.vars[e.name]
        if v then return v end
        return e
    end
    if k == "add" or k == "mul" or k == "pow" then
        local args = {}
        for i, a in ipairs(e.args) do args[i] = self:eval(a, held) end
        if k == "add" then return S.add(args) end
        if k == "mul" then return S.mul(args) end
        return S.pow(args[1], args[2])
    end
    if k == "eq" or k == "list" or k == "mat" then
        local args = {}
        for i, a in ipairs(e.args) do args[i] = self:eval(a, held) end
        return E.withArgs(e, args)
    end
    if k == "fn" then
        return self:call(e, held)
    end
    raise("Cannot evaluate this")
end

function Session:call(e, held)
    local name = e.name
    local cmd = B.commands[name]
    if cmd then
        local n = #e.args
        if n < cmd.min or n > cmd.max then
            raise(name .. " takes " .. (cmd.min == cmd.max and cmd.min or (cmd.min .. "–" .. cmd.max)) ..
                " argument" .. (cmd.max == 1 and "" or "s") .. ": " .. cmd.sig)
        end
        local args = {}
        if cmd.hold then
            for i, a in ipairs(e.args) do args[i] = a end
        else
            local inner = held
            if cmd.var then
                -- keep the command's variable symbolic in its expression
                local varArg = e.args[cmd.var]
                local names = {}
                if varArg and varArg.k == "sym" then
                    names[varArg.name] = true
                elseif varArg and varArg.k == "list" then
                    for _, v in ipairs(varArg.args) do
                        if v.k == "sym" then names[v.name] = true end
                    end
                elseif not varArg then
                    local vs = E.variables(e.args[1])
                    if #vs == 1 then
                        names[vs[1]] = true
                    else
                        for _, v in ipairs(vs) do
                            if v == "x" then names.x = true end
                        end
                    end
                end
                if next(names) then
                    inner = {}
                    for kk, vv in pairs(held) do inner[kk] = vv end
                    for kk in pairs(names) do inner[kk] = true end
                end
            end
            for i, a in ipairs(e.args) do
                if cmd.var and i == cmd.var then
                    args[i] = a.k == "list" and a or (a.k == "sym" and a or self:eval(a, held))
                elseif cmd.var and i == 1 then
                    args[i] = self:eval(a, inner)
                elseif cmd.var and (name == "sum" or name == "product" or name == "seq") then
                    args[i] = self:eval(a, held)
                else
                    args[i] = self:eval(a, cmd.var and inner or held)
                end
            end
        end
        local result = cmd.impl(self:commandContext(held), args)
        if cmd.raw then
            result.raw = true
        end
        return result
    end
    local user = self.funcs[name]
    if user then
        local args = {}
        for i, a in ipairs(e.args) do args[i] = self:eval(a, held) end
        if user.lua then
            return self:callLua(name, user, args)
        end
        if #args ~= #user.params then
            raise(name .. " takes " .. #user.params .. " argument" .. (#user.params == 1 and "" or "s"))
        end
        self.depth = self.depth + 1
        if self.depth > 150 then
            self.depth = 0
            raise("Too many nested calls (is " .. name .. " defined in terms of itself?)")
        end
        local map = {}
        for i, p in ipairs(user.params) do map[p] = args[i] end
        local ok, r = pcall(function()
            -- parameters are bound to the arguments; other names resolve now
            local inner = {}
            for kk, vv in pairs(held) do inner[kk] = vv end
            local body = substituteNames(user.body, map)
            return self:eval(body, inner)
        end)
        self.depth = self.depth - 1
        if not ok then error(r, 0) end
        return r
    end
    local arity = B.ELEMENTARY[name]
    if arity then
        local n = #e.args
        local okArity = (type(arity) == "number" and n == arity) or
            (type(arity) == "table" and n >= arity[1] and n <= arity[2])
        if not okArity then
            raise(name .. " takes " .. (type(arity) == "number" and arity or (arity[1] .. "–" .. arity[2])) ..
                " argument" .. ((type(arity) == "number" and arity == 1) and "" or "s"))
        end
        local args = {}
        for i, a in ipairs(e.args) do args[i] = self:eval(a, held) end
        if self.angle == "deg" and TRIG[name] then
            args[1] = S.mul({ args[1], E.PI, E.num(Q.new(1, 180)) })
        end
        local r = S.fn(name, args)
        if self.angle == "deg" and INV_TRIG[name] then
            r = S.mul({ r, E.num(180), S.pow(E.PI, E.MINUS_ONE) })
        end
        return r
    end
    local suggestion = self:suggest(name)
    if suggestion then
        raise("Unknown function “" .. name .. "” — did you mean “" .. suggestion .. "”?", e.pos)
    end
    raise("Unknown function “" .. name .. "”", e.pos)
end

-- Program functions: numbers arrive as Lua numbers, everything else as
-- expression wrappers (see sandbox).
function Session:callLua(name, user, args)
    local luaArgs = {}
    for i, a in ipairs(args) do
        if a.k == "num" and a.v.n:fitsNumber() and a.v.d:fitsNumber() then
            luaArgs[i] = a.v:toNumber()
        elseif a.k == "flt" then
            luaArgs[i] = a.v
        else
            luaArgs[i] = self.wrap and self.wrap(a) or a
        end
    end
    local ok, r = pcall(user.lua, unpack(luaArgs, 1, #args))
    if not ok then
        if Errors.is(r) then error(r, 0) end
        raise("Error in " .. name .. ": " .. tostring(r):gsub("^%[string [^%]]*%]:", "line "))
    end
    return fromLua(r)
end

function Session:commandContext(held)
    return {
        substitute = function(f, var, value)
            local map = { [var.name] = value }
            local inner = {}
            for kk, vv in pairs(held) do inner[kk] = vv end
            inner[var.name] = nil
            return self:eval(substituteNames(f, map), inner)
        end,
        approx = function(x) return self:approximate(x) end,
        note = function(msg)
            self.notes = self.notes or {}
            self.notes[#self.notes + 1] = msg
        end,
        clear = function(args) return self:clearNames(args) end,
        plot = function(args) return self:requestPlot(args) end,
    }
end

function Session:clearNames(args)
    local names = {}
    for _, a in ipairs(args) do
        local n = a.k == "sym" and a.name or (a.k == "fn" and a.name)
        if not n then raise("clear takes names, like clear(a, f)") end
        if self.vars[n] == nil and self.funcs[n] == nil then
            raise("“" .. n .. "” is not defined")
        end
        self.vars[n] = nil
        self.funcs[n] = nil
        names[#names + 1] = n
    end
    return E.str("cleared " .. table.concat(names, ", "))
end

function Session:requestPlot(args)
    local exprs = {}
    for i, a in ipairs(args) do
        local held = {}
        for _, v in ipairs({ "x", "t", "θ" }) do held[v] = true end
        exprs[i] = self:eval(a, held)
    end
    self.plotRequest = exprs
    return E.str("plotted on the Graph tab")
end

-- Approximation -------------------------------------------------------------------------

-- Replace every constant subexpression by its decimal value.
function Session:approximate(e)
    local function constValue(n)
        local ok, c = pcall(N.eval, n, {})
        if not ok then return nil end
        if c[1] ~= c[1] or c[2] ~= c[2] then return nil end
        if math.abs(c[2]) <= 1e-14 * math.max(1, math.abs(c[1])) then
            return E.flt(c[1])
        end
        local re = math.abs(c[1]) <= 1e-14 * math.abs(c[2]) and 0 or c[1]
        if re == 0 then return S.mul({ E.flt(c[2]), E.I }) end
        return S.add({ E.flt(re), S.mul({ E.flt(c[2]), E.I }) })
    end
    local function walk(n)
        if n.k == "num" then return E.flt(n.v:toNumber()) end
        if n.k == "flt" or n.k == "str" then return n end
        if n.k == "sym" then
            if n.name == "pi" or n.name == "e" then return constValue(n) end
            return n
        end
        if #E.variables(n) == 0 and n.k ~= "list" and n.k ~= "mat" and n.k ~= "eq" then
            local v = constValue(n)
            if v then return v end
        end
        if not n.args then return n end
        local args = {}
        for i, a in ipairs(n.args) do args[i] = walk(a) end
        if n.k == "list" or n.k == "mat" or n.k == "eq" then return E.withArgs(n, args) end
        return S.simplify(E.withArgs(n, args))
    end
    return walk(e)
end

-- Should a result also show its decimal approximation?
local function wantsApprox(e)
    if e.k == "num" then return not e.v:isInteger() end
    if e.k == "flt" or e.k == "str" then return false end
    if e.k == "eq" then return wantsApprox(e.args[2]) end
    if e.k == "list" or e.k == "mat" then
        for _, a in ipairs(e.args) do
            if wantsApprox(a) then return true end
        end
        return false
    end
    if #E.variables(e) > 0 then return false end
    if E.hasFloat(e) then return false end
    return true
end
Session.wantsApprox = wantsApprox

-- Statements ----------------------------------------------------------------------------

-- Evaluate one line. mode = "exact" (default) or "approx".
function Session:evaluate(line, mode)
    self.notes = nil
    self.plotRequest = nil
    self.depth = 0
    local r = { input = line }
    local ok, err = pcall(function()
        local st = P.parseStatement(line, self:parserContext())
        r.kind = st.kind
        if st.kind == "assign" then
            local value = self:eval(st.value)
            value = S.simplify(value)
            if E.has(value, st.name) and not (value.k == "str") then
                raise("“" .. st.name .. "” cannot be defined in terms of itself")
            end
            if mode == "approx" then value = self:approximate(value) end
            self.vars[st.name] = value
            self.funcs[st.name] = nil
            r.name = st.name
            r.result = value
        elseif st.kind == "define" then
            if self.vars[st.name] then self.vars[st.name] = nil end
            -- check the body evaluates (with parameters symbolic)
            local held = {}
            for _, p in ipairs(st.params) do held[p] = true end
            self.funcs[st.name] = { params = st.params, body = st.body, text = line }
            local okBody, body = pcall(function() return self:eval(st.body, held) end)
            if not okBody then
                self.funcs[st.name] = nil
                error(body, 0)
            end
            r.name = st.name
            r.params = st.params
            r.result = body
        else
            local value = self:eval(st.expr)
            if mode == "approx" then value = self:approximate(value) end
            r.result = value
        end
    end)
    if not ok then
        r.error = Errors.message(err)
        if Errors.is(err) then r.errorPos = err.pos end
        return r
    end
    local res = r.result
    -- displayed form: raw results (factor) are shown as built
    r.display = res
    if res.raw then
        r.result = S.simplify(res)
    end
    if mode ~= "approx" and wantsApprox(r.result) then
        local okA, approx = pcall(function() return self:approximate(r.result) end)
        if okA and approx and Printer.linear(approx) ~= Printer.linear(r.display) then r.approx = approx end
    end
    r.notes = self.notes
    r.plot = self.plotRequest
    if r.kind ~= "define" then self.ans = r.result end
    return r
end

-- Text forms for storage -------------------------------------------------------------------

function Session:serialize()
    local vars, funcs = {}, {}
    for name, v in pairs(self.vars) do vars[name] = Printer.linear(v) end
    for name, f in pairs(self.funcs) do
        if f.text then funcs[name] = f.text end
    end
    return { vars = vars, funcs = funcs, angle = self.angle,
        ans = self.ans and Printer.linear(self.ans) or nil }
end

function Session:restore(data)
    if type(data) ~= "table" then return end
    self.angle = data.angle == "deg" and "deg" or "rad"
    for name, text in pairs(data.funcs or {}) do
        pcall(function() self:evaluate(text) end)
        local _ = name
    end
    for name, text in pairs(data.vars or {}) do
        pcall(function()
            self.vars[name] = S.simplify(P.parse(text, self:parserContext()))
        end)
    end
    if data.ans then
        pcall(function() self.ans = S.simplify(P.parse(data.ans, self:parserContext())) end)
    end
end

return Session
