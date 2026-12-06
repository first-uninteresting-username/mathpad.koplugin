--[[
Matrices with exact (possibly symbolic) entries.

A matrix is E.mat{ E.list{...}, ... } (rows). A single row [1, 2, 3] is a
1×3 matrix. Installs the matrix hooks used by cas.simplify for +, × and ^.
]]

local E = require("mathpad.cas.expr")
local Q = require("mathpad.cas.rational")
local S = require("mathpad.cas.simplify")
local A = require("mathpad.cas.algebra")
local Errors = require("mathpad.cas.errors")

local raise = Errors.raise

local M = {}

function M.toRows(m)
    local rows = {}
    for r, row in ipairs(m.args) do
        rows[r] = {}
        for c, v in ipairs(row.args) do rows[r][c] = v end
    end
    return rows
end

function M.fromRows(rows)
    local lists = {}
    for r, row in ipairs(rows) do lists[r] = E.list(row) end
    return E.mat(lists)
end

function M.size(m)
    return #m.args, #m.args[1].args
end

local function tidy(e)
    -- keep entries in a readable normal form
    if E.hasFloat(e) then return e end
    local ok, r = pcall(A.cancel, e)
    if ok then return r end
    return e
end

function M.identity(n)
    local rows = {}
    for r = 1, n do
        rows[r] = {}
        for c = 1, n do rows[r][c] = (r == c) and E.ONE or E.ZERO end
    end
    return M.fromRows(rows)
end

function M.transpose(m)
    local rows = M.toRows(m)
    local out = {}
    for c = 1, #rows[1] do
        out[c] = {}
        for r = 1, #rows do out[c][r] = rows[r][c] end
    end
    return M.fromRows(out)
end

local function addTwo(a, b)
    local ra, ca = M.size(a)
    local rb, cb = M.size(b)
    if ra ~= rb or ca ~= cb then
        raise(string.format("Cannot add a %d×%d and a %d×%d matrix", ra, ca, rb, cb))
    end
    local x, y = M.toRows(a), M.toRows(b)
    local out = {}
    for r = 1, ra do
        out[r] = {}
        for c = 1, ca do out[r][c] = S.add({ x[r][c], y[r][c] }) end
    end
    return M.fromRows(out)
end

local function scale(m, s)
    local rows = M.toRows(m)
    for r = 1, #rows do
        for c = 1, #rows[r] do rows[r][c] = S.mul({ s, rows[r][c] }) end
    end
    return M.fromRows(rows)
end

local function mulTwo(a, b)
    local ra, ca = M.size(a)
    local rb, cb = M.size(b)
    if ca ~= rb then
        raise(string.format("Cannot multiply a %d×%d by a %d×%d matrix", ra, ca, rb, cb))
    end
    local x, y = M.toRows(a), M.toRows(b)
    local out = {}
    for r = 1, ra do
        out[r] = {}
        for c = 1, cb do
            local terms = {}
            for k = 1, ca do terms[k] = S.mul({ x[r][k], y[k][c] }) end
            out[r][c] = tidy(S.add(terms))
        end
    end
    return M.fromRows(out)
end

-- Hooks for cas.simplify ------------------------------------------------------------

function S.matrixAdd(args)
    local acc
    for _, a in ipairs(args) do
        if a.k ~= "mat" then
            if E.isZero(a) then
                -- adding 0 is harmless
            else
                raise("Cannot add a number to a matrix")
            end
        else
            acc = acc and addTwo(acc, a) or a
        end
    end
    return acc
end

