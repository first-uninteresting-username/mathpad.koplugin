--[[
Keypad layouts. The right-hand column is the same on every page:
⌫ (hold: clear), ◀ (hold: start), ▶ (hold: end), ans/≈ and EXE.
]]

local Keys = {}

local function fnKey(name, label)
    return { label or name, insert = name .. "()", back = 1 }
end

local function tpl(label, template, hold)
    return { label, template = template, hold = hold }
end

local BACKSPACE = { "⌫", action = "backspace", hold = { "clear", action = "clear" } }
local LEFT = { "◀", action = "left", hold = { "⇤", action = "home" } }
local RIGHT = { "▶", action = "right", hold = { "⇥", action = "end" } }
local EXE = { "EXE", action = "exe", style = "accent", hold = { "≈", action = "approx" } }
local APPROX = { "≈", action = "approx", style = "dark" }

function Keys.calculatorPages()
    return {
        {
            name = "123",
            rows = {
                { { "x", hold = { "t" } }, { "y", hold = { "θ" } }, { "(", hold = { "[" } }, { ")", hold = { "]" } },
                  { "^", hold = { "²", insert = "^2" } }, BACKSPACE },
                { { "7" }, { "8" }, { "9" }, { "÷", insert = "/" },
                  { "√", insert = "√()", back = 1, hold = { "ⁿ√", insert = "root(, )", back = 3 } }, LEFT },
                { { "4" }, { "5" }, { "6" }, { "×", insert = "*" }, { "π", hold = { "e" } }, RIGHT },
                { { "1" }, { "2" }, { "3" }, { "−", insert = "-" }, { ",", insert = ", ", hold = { ";", insert = "; " } },
                  APPROX },
                { { "0", hold = { "∞" } }, { ".", hold = { "i" } }, { "=", hold = { "ans" } }, { "+" },
                  { "ans", style = "dark", hold = { "E", insert = "E" } }, EXE },
            },
        },
        {
            name = "f(x)",
            rows = {
                { fnKey("sin"), fnKey("cos"), fnKey("tan"), fnKey("ln"), fnKey("log"), BACKSPACE },
                { fnKey("asin", "sin⁻¹"), fnKey("acos", "cos⁻¹"), fnKey("atan", "tan⁻¹"),
                  { "eˣ", insert = "e^()", back = 1 }, { "10ˣ", insert = "10^()", back = 1 }, LEFT },
                { fnKey("sinh"), fnKey("cosh"), fnKey("tanh"), fnKey("abs", "|x|"), { "n!", insert = "!" }, RIGHT },
                { fnKey("floor"), fnKey("ceil"), fnKey("round"), { "mod", insert = "mod(, )", back = 3 },
                  { "i" }, APPROX },
                { { "(" }, { ")" }, { "e" }, { "∞" }, { "x" }, EXE },
            },
        },
        {
            name = "CAS",
            rows = {
                { tpl("simplify", "simplify(@)"), tpl("expand", "expand(@)"), tpl("factor", "factor(@)"),
                  tpl("d/dx", "diff(@, x)", { "d²", template = "diff(@, x, 2)" }),
                  tpl("∫", "integrate(@, x)", { "∫ₐᵇ", template = "integrate(@, x, 0, 1)" }), BACKSPACE },
                { tpl("solve", "solve(@, x)"), tpl("lim", "limit(@, x, 0)"), tpl("taylor", "taylor(@, x, 0, 5)"),
                  tpl("Σ", "sum(@, k, 1, n)", { "Π", template = "product(@, k, 1, n)" }),
                  tpl("nsolve", "nsolve(@, x, 1)"), LEFT },
                { tpl("subst", "subst(@, x = )"), tpl("gcd", "gcd(@, )"), tpl("lcm", "lcm(@, )"),
                  tpl("isprime", "isprime(@)"), tpl("ifactor", "ifactor(@)"), RIGHT },
                { tpl("nCr", "nCr(@, )"), tpl("nPr", "nPr(@, )"), tpl("approx", "approx(@)"),
                  tpl("exact", "exact(@)"), { "=" }, APPROX },
                { { "x" }, { "y" }, { "k" }, { "n" }, { ",", insert = ", " }, EXE },
            },
        },
        {
            name = "abc",
            rows = {
                { { "a", hold = { "A" } }, { "b", hold = { "B" } }, { "c", hold = { "C" } }, { "d", hold = { "D" } },
                  { "e", hold = { "E" } }, BACKSPACE },
                { { "f", hold = { "F" } }, { "g", hold = { "G" } }, { "h", hold = { "H" } }, { "i", hold = { "I" } },
                  { "j", hold = { "J" } }, LEFT },
                { { "k", hold = { "K" } }, { "l", hold = { "L" } }, { "m", hold = { "M" } }, { "n", hold = { "N" } },
                  { "o", hold = { "O" } }, RIGHT },
                { { "p", hold = { "P" } }, { "q", hold = { "Q" } }, { "r", hold = { "R" } }, { "s", hold = { "S" } },
                  { "t", hold = { "T" } }, { "z", hold = { "Z" } } },
                { { "u", hold = { "U" } }, { "v", hold = { "V" } }, { "w", hold = { "W" } }, { "_", hold = { "θ" } },
                  { "␣", insert = " " }, EXE },
            },
        },
        {
            name = "[≡]",
            rows = {
                { { "[" }, { "]" }, { "{" }, { "}" }, { ";", insert = "; " }, BACKSPACE },
                { tpl("det", "det(@)"), tpl("inv", "inv(@)"), tpl("transp", "transpose(@)"), tpl("rref", "rref(@)"),
                  tpl("dot", "dot(@, )"), LEFT },
                { tpl("mean", "mean(@)"), tpl("median", "median(@)"), tpl("stdev", "stdev(@)"),
                  tpl("total", "total(@)"), tpl("sort", "sort(@)"), RIGHT },
                { tpl("seq", "seq(@, k, 1, 10)"), tpl("length", "length(@)"), tpl("min", "min(@)"),
                  tpl("max", "max(@)"), tpl("cross", "cross(@, )"), APPROX },
                { { "(" }, { ")" }, { ",", insert = ", " }, { "=" }, { "x" }, EXE },
            },
        },
    }
end

-- Keypad for editing graph functions: like the calculator, but EXE is OK.
function Keys.graphPages()
    local pages = Keys.calculatorPages()
    -- keep 123, f(x) and abc; the CAS and matrix pages make no sense here
    local keep = { pages[1], pages[2], pages[4] }
    for _, page in ipairs(keep) do
        for _, row in ipairs(page.rows) do
            for i, key in ipairs(row) do
                if key.action == "exe" then
                    row[i] = { "OK", action = "exe", style = "accent" }
                elseif key.action == "approx" then
                    row[i] = { "θ" }
                elseif key[1] == "ans" then
                    row[i] = { "t" }
                end
            end
        end
    end
    return keep
end

return Keys
