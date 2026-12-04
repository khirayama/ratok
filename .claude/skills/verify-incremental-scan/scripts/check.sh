#!/bin/sh
# Runs the incremental-scan property against the working tree. Exit 0 = property holds.
#   RATOK_PROPERTY_RUNS=<n>   generated histories per provider and test (default 150)
#   RATOK_PROPERTY_SEED=<s>   first seed (default 1); a failure prints the seed that replays it
set -u
cd "$(dirname "$0")/../../../.."
log=$(mktemp -t ratok-property)
swift test --force-resolved-versions -Xswiftc -warnings-as-errors --filter IncrementalScanProperty > "$log" 2>&1
status=$?
grep -vE '^(\[|Building|Compiling|Write|Emitting|Linking|Planning|◇)' "$log"
rm -f "$log"
exit $status
