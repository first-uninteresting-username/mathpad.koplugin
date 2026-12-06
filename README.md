# MathPad for KOReader

A calculator for e-readers running [KOReader](https://koreader.rocks), with:

- **CAS**: exact arithmetic (big integers, fractions, roots, π, complex numbers), simplify, expand, factor, derivatives, integrals, limits, Taylor polynomials, sums, equation solving, matrices and statistics. Results are typeset in 2-D and come with their decimal value.
- **Graphs** of functions, parametric and polar curves, with trace, roots, extrema, intersections, slopes, integrals and a table of values.
- **Programs** in Lua. Programs use the CAS, ask for input, draw graphs, and define functions for the calculator. They run sandboxed with time and memory limits.

Everything runs inside KOReader. There is nothing extra to install.

| Calc | Graph | Program |
|---|---|---|
| ![Calc tab](screenshots/calc.png) | ![Graph tab](screenshots/graph.png) | ![Program tab](screenshots/program.png) |

## Install

Copy the `mathpad.koplugin` folder into KOReader's `plugins` folder (on a Kobo: `.adds/koreader/plugins/`) and restart KOReader. MathPad is in the **Tools** menu, and it is also available as a gesture action ("MathPad").

The `spec/`, `tools/` and `screenshots/` folders are only needed for development, so you can leave them out.

## Calc

Type with the keypad and press **EXE**. The live preview above the input shows how the line will be read, so a missing parenthesis is visible before you evaluate. While the cursor is inside a function call, the line under the input shows that function's arguments.

- Keypad pages: **123** (numbers), **f(x)** (functions), **CAS** (algebra and calculus), **abc** (letters) and **[≡]** (lists, matrices, statistics). Hold a key for the symbol in its corner: ⌫ clears the line, ◀ ▶ jump to its start or end, π gives e, and . gives i.
- The CAS keys wrap what you typed. Type `x^2+1`, press **d/dx**, and the line becomes `diff(x^2+1, x)`. On an empty line they insert a template with the cursor in the gap.
- `a = 5` stores a value and `f(x) = x^2 + 1` defines a function. Any other `=` is an equation, as in `solve(x^2 = 4)`. `ans` is the last result.
- Tap a result to insert it into the input. Hold it to insert the input or the decimal value, copy it, graph it or delete it. Swipe or use the page-turn buttons to scroll the history.
- ≈ (or holding EXE) gives the decimal value only. Decimals like `0.5` make a result approximate; fractions stay exact.
- The angle mode is shown in the title bar (RAD/DEG); tap it to switch.

Some examples:

```
diff(x^3·sin(x), x)             →  x³ cos(x) + 3x² sin(x)
integrate(1/(1+x^2), x, 0, 1)   →  π/4 ≈ 0.7853981634
solve(x^2 − 2 = 0)              →  x = −√2, x = √2
limit((1+1/n)^n, n, ∞)          →  e
factor(x^4 + 4)                 →  (x² − 2x + 2)(x² + 2x + 2)
sum(k^2, k, 1, n)               →  n³/3 + n²/2 + n/6
inv([[1, 2], [3, 4]])           →  [[−2, 1], [3/2, −1/2]]
100!                            →  all 158 digits
```

### Conventions

MathPad works like a graphing calculator in real mode:

- Odd roots of negative numbers are real, so (−8)^(1/3) = −2. Square roots of negative numbers are imaginary, so √(−4) = 2i.
- Variables are real numbers, so √(x²) = |x|.
- `solve` gives real solutions. When a polynomial has none, it shows the complex ones and says so. For trigonometric equations it gives the principal solutions and notes the period.

### Honest limits

- `integrate` returns an antiderivative only when it finds one. Every antiderivative is checked by differentiating it. Definite integrals are compared with a numeric value and fall back to that value, which is then marked as numeric.
- Every limit is checked against the function's values near the point. When MathPad can only estimate a limit numerically, it says so.
- `factor` works over the rationals: factors are found from rational roots and numeric root groupings, and are always confirmed by exact division. `solve` gives exact roots when they come out through factoring, the quadratic formula or a single radical, and numbers otherwise.
- Every exact solution is substituted back into the equation. Solutions that do not satisfy it, such as ones introduced by squaring or that make a denominator zero, are dropped.

## Graph

- Tap **＋ Add a function** for y = f(x). Use **Type…** in the editor for a parametric (x(t), y(t)) or polar (r(θ)) curve. Tap a function to edit it, tap its box to hide it, and hold it to change its line style or delete it.
- Drag to pan and pinch to zoom, or use **−** / **+**. **Fit** fits the y range to the visible curves, **Std** gives −10…10 with equal scales, and **Window** lets you type the ranges. The page-turn buttons zoom.
- Tap near a curve to trace it. ◀ ▶ in the status line step along the curve; tap the middle of the status line to switch curves.
- **Analyze** lists every root, minimum, maximum or intersection in view, and gives values and slopes at x and exact integrals over [a, b] (the area is shaded).
- **Table** shows a table of values.
- Curves break at asymptotes and jumps, so tan(x) and 1/x get no vertical connecting lines. Each curve has its own line style, so they stay distinguishable in greyscale, and colours are used on colour screens.

## Program

Programs are Lua files in a folder of your choice. By default this is `/mnt/onboard/code/mathpad` when a `/mnt/onboard/code` folder exists (Kobo), and `mathpad-programs` in KOReader's data folder otherwise. The first time, a few example programs are copied there. Tap a program to edit it, tap ▶ to run it, and hold it for more options, such as "Run when MathPad opens".

```lua
-- Newton's method, with the derivative from the CAS
local f = expr("x^3 - 2*x - 5")
local df = diff(f, "x")
local x = 2
for step = 1, 6 do
  x = x - f:subs("x", x):value() / df:subs("x", x):value()
  printf("step %d: x = %.15f\n", step, x)
end
plot(f)
```

What programs can use:

- `print`, `printf` and `fmt(x, digits)`; `input("prompt")`, which asks in a dialog
- `plot(f, …)` with Lua functions or expressions, and `point(x, y, label)`
- every calculator command (`diff`, `integrate`, `solve`, `factor`, `det`, `isprime`, …) on exact values: `expr("…")`, `num("1/3")`, `var("x")`. Exact values support `+ − * / ^`, comparisons, `:value()`, `:subs(name, value)` and `:str()`.
- `sin`, `sqrt`, `ln`, … on numbers (in radians) as well as on exact values
- the `math`, `string`, `table`, `coroutine` and `os.clock/time/date` libraries

Programs cannot read or write files, run commands, or use `debug` or FFI. They run with the JIT off and with a time limit (10 s by default) and a memory limit, so an endless loop is stopped and never freezes the reader.

Functions a program defines globally become calculator functions. For example, after running `function hyp(a, b) return sqrt(a^2 + b^2) end`, `hyp(3, 4)` on the Calc tab gives 5.

## Development

The CAS (`mathpad/cas`) is plain Lua with no KOReader dependencies. The interface is in `mathpad/ui`.

```
spec/run.sh          # all tests: golden outputs, sandbox, examples, plot sampling,
                     # 6000 random expressions, bigints vs Python, ~240 problems vs SymPy
spec/run.sh quick    # without the fuzzers and SymPy
tools/emulator.sh    # KOReader (nixpkgs) under Xvfb at the Kobo Libra Colour's size
```

## License

AGPL-3.0-or-later, like KOReader.
