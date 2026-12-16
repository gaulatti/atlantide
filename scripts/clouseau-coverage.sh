#!/bin/sh
# Export the Swift package's coverage as lcov after `swift test --enable-code-coverage`.
#
# Usage: clouseau-coverage.sh [ROOT]   (ROOT defaults to this repository; CI also runs it on a
# detached base-revision checkout). Writes ROOT/coverage/llvm.lcov (ignored) with workspace-relative
# `SF:` paths so another machine can read it.
#        clouseau-coverage.sh --normalize-lcov ROOT < raw.lcov > llvm.lcov
# applies only the llvm-cov output normalization below (used by the export and by its regression check,
# Tests/AtlantideResilienceTests/clouseau-coverage.int.spec.sh).
#
# Every Swift file under celesti/ is reported. The SwiftPM target compiles only a subset (the rest
# needs tvOS, AVKit or VLC), so llvm-cov cannot see the others. Each of those gets a record with a
# zero-hit `DA` entry for every non-blank, non-comment line: an untested file counts as uncovered
# rather than silently passing. This is a deliberate approximation of its executable lines; it is
# applied identically to the base and the pull request, so the regression comparison stays exact.
# llvm-cov's lcov has no BRDA records, so only lines are measured, never branches.
#
# Saturated line counts: Swift Testing runs the tests in parallel and the profile counters are not
# atomic, so a counter expression (a parent region minus its children, such as the code after an
# early `return`) can come out negative on an executed line. llvm-cov prints it as an unsigned 64-bit
# wraparound such as `DA:140,18446744073709551615`, which the coverage gate rejects ("LCOV numbers must
# be nonnegative safe integers"); whether it occurs varies from run to run. A `DA` hit count above
# 2^53-1 is therefore written as 2^53-1 (still executed). Nothing else is changed: a malformed record
# still reaches the gate and fails it.
set -eu
normalize() {
  sed "s#^SF:$1/#SF:#" | awk -F, -v max=9007199254740991 '
    /^DA:[0-9]+,[0-9]+$/ {
      n = $2
      sub(/^0+/, "", n)
      if (length(n) > length(max) || (length(n) == length(max) && n > max "")) { print $1 "," max; next }
    }
    { print }
  '
}
if [ "${1-}" = --normalize-lcov ]; then
  test $# -eq 2
  normalize "$2"
  exit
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
  | normalize "$root" > coverage/llvm.lcov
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
