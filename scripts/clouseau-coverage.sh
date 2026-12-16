#!/bin/sh
# Export the Swift package's coverage as lcov after `swift test --enable-code-coverage`.
#
# Usage: clouseau-coverage.sh [ROOT]   (ROOT defaults to this repository; CI also runs it on a
# detached base-revision checkout). Writes ROOT/coverage/llvm.lcov (ignored) with workspace-relative
# `SF:` paths so another machine can read it.
#
# Every Swift file under celesti/ is reported. The SwiftPM target compiles only a subset (the rest
# needs tvOS, AVKit or VLC), so llvm-cov cannot see the others. Each of those gets a record with a
# zero-hit `DA` entry for every non-blank, non-comment line: an untested file counts as uncovered
# rather than silently passing. This is a deliberate approximation of its executable lines; it is
# applied identically to the base and the pull request, so the regression comparison stays exact.
# llvm-cov's lcov has no BRDA records, so only lines are measured, never branches.
#
# `clouseau-coverage.sh --normalize-counts` filters lcov from stdin to stdout and does nothing else.
# The export pipes through it. llvm-cov computes some line counts as counter expressions (a parent
# count minus a child count). The test binary updates profile counters without atomics, so under
# concurrency an increment can be lost and an expression goes negative. llvm-cov then prints it as
# an unsigned 64-bit value, for example `DA:140,18446744073709551614` (2^64 - 2) for a line
# that ran. Clouseau engines up to c9c28e5 accept only safe integers (at most 2^53 - 1, 16 digits)
# and reject the whole report; later engines clamp the count instead. Normalizing here keeps the
# report valid under either pin. No test run reaches 10^15 executions, so a DA count of 16 or more
# digits is such a wrapped value. It is written as 1: the line's counters were nonzero, so it ran,
# and the true count is lost. Every other row passes through unchanged, and a malformed count still
# fails the gate.
set -eu
normalize_counts() {
  awk '
    /^DA:/ {
      n = split(substr($0, 4), f, ",")
      if (n >= 2 && length(f[2]) > 15 && f[2] ~ /^[0-9]+$/) {
        row = "DA:" f[1] ",1"
        for (i = 3; i <= n; i++) row = row "," f[i]
        print row
        next
      }
    }
    { print }
  '
}
if [ "${1-}" = --normalize-counts ]; then
  normalize_counts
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
  | sed "s#^SF:$root/#SF:#" \
  | normalize_counts > coverage/llvm.lcov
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
