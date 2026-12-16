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
# llvm-cov can report a wrapped 64-bit counter as a `DA` hit count (measured: `DA:140,18446744073709551614`
# in celesti/StreamStallWatchdog.swift). The Clouseau coverage gate rejects any LCOV number past
# JavaScript's safe-integer range, so such a hit count is clamped to 9007199254740991. The line still
# counts as covered, which is how newer gates read it too.
set -eu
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
  | awk -F, -v OFS=, -v max=9007199254740991 '/^DA:/ && $2 ~ /^[0-9]+$/ &&
      (length($2) > length(max) || length($2) == length(max) && ($2 "") > (max "")) { $2 = max } 1' \
  > coverage/llvm.lcov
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
