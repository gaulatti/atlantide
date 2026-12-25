#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
project="$root/celesti.xcodeproj/project.pbxproj"
resolved="$root/celesti.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
expected_sabella_version="0.2.5"
expected_sabella_revision="3226bfb2a47ffdd89fd0488d02178a819e51a85b"

if grep -Eq 'XCLocalSwiftPackageReference|relativePath = .*sabella' "$project"; then
  echo "Atlantide must not depend on a local Sabella checkout" >&2
  exit 1
fi

grep -Fq 'repositoryURL = "https://github.com/gaulatti/sabella.git";' "$project"
grep -Fq "kind = exactVersion;" "$project"
grep -Fq "version = $expected_sabella_version;" "$project"

jq -e --arg revision "$expected_sabella_revision" --arg version "$expected_sabella_version" '
  .pins | any(
    .identity == "sabella"
    and .kind == "remoteSourceControl"
    and .location == "https://github.com/gaulatti/sabella.git"
    and .state.revision == $revision
    and .state.version == $version
  )
' "$resolved" >/dev/null

if [ -e "$root/celesti.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/workspace-state.json" ] \
  && git -C "$root" ls-files --error-unmatch \
  celesti.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/workspace-state.json \
  >/dev/null 2>&1; then
  echo "machine-specific SwiftPM workspace-state.json must not be tracked" >&2
  exit 1
fi

grep -Fq 'static let productionBaseURL = URL(string: "https://api.celesti.gaulatti.com")!' \
  "$root/celesti/CelestiAPIConfiguration.swift"

echo "source_contract=ok"
echo "sabella_version=$expected_sabella_version"
echo "sabella_revision=$expected_sabella_revision"
