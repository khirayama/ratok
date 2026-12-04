---
name: verify-incremental-scan
description: Check Ratok's incremental log reading (UsageScanner re-reading only what changed in ~/.claude/projects and ~/.codex/sessions every 30 seconds) against a fresh full read, over generated write histories. Use before and after any change to Sources/UsageCore/UsageScanner.swift, the line parsing in Sources/UsageCore/LogParser.swift (ParsedLog.consume, isRelevant, Codex context), or the TokenUsage/UsageEvent types in Models.swift.
---

# Verify incremental scan

## What is verified

**Property.** After any sequence of log writes and scans, the long-lived `UsageScanner` that keeps per-file offsets, partial lines, parser state, pruned events and per-period running totals between scans reports exactly what a brand-new `UsageScanner` reports when it reads every file from byte 0 for the same period and clock: per endpoint, the token totals, the per-model/effort/tool groups, limits, last activity, file count and issues.

**Harm if broken.** The dashboard and menu bar show token counts and costs that drift from the logs (double-counted, lost, or attributed to the wrong model or endpoint) until the app restarts, and nothing on screen says so.

**Method.** Randomized differential testing of the real Swift code (`Tests/UsageCoreTests/IncrementalScanPropertyTests.swift`). No formal verifier runs on Swift, and the risk lives in the real byte handling (`read(url:into:provider:)`, `memchr` splitting, the 256 KiB chunk loop, the cache reset rules in `scanChunk` and `read`) and in the bookkeeping that adds and removes one file's events from a period's totals (`update`), so a hand model would miss it. The oracle is the same code with no cache, which is the promise: caching must not change the answer. This is a bounded check, not a proof.

**Generated histories (bounds).** Per provider (Claude, Codex) and per test, 150 seeds by default; each seed starts two files `a.jsonl` and `b.jsonl` and applies 4 to 14 random steps:

- append any number of bytes of the next log lines, usually ending mid-line;
- replace a file under the same path (rename, new inode) with shorter or longer content, half the time keeping the old file's first one to four lines;
- (second test only) truncate and rewrite a file in place (same inode), with the same kept-lines rule;
- scan with the kept scanner and with a fresh scanner, and compare.

A third test (`incrementalScansMatchAFreshScanAcrossPeriodsAndRetention`) runs the same writes, including in-place rewrites, with 8 to 20 steps, timestamps spread over five days and sometimes up to two hours ahead of the clock, and a scanner with a two-day retention and a three-hour prune interval. Its extra steps:

- set a file's modification date up to five days back, so it leaves a period and, past the retention, the cache;
- scan with the clock moved forward 0–3 hours and a period start chosen from all history, three days, one day (twice as often) and six hours, so the scanner switches between running totals, drops events, counts events whose time has come, and reads files again for a period that reaches further back than what it kept.

The first two tests keep the fixed clock and the whole history on purpose: period switches and aging force full re-reads, which would hide the rewrite bugs those tests exist to catch.

Lines include Claude assistant records from a six-ID pool (streaming repeats, cross-file duplicates, Anthropic and OpenCode Go ID shapes, Claude and non-Claude models, missing model, effort), irrelevant and malformed lines, Codex `session_meta` / `turn_context` / `token_count` with cumulative totals, counter resets and `rate_limits`, and at most one 200–400 KB line per seed so lines straddle the read chunk.

**Not covered.** More than two files or nested directories, the default 32-day retention (the third test uses two days), more than four period starts at once (the scanner keeps at most four running totals), the 16 MiB unterminated-line cap, concurrent writes during a read, `latestCodexLimits` fallback beyond what scans trigger, the claude-limits bridge file, and the app layer (`UsageStore` timers, period switching; `Tests/RatokTests` covers those with a scripted scan). A rewrite that keeps the first 512 bytes and the 512 bytes before the last read offset but changes bytes between them is not detected by design (detecting it would mean re-reading the whole file); the generator does not produce that case.

## How rewrites are detected

`scanChunk` resets a file's cache when it shrank, its inode changed, or it kept its size with a new mtime. `read` additionally compares the first 512 bytes (`prefix`) and the 512 bytes just before the last read offset (`tail`) with what it read last time, and resets on a difference. These guards overlap: the tail check alone catches every generated replacement and rewrite, so the inode and prefix checks are backups that the generator cannot show to be needed one by one. History: until 2026-12-04 an in-place rewrite longer than the read offset kept stale events; the prefix check fixed rewrites that change the file's beginning, and the tail check fixed rewrites that keep the first lines. On 2026-12-04 the scanner also stopped opening non-regular files (a FIFO could block it), reused the Codex fallback limits while the recent rollout files kept the same mtime, size, and inode, and kept a duplicate record's endpoint when a streaming repeat omitted its model. `LimitWindow` also gained a per-window observation time for the status-line bridge. The property covers token accounting; unit tests cover those changes and the limit windows. Later on 2026-12-04 the scanner started dropping events older than the retention (with a tombstone per dropped Claude message, so a late repeat is not counted as new), forgetting files last changed before it, reading a file again when a period starts before what was kept, and keeping per-period totals that are updated only for files whose events changed. Duplicate Claude records now keep the larger record's tokens whole (`UsageEvent.combined`) instead of field-wise maxima.

