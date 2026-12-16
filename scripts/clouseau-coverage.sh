#!/bin/sh
# Export the Swift package's coverage as lcov after `swift test --enable-code-coverage`.
#
# Usage: clouseau-coverage.sh [ROOT]   (ROOT defaults to this repository; CI also runs it on a
# detached base-revision checkout). Writes ROOT/coverage/llvm.lcov (ignored) with workspace-relative
# `SF:` paths so another machine can read it.
#        clouseau-coverage.sh --normalize   (rewrites an lcov stream from stdin to stdout; see below)
#
# Every Swift file under celesti/ is reported. The SwiftPM target compiles only a subset (the rest
# needs tvOS, AVKit or VLC), so llvm-cov cannot see the others. Each of those gets a record with a
# zero-hit `DA` entry for every non-blank, non-comment line: an untested file counts as uncovered
# rather than silently passing. This is a deliberate approximation of its executable lines; it is
# applied identically to the base and the pull request, so the regression comparison stays exact.
# llvm-cov's lcov has no BRDA records, so only lines are measured, never branches.
set -eu

# The Clouseau gate accepts only nonnegative safe integers in DA, BRDA, LF, LH, BRF and BRH, and main
# failed with "LCOV numbers must be nonnegative safe integers" on llvm-cov's raw export. llvm-cov
# derives some counts by subtracting non-atomic profile counters, so one can come out negative or
# wrapped to a huge unsigned value. Rewrite each count as digits only: anything that is not a plain unsigned
# integer becomes 0 (uncovered), a BRDA `-` (not taken) stays 0, and anything longer than 15 digits is
# capped at 2^53-1. Values stay strings, so no awk prints them in exponent notation. Records the gate
# ignores (TN, FN*) are dropped, and LF/LH/BRF/BRH are recomputed from the surviving DA/BRDA records.
normalize() {
  awk -F'[:,]' '
function num(v) { if (v !~ /^[0-9]+$/) return "0"; sub(/^0+/, "", v); if (v == "") return "0"; if (length(v) > 15) return "9007199254740991"; return v }
function flush() { if (inrec) { print "LF:" lf; print "LH:" lh; print "BRF:" brf; print "BRH:" brh; print "end_of_record" } inrec = 0 }
/^SF:/ { flush(); inrec = 1; lf = lh = brf = brh = 0; print; next }
/^DA:/ { c = num($3); print "DA:" num($2) "," c; lf++; if (c != "0") lh++; next }
/^BRDA:/ { c = num($5); print "BRDA:" num($2) "," num($3) "," num($4) "," c; brf++; if (c != "0") brh++; next }
/^end_of_record/ { flush(); next }
'
}
if [ "${1:-}" = --normalize ]; then
  normalize
  exit 0
fi

root=$(CDPATH= cd -- "${1:-$(dirname -- "$0")/..}" && pwd -P)
cd "$root"
bin=$(swift build --show-bin-path)
mkdir -p coverage
find celesti -name '*.swift' | LC_ALL=C sort > coverage/swift-sources.txt
# shellcheck disable=SC2046
xcrun llvm-cov export -format=lcov \
  -instr-profile="$bin/codecov/default.profdata" \
  "$bin/AtlantideResilienceTests.xctest/Contents/MacOS/AtlantideResilienceTests" \
  $(cat coverage/swift-sources.txt) \
  | sed "s#^SF:$root/#SF:#" | normalize > coverage/llvm.lcov
while IFS= read -r file; do
  grep -qx "SF:$file" coverage/llvm.lcov && continue
  {
    echo "SF:$file"
    awk '/[^[:space:]]/ && !/^[[:space:]]*\/\// { print "DA:" NR ",0"; n++ } END { print "LF:" n+0; print "LH:0" }' "$file"
    echo "BRF:0"
    echo "BRH:0"
    echo "end_of_record"
  } >> coverage/llvm.lcov
done < coverage/swift-sources.txt
rm coverage/swift-sources.txt
