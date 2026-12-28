#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -f "$test_dir/diagnostics-tests"; rmdir "$test_dir"' EXIT
swiftc -warnings-as-errors Tests/main.swift Sources/Battery*.swift Sources/Diagnostics.swift \
    Sources/Discharge.swift Sources/DiagnosticArchive.swift -o "$test_dir/diagnostics-tests"
"$test_dir/diagnostics-tests"
