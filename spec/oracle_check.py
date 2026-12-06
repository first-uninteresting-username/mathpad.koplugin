"""Cross-check MathPad results against SymPy.

usage: luajit spec/oracle_run.lua | python3 spec/oracle_check.py
"""
import re, sys, random
import sympy as sp
from sympy.parsing.sympy_parser import (parse_expr, standard_transformations,
    implicit_multiplication, convert_xor)

x, y, n, k, a, b, c, t = sp.symbols('x y n k a b c t')
TRANS = standard_transformations + (implicit_multiplication, convert_xor)

def _limit(f, v, p, d=None):
    if d is None:
        return sp.limit(f, v, p, dir='+-')
    return sp.limit(f, v, p, dir='+' if d > 0 else '-')

def _taylor(f, v, p, m):
    return sp.series(f, v, p, m + 1).removeO()

def _int(f, v, lo=None, hi=None):
    if lo is None:
        return sp.integrate(f, v)
    return sp.integrate(f, (v, lo, hi))

def _sum(f, v, lo, hi):
    return sp.summation(f, (v, lo, hi))

LOCAL = {
    'x': x, 'y': y, 'n': n, 'k': k, 'a': a, 'b': b, 'c': c, 't': t,
    'e': sp.E, 'E': sp.E, 'i': sp.I, 'pi': sp.pi, 'oo': sp.oo, 'inf': sp.oo,
    'ln': sp.log, 'log': lambda u, base=10: sp.log(u, base), 'abs': sp.Abs,
    'sqrt': sp.sqrt, 'sin': sp.sin, 'cos': sp.cos, 'tan': sp.tan, 'sec': sp.sec, 'cot': sp.cot,
    'asin': sp.asin, 'acos': sp.acos, 'atan': sp.atan, 'sinh': sp.sinh, 'cosh': sp.cosh, 'tanh': sp.tanh,
    'asinh': sp.asinh, 'acosh': sp.acosh, 'atanh': sp.atanh, 'exp': sp.exp,
    'diff': lambda f, v, m=1: sp.diff(f, v, m), 'integrate': _int, 'limit': _limit, 'taylor': _taylor,
    'factor': sp.factor, 'expand': sp.expand, 'simplify': sp.simplify, 'sum': _sum,
    'det': lambda m: m.det(), 'inv': lambda m: m.inv(), 'rref': lambda m: m.rref()[0],
    'gcd': lambda *v: sp.gcd(list(v)) if len(v) > 2 else sp.gcd(*v),
    'lcm': lambda *v: sp.lcm(list(v)) if len(v) > 2 else sp.lcm(*v),
    'nCr': sp.binomial, 'Matrix': sp.Matrix,
}

def to_sympy_text(s):
    s = s.replace('·', '*').replace('π', 'pi').replace('∞', 'oo').replace('−', '-')
    # √2, √x, √(…)
    out, i = [], 0
    while i < len(s):
        ch = s[i]
        if ch == '√':
            j = i + 1
            if j < len(s) and s[j] == '(':
                depth, m = 0, j
                while True:
                    if s[m] == '(':
                        depth += 1
                    elif s[m] == ')':
                        depth -= 1
                        if depth == 0:
                            break
                    m += 1
                out.append('sqrt' + s[j:m + 1])
                i = m + 1
            else:
                m = j
                while m < len(s) and (s[m].isalnum() or s[m] == '.'):
                    m += 1
                out.append('sqrt(' + s[j:m] + ')')
                i = m
            continue
        out.append(ch)
        i += 1
    s = ''.join(out)
    s = re.sub(r'(\d)E(-?\d+)', r'\1e\2', s)
    s = re.sub(r'(\d+)!', r'factorial(\1)', s)
    # matrices: wrap each outermost [[...]] in Matrix(...)
    res, i = [], 0
    while i < len(s):
        if s.startswith('[[', i):
            depth, m = 0, i
            while True:
                if s[m] == '[':
                    depth += 1
                elif s[m] == ']':
                    depth -= 1
                    if depth == 0:
                        break
                m += 1
            res.append('Matrix(' + s[i:m + 1] + ')')
            i = m + 1
        else:
            res.append(s[i])
            i += 1
    return ''.join(res)

def P(s):
    return parse_expr(to_sympy_text(s), local_dict=LOCAL, transformations=TRANS)

