#!/bin/sh
# Proves the property can fail: applies each known-bad edit of UsageScanner.swift or LogParser.swift to a
# scratch copy of the repo (never the working tree) and requires the property tests to catch it.
# Usage: check-mutants.sh [scratch-dir]   (default: $TMPDIR/ratok-mutants; reused between runs to keep .build warm)
set -eu
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
scratch=${1:-${TMPDIR:-/tmp}/ratok-mutants}
scanner=Sources/UsageCore/UsageScanner.swift
parser=Sources/UsageCore/LogParser.swift
mkdir -p "$scratch"
rsync -a --delete --exclude dist --exclude .git "$repo/" "$scratch/repo/"
cd "$scratch/repo"
cp "$scanner" "$scratch/original-scanner.swift"
cp "$parser" "$scratch/original-parser.swift"
status=0
# mutant <name> <from> <to> [<from> <to> ...]: every pair is applied to $file (UsageScanner.swift unless
# set), so one mutant can remove several guards.
file=$scanner
mutant() {
    name=$1; shift
    cp "$scratch/original-scanner.swift" "$scanner"
    cp "$scratch/original-parser.swift" "$parser"
    if ! python3 -I -c '
import sys
p, pairs = sys.argv[1], sys.argv[2:]
s = open(p).read()
for a, b in zip(pairs[::2], pairs[1::2]):
    if a not in s: sys.exit(1)
    s = s.replace(a, b, 1)
open(p, "w").write(s)' "$file" "$@"; then
        echo "STALE  $name: pattern not found; update this mutant to the current code"; status=1; return
    fi
    if swift test --force-resolved-versions --filter IncrementalScanProperty > "$scratch/$name.log" 2>&1; then
        echo "MISSED $name: the property passed on broken code ($scratch/$name.log)"; status=1
    else
        seed=$(grep -m1 -oE 'seed [0-9]+, [a-z]+ logs' "$scratch/$name.log" || echo "build or other failure, see $scratch/$name.log")
        echo "caught $name ($seed)"
    fi
}
# The inode, prefix and tail checks overlap: the tail check alone catches every generated replacement
# and rewrite, so the inode and prefix checks are backups that no single-guard mutant can show missing.
mutant ignore-all-rewrite-signals \
    "size < entry.offset || entry.inode != inode ||" "size < entry.offset ||" \
    "!prefix.starts(with: entry.prefix)" "prefix.isEmpty && !prefix.starts(with: entry.prefix)" \
    "rewritten = try file.read(upToCount: entry.tail.count) != entry.tail" "rewritten = try file.read(upToCount: entry.tail.count) == nil"
mutant ignore-rewrite-after-kept-lines "rewritten = try file.read(upToCount: entry.tail.count) != entry.tail" "rewritten = try file.read(upToCount: entry.tail.count) == nil"
mutant drop-partial-line "entry.pending = consumed == buffer.count ? Data() : Data(buffer[consumed...])" "entry.pending = Data()"
mutant forget-carried-bytes "var buffer = entry.pending" "var buffer = Data()"
mutant restart-parser-each-read "if size > entry.offset {" "if size > entry.offset { entry.parsed = ParsedLog(sessionID: url.lastPathComponent)"
# Retention and incremental totals.
mutant keep-pruned-cache-for-earlier-period "|| entry.parsed.prunedBefore > start {" "{"
mutant keep-old-contributions "for id in previous { aggregate.contributors[id]?.removeAll { \$0 == path } }" ""
mutant never-count-due-future-events "let due = aggregate.future[path].map { \$0 <= now } ?? false" "let due = false"
mutant keep-files-that-left-the-period "for path in aggregate.versions.keys where !counted.contains(path) {" "for path in [String]() where !counted.contains(path) {"
mutant ignore-version-changes "if aggregate.versions[path] != entry.version || due {" "if aggregate.versions[path] == nil || due {"
file=$parser
mutant forget-dropped-messages "guard !prunedKeys.contains(key.hashValue) else { return }" ""
cp "$scratch/original-scanner.swift" "$scanner"
cp "$scratch/original-parser.swift" "$parser"
exit $status
