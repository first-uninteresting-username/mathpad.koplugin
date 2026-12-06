#!/usr/bin/env bash
# Runs the whole test suite. Needs luajit; the SymPy cross-checks need
# python3 with sympy (both via Nix when available).
#   spec/run.sh          everything
#   spec/run.sh quick    without the slow fuzzers and SymPy
set -uo pipefail
cd "$(dirname "$0")/.."
LUAJIT=${LUAJIT:-luajit}
if ! command -v "$LUAJIT" >/dev/null; then LUAJIT="nix shell nixpkgs#luajit -c luajit"; fi
PY='with import (builtins.getFlake "nixpkgs") {}; python3.withPackages (p: [p.sympy])'
fail=0
step() { printf '\n== %s\n' "$1"; }

step "golden outputs"
if diff <($LUAJIT spec/golden_gen.lua) spec/golden.txt; then echo ok; else echo "FAIL (diff above)"; fail=1; fi

step "sandbox"
$LUAJIT spec/test_sandbox.lua | tail -1 | tee /dev/stderr | grep -q " 0 failed" || fail=1

step "example programs"
out=$($LUAJIT spec/test_examples.lua)
echo "$out" | grep "^==" ; echo "$out" | grep -q "\[error\]\|\[stopped\]" && fail=1

step "plot sampling"
$LUAJIT spec/test_plot_sampling.lua | tee /dev/stderr | grep -q FAIL && fail=1

if [ "${1:-}" != quick ]; then
    step "simplifier fuzz (6 × 1000 random expressions)"
    for seed in 1 2 3 5 6 7; do
        $LUAJIT spec/fuzz_simplify.lua $seed 1000 | tail -1
    done | tee /dev/stderr | grep -qv "failures 0" && fail=1

    step "bigint fuzz vs Python"
    $LUAJIT spec/fuzz_bigint.lua 7 > /tmp/mathpad-bigint.txt
    nix shell --impure --expr "$PY" -c python3 spec/check_bigint.py < /tmp/mathpad-bigint.txt | tail -1 | tee /dev/stderr | grep -q "bad 0" || fail=1

    step "SymPy oracle"
    $LUAJIT spec/oracle_run.lua > /tmp/mathpad-oracle.txt
    nix shell --impure --expr "$PY" -c python3 spec/oracle_check.py < /tmp/mathpad-oracle.txt | tail -3
    # one known disagreement: SymPy wrongly returns x = −√2 for ln(x+1) + ln(x−1) = 0
    nix shell --impure --expr "$PY" -c python3 spec/oracle_check.py < /tmp/mathpad-oracle.txt | grep "^WRONG\|^CHECK-ERROR" | grep -v "ln(x+1)+ln(x-1)" && fail=1
fi

echo
if [ $fail = 0 ]; then echo "ALL PASSED"; else echo "SOME TESTS FAILED"; exit 1; fi
