#!/bin/sh
# Regression check for the llvm-cov normalization in scripts/clouseau-coverage.sh (run it by hand:
# `sh Tests/AtlantideResilienceTests/clouseau-coverage.int.spec.sh`). It runs the script as a process,
# so no CI workflow invokes it; `swift test` does not see it (excluded in Package.swift).
#
# Finding: main CI 47737767305 failed "LCOV numbers must be nonnegative safe integers" (Clouseau
# src/coverage-lcov.cjs `integer`: /^[0-9]+$/ and Number.isSafeInteger). llvm-cov writes only small line
# numbers and totals, and no BRDA for Swift, so the unsafe field is a DA hit count: a racy counter
# expression wrapped below zero. Observed in candidate run 49698963435 at DA:140 of
# celesti/StreamStallWatchdog.swift (the `return .restart` after lines 136-139, which recorded 14 hits
# instead of the usual 23 because increments were lost).
set -eu
script=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)/scripts/clouseau-coverage.sh
root=/runner/work/atlantide
failures=0
check() { # name expected actual
  if [ "$2" = "$3" ]; then echo "ok - $1"; else
    failures=$((failures + 1)); printf 'not ok - %s\n--- expected\n%s\n--- actual\n%s\n' "$1" "$2" "$3"
  fi
}
run() { printf '%s\n' "$1" | sh "$script" --normalize-lcov "$root"; }

check 'a wrapped 64-bit count on an executed line is saturated at 2^53-1' \
  "$(printf 'SF:celesti/StreamStallWatchdog.swift\nDA:139,14\nDA:140,9007199254740991\nDA:141,1770\nend_of_record')" \
  "$(run "$(printf 'SF:%s/celesti/StreamStallWatchdog.swift\nDA:139,14\nDA:140,18446744073709551615\nDA:141,1770\nend_of_record' "$root")")"

check 'the first unsafe count (2^53) is saturated, the largest safe one is kept' \
  "$(printf 'DA:1,9007199254740991\nDA:2,9007199254740991\nDA:3,9007199254740990')" \
  "$(run "$(printf 'DA:1,9007199254740992\nDA:2,9007199254740991\nDA:3,9007199254740990')")"

check 'leading zeros do not make a safe count look unsafe' \
  "$(printf 'DA:1,00000000000000000042\nDA:2,0')" \
  "$(run "$(printf 'DA:1,00000000000000000042\nDA:2,0')")"

check 'every other record passes through unchanged, so malformed data still fails the gate' \
  "$(printf 'TN:\nFN:3,f\nFNDA:18446744073709551615,f\nDA:1,-1\nDA:2,1.5\nDA:3,x\nBRDA:1,0,0,-\nLF:3\nLH:1\nBRF:0\nBRH:0\nend_of_record')" \
  "$(run "$(printf 'TN:\nFN:3,f\nFNDA:18446744073709551615,f\nDA:1,-1\nDA:2,1.5\nDA:3,x\nBRDA:1,0,0,-\nLF:3\nLH:1\nBRF:0\nBRH:0\nend_of_record')")"

check 'only the workspace prefix of SF paths is removed' \
  "$(printf 'SF:celesti/A.swift\nSF:/elsewhere/celesti/B.swift')" \
  "$(run "$(printf 'SF:%s/celesti/A.swift\nSF:/elsewhere/celesti/B.swift' "$root")")"

if sh "$script" --normalize-lcov </dev/null >/dev/null 2>&1; then
  failures=$((failures + 1)); echo 'not ok - --normalize-lcov without ROOT must fail'
else echo 'ok - --normalize-lcov without ROOT fails'; fi

test "$failures" -eq 0