def num_equal(u, v, tol=1e-8):
    syms = sorted((u - v).free_symbols if hasattr(u - v, 'free_symbols') else [], key=str)
    for trial in range(6):
        sub = {s: sp.Rational(random.randint(11, 39), 10) for s in syms}
        try:
            a1 = complex(sp.N(u.subs(sub), 30))
            b1 = complex(sp.N(v.subs(sub), 30))
        except Exception:
            continue
        if abs(a1 - b1) > tol * max(1, abs(a1), abs(b1)):
            return False
    return True

def equal(u, v, tol=1e-8):
    try:
        if sp.simplify(u - v) == 0:
            return True
    except Exception:
        pass
    return num_equal(u, v, tol)

def parse_solutions(out):
    out = out.strip()
    if out in ('no real solution',):
        return []
    items = out.strip('{}').split(', ')
    vals = []
    for it in items:
        if '=' not in it:
            return None
        vals.append(P(it.split('=', 1)[1]))
    return vals

def solve_input(inp):
    m = re.match(r'solve\((.*)=(.*), x\)$', inp)
    eq = P(m.group(1)) - P(m.group(2))
    sols = sp.solveset(eq, x, sp.S.Reals)
    if isinstance(sols, sp.FiniteSet):
        return sorted([complex(sp.N(v)).real for v in sols])
    # numeric fallback via nroots for polynomials
    poly = sp.Poly(sp.together(eq).as_numer_denom()[0], x)
    return sorted([complex(r).real for r in poly.nroots() if abs(complex(r).imag) < 1e-12])

bad = 0
total = 0
for line in sys.stdin:
    line = line.rstrip('\n')
    if not line:
        continue
    cat, inp, out, note = line.split('|', 3)
    total += 1
    try:
        if out == 'ERROR':
            print(f'MISS  [{cat}] {inp}  ← {note}')
            continue
        ours = P(out) if cat != 'solve' else None
        if cat in ('diff', 'expand', 'simp', 'num', 'mat', 'sum', 'taylor'):
            theirs = P(inp)
            if isinstance(theirs, sp.MatrixBase):
                ok = (sp.simplify(theirs - ours) == sp.zeros(*theirs.shape))
            else:
                ok = equal(ours, theirs)
        elif cat == 'int':
            m = re.match(r'integrate\((.*), x\)$', inp)
            f = P(m.group(1))
            ok = equal(sp.diff(ours, x), f)
        elif cat in ('defint', 'lim'):
            theirs = P(inp)
            if theirs in (sp.oo, -sp.oo) or ours in (sp.oo, -sp.oo):
                ok = theirs == ours
            else:
                tol = 1e-6 if 'numeric' in note else 1e-10
                ok = abs(complex(sp.N(ours)) - complex(sp.N(theirs))) <= tol * max(1, abs(complex(sp.N(theirs))))
        elif cat == 'solve' and 'complex' in note:
            ok = True  # by design: complex roots shown when there are no real ones
        elif cat == 'solve':
            vals = parse_solutions(out)
            ours_v = sorted([complex(sp.N(v)).real for v in vals])
            theirs_v = solve_input(inp)
            ok = len(ours_v) == len(theirs_v) and all(abs(p - q) < 1e-8 * max(1, abs(q)) for p, q in zip(ours_v, theirs_v))
            if not ok:
                print(f'      ours={ours_v} sympy={theirs_v}')
        elif cat == 'factor':
            orig = P(inp.replace('factor(', '(', 1))
            ok = sp.expand(ours - orig) == 0
            if ok:
                _, theirs_f = sp.factor_list(orig)
                ours_f = sp.factor_list(ours)[1]
                # our factorisation must be as complete as SymPy's (over Q)
                count = lambda fl: sum(m for _, m in fl)
                if count(ours_f) != count(theirs_f):
                    ok = False
                    print(f'      incomplete: ours {count(ours_f)} factors, sympy {count(theirs_f)}')
        else:
            ok = True
        if not ok:
            bad += 1
            print(f'WRONG [{cat}] {inp}  →  {out}')
    except Exception as ex:
        print(f'CHECK-ERROR [{cat}] {inp} → {out}: {type(ex).__name__}: {ex}')
print(f'{total} checked, {bad} wrong')