## Does my change touch it?

```sh
sh .claude/skills/verify-incremental-scan/scripts/sync-status.sh
```

It compares `git hash-object` of each covered file with `covered-files.txt`. Covered code:

- `Sources/UsageCore/UsageScanner.swift`: `scanByEndpoint` (horizon, stale files, running totals), `scanChunk` (size, inode, mtime and pruned-before reset rules, prune), `read(url:into:provider:)` (prefix and tail checks, chunk loop, pending bytes), `update`, `ExactCount`/`Totals`, `build` inside `scanByEndpoint`.
- `Sources/UsageCore/LogParser.swift`: `UsageEvent.combined`, `ParsedLog.isRelevant`, `ParsedLog.consume` and the Claude/Codex branches it calls, `ParsedLog.prune`, `isOpenCodeGoMessage`, `codexLimitWindows`.
- `Sources/UsageCore/Models.swift`: `TokenUsage` arithmetic (`+`, `.delta`, `sum`), `UsageGroup`, `UsageSnapshot`.
- `Tests/UsageCoreTests/IncrementalScanPropertyTests.swift`: the generator and property themselves.

Any CHANGED line means: run the check, and re-read the "Generated histories" list against the new code before trusting a pass.

## Run it

```sh
sh .claude/skills/verify-incremental-scan/scripts/check.sh
```

About 20 seconds with a warm `.build` (the three tests run in parallel in about 4 seconds). It also runs inside `scripts/check.sh` and CI, as part of `swift test`. More histories: `RATOK_PROPERTY_RUNS=2000 sh .../check.sh` (about 30 s of tests; passed on 2026-12-04). Replay a failure: `RATOK_PROPERTY_SEED=<seed> RATOK_PROPERTY_RUNS=1 sh .../check.sh`.

## Read a failure

A failure prints the seed, the step list in file terms (`append 427 bytes to b.jsonl (ends mid-line)`, `replace b.jsonl with a new 258-byte file (new inode, first 812 bytes kept)`, `rewrite a.jsonl in place to 1311 bytes (same inode)`, `scan`), then both scanners' view per endpoint. Compare the two views to see what was lost, doubled, or misgrouped, then walk the steps against `scanChunk` and `read`.

Real bug or test error? Ask whether a person's logs could go through those steps:

- Appends that cut lines anywhere, atomic replacement, and in-place rewrites are real: Claude Code and Codex flush mid-line, and tools and editors replace by rename or rewrite in place. A mismatch there is a product bug. Report it with the steps; do not loosen the comparison or drop the step from the generator.
- A mismatch in a field both scanners compute from the same non-cached input (for example a parse that is wrong on both sides) is not this property's business; the two views will agree and nothing fails.
- If the generator writes something no real log contains (for example a JSON shape Codex never emits) and that alone causes the mismatch, fix the generator in the test file and say so.

## Prove the check still bites

```sh
sh .claude/skills/verify-incremental-scan/scripts/check-mutants.sh
```

Copies the repo to `$TMPDIR/ratok-mutants` (never touches the working tree), applies known-bad edits to `UsageScanner.swift` or `LogParser.swift` one mutant at a time, and requires the property tests to catch each: removing all three rewrite guards together, removing the tail check, dropping the partial-line buffer, not prepending carried bytes, restarting the parser on every read, keeping a pruned cache for an earlier period, keeping a file's old contributions, never counting events whose time has come, keeping files that left the period, ignoring version changes, and forgetting dropped Claude messages. Expect `caught` eleven times (a few minutes warm). The script exits 1 on any `MISSED` or `STALE`; do not pipe it through `tail` without keeping its status. `MISSED` means the generator lost coverage; `STALE` means the code moved and the mutant's text needs updating to the new line. Run it after changing the generator or the covered code. The mutants cover the rewrite, parser, retention and running-total guards. The non-regular-file guard, the Codex fallback cache key, and the endpoint merge are covered by unit tests, not by this property.

## Update after an intended change

1. Run `check.sh`. If it fails, decide per "Read a failure" whether the code or the generator is wrong.
2. If the change adds a new way logs are read or written (a new reset rule, a new record type, a new file layout), add it to the generator in `IncrementalScanPropertyTests.swift` and to "Generated histories" above.
3. Run `check-mutants.sh`; update any `STALE` mutant to the equivalent edit of the new code, and add a mutant for any new guard.
4. Only after 1–3 pass and you have re-read the covered functions against this file, record the new state: `for f in Sources/UsageCore/UsageScanner.swift Sources/UsageCore/LogParser.swift Sources/UsageCore/Models.swift Tests/UsageCoreTests/IncrementalScanPropertyTests.swift; do echo "$f $(git hash-object $f)"; done`, and paste the lines into `covered-files.txt` with today's date and the commit in its comment line.

Last confirmed: 2026-12-04, commit 0b1cf49 plus the uncommitted working-tree edits present that day (hashes in `covered-files.txt`): `RATOK_PROPERTY_RUNS=600` passed for all three tests, and `check-mutants.sh` caught all eleven mutants.