function S.matrixMul(args)
    local scalar = {}
    local acc
    for _, a in ipairs(args) do
        if a.k == "mat" then
            acc = acc and mulTwo(acc, a) or a
        elseif a.k == "list" or a.k == "eq" or a.k == "str" then
            raise("Cannot multiply a matrix by this")
        else
            scalar[#scalar + 1] = a
        end
    end
    if #scalar > 0 then
        local s = S.mul(scalar)
        if not E.isOne(s) then acc = scale(acc, s) end
    end
    return acc
end

function S.matrixPower(m, x)
    if not E.isInteger(x) then raise("A matrix can only be raised to a whole number power") end
    local n = x.v:toNumber()
    local rows, cols = M.size(m)
    if rows ~= cols then raise("Only square matrices have powers") end
    if n < 0 then
        m = M.inverse(m)
        n = -n
    end
    if n > 1000 then raise("The exponent is too large") end
    local result = M.identity(rows)
    local base = m
    while n > 0 do
        if n % 2 == 1 then result = mulTwo(result, base) end
        n = math.floor(n / 2)
        if n > 0 then base = mulTwo(base, base) end
    end
    return result
end

-- Determinant, inverse, row echelon form ---------------------------------------------

local function allRational(rows)
    for _, row in ipairs(rows) do
        for _, v in ipairs(row) do
            if v.k ~= "num" then return false end
        end
    end
    return true
end

local function detCofactor(rows)
    local n = #rows
    if n == 1 then return rows[1][1] end
    if n == 2 then
        return S.sub(S.mul({ rows[1][1], rows[2][2] }), S.mul({ rows[1][2], rows[2][1] }))
    end
    local terms = {}
    for c = 1, n do
        if not E.isZero(rows[1][c]) then
            local minor = {}
            for r = 2, n do
                local row = {}
                for c2 = 1, n do
                    if c2 ~= c then row[#row + 1] = rows[r][c2] end
                end
                minor[#minor + 1] = row
            end
            local sign = (c % 2 == 1) and E.ONE or E.MINUS_ONE
            terms[#terms + 1] = S.mul({ sign, rows[1][c], detCofactor(minor) })
        end
    end
    return S.add(terms)
end

function M.det(m)
    local rows = M.toRows(m)
    local n = #rows
    if n ~= #rows[1] then raise("Only square matrices have a determinant") end
    if allRational(rows) then
        -- Gaussian elimination over Q
        local a = {}
        for r = 1, n do
            a[r] = {}
            for c = 1, n do a[r][c] = rows[r][c].v end
        end
        local det = Q.ONE
        for col = 1, n do
            local piv
            for r = col, n do
                if not a[r][col]:isZero() then piv = r break end
            end
            if not piv then return E.ZERO end
            if piv ~= col then
                a[piv], a[col] = a[col], a[piv]
                det = Q.neg(det)
            end
            det = det * a[col][col]
            for r = col + 1, n do
                if not a[r][col]:isZero() then
                    local f = a[r][col] / a[col][col]
                    for c = col, n do a[r][c] = a[r][c] - f * a[col][c] end
                end
            end
        end
        return E.num(det)
    end
    if n > 6 then raise("Symbolic determinants are limited to 6×6") end
    return tidy(A.expand(detCofactor(rows)))
end

-- Reduced row echelon form; returns rows (Lua) and the pivot columns.
local function rrefRows(rows, cols)
    local m = #rows
    local r = 1
    local pivots = {}
    for col = 1, cols do
        local piv
        for i = r, m do
            if not E.isZero(tidy(rows[i][col])) then piv = i break end
        end
        if piv then
            rows[r], rows[piv] = rows[piv], rows[r]
            local pv = rows[r][col]
            for j = 1, #rows[r] do rows[r][j] = tidy(S.div(rows[r][j], pv)) end
            for i = 1, m do
                if i ~= r and not E.isZero(rows[i][col]) then
                    local f = rows[i][col]
                    for j = 1, #rows[i] do
                        rows[i][j] = tidy(S.sub(rows[i][j], S.mul({ f, rows[r][j] })))
                    end
                end
            end
            pivots[#pivots + 1] = col
            r = r + 1
            if r > m then break end
        end
    end
    return rows, pivots
end

function M.rref(m)
    local rows = M.toRows(m)
    local out = rrefRows(rows, #rows[1])
    return M.fromRows(out)
end

function M.rank(m)
    local rows = M.toRows(m)
    local _, pivots = rrefRows(rows, #rows[1])
    return #pivots
end

function M.inverse(m)
    local rows = M.toRows(m)
    local n = #rows
    if n ~= #rows[1] then raise("Only square matrices have an inverse") end
    local aug = {}
    for r = 1, n do
        aug[r] = {}
        for c = 1, n do aug[r][c] = rows[r][c] end
        for c = 1, n do aug[r][n + c] = (r == c) and E.ONE or E.ZERO end
    end
    local out, pivots = rrefRows(aug, n)
    if #pivots < n then raise("The matrix is singular (it has no inverse)") end
    local inv = {}
    for r = 1, n do
        inv[r] = {}
        for c = 1, n do inv[r][c] = out[r][n + c] end
    end
    return M.fromRows(inv)
end

-- Vectors (1×n, n×1 matrices or lists).
local function vectorEntries(v)
    if v.k == "list" then return v.args end
    if v.k == "mat" then
        local r, c = M.size(v)
        local rows = M.toRows(v)
        local out = {}
        if r == 1 then
            for i = 1, c do out[i] = rows[1][i] end
            return out
        end
        if c == 1 then
            for i = 1, r do out[i] = rows[i][1] end
            return out
        end
    end
    raise("Expected a vector")
end
M.vectorEntries = vectorEntries

function M.dot(a, b)
    local x, y = vectorEntries(a), vectorEntries(b)
    if #x ~= #y then raise("Vectors must have the same length") end
    local terms = {}
    for i = 1, #x do terms[i] = S.mul({ x[i], y[i] }) end
    return S.add(terms)
end

function M.cross(a, b)
    local x, y = vectorEntries(a), vectorEntries(b)
    if #x ~= 3 or #y ~= 3 then raise("The cross product needs two 3-element vectors") end
    local function d(i, j) return S.sub(S.mul({ x[i], y[j] }), S.mul({ x[j], y[i] })) end
    local out = { d(2, 3), d(3, 1), d(1, 2) }
    if a.k == "list" then return E.list(out) end
    return M.fromRows({ out })
end

function M.norm(v)
    local x = vectorEntries(v)
    local terms = {}
    for i = 1, #x do terms[i] = S.pow(x[i], E.TWO) end
    return S.pow(S.add(terms), E.HALF)
end

return M
