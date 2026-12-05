import Foundation

/// Owns incremental file offsets and parsed usage; disk scanning never blocks the UI actor.
///
/// Memory and work stay bounded by the period rather than by the whole history: events older than
/// `retention` before a scan are dropped from the cache, files last changed before then are
/// forgotten, and the per-endpoint totals for each recent period start are kept up to date by
/// adding and removing only the events of files that changed. A scan may still ask for any `start`:
/// files whose dropped events it would need are read again from the beginning.
public actor UsageScanner {
    private struct CachedFile: Sendable {
        var offset: UInt64 = 0
        var pending = Data()
        var modified: Date = .distantPast
        var inode: UInt64 = 0
        /// The start of the file as last read, used to notice an in-place rewrite.
        var prefix = Data()
        /// The bytes just before `offset`, used to notice an in-place rewrite that kept the first lines.
        var tail = Data()
        var parsed: ParsedLog
        /// Changes whenever the file's events may have changed, so totals are only redone for those files.
        var version = 0
        /// Set off the actor when the events changed; the actor turns it into a new `version`.
        var changed = false
    }

    /// What one slice of the file list found; slices are counted in parallel and merged on the actor.
    private struct ChunkResult: Sendable {
        var entries: [String: CachedFile] = [:]
        var files = 0
        var limits: LimitSnapshot?
        var issues: Set<UsageIssue> = []
    }

    /// One result slot per slice. Each slot is written by exactly one worker, so the buffer needs
    /// no further locking, and the work stays synchronous instead of occupying cooperative threads.
    private final class ChunkBuffer: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<ChunkResult?>
        init(count: Int) {
            buffer = .allocate(capacity: count)
            buffer.initialize(repeating: nil)
        }
        deinit {
            buffer.deinitialize()
            buffer.deallocate()
        }
    }

    /// A token count that can be added to and taken from exactly. Counts are never negative, and
    /// the result saturates at `Int.max` the same way adding the events one by one would.
    private struct ExactCount {
        var low: UInt64 = 0
        var carry = 0
        mutating func add(_ value: Int) {
            let (result, overflow) = low.addingReportingOverflow(UInt64(max(0, value)))
            low = result
            if overflow { carry += 1 }
        }
        mutating func subtract(_ value: Int) {
            let (result, overflow) = low.subtractingReportingOverflow(UInt64(max(0, value)))
            low = result
            if overflow { carry -= 1 }
        }
        var value: Int { carry > 0 || low > UInt64(Int.max) ? .max : Int(low) }
    }

    private struct ExactTokens {
        var input = ExactCount(), output = ExactCount(), cacheRead = ExactCount()
        var cacheWrite = ExactCount(), cacheWrite1h = ExactCount()
        mutating func add(_ tokens: TokenUsage, sign: Int) {
            for (keyPath, value) in [(\ExactTokens.input, tokens.input), (\.output, tokens.output),
                                     (\.cacheRead, tokens.cacheRead), (\.cacheWrite, tokens.cacheWrite),
                                     (\.cacheWrite1h, tokens.cacheWrite1h)] {
                if sign > 0 { self[keyPath: keyPath].add(value) } else { self[keyPath: keyPath].subtract(value) }
            }
        }
        var usage: TokenUsage {
            TokenUsage(input: input.value, output: output.value, cacheRead: cacheRead.value,
                       cacheWrite: cacheWrite.value, cacheWrite1h: cacheWrite1h.value)
        }
    }

    /// One endpoint's figures over the events in a period.
    private struct Totals {
        var count = 0
        var tokens = ExactTokens()
        var groups: [UsageGroup: (tokens: ExactTokens, count: Int)] = [:]
        /// The latest event date, or an upper bound of it when `lastActivityExact` is false.
        var lastActivity = Date.distantPast
        var lastActivityExact = true

        mutating func apply(_ event: UsageEvent, sign: Int) {
            count += sign
            tokens.add(event.tokens, sign: sign)
            if event.tokens.total > 0 {
                var group = groups[event.group] ?? (ExactTokens(), 0)
                group.tokens.add(event.tokens, sign: sign)
                group.count += sign
                groups[event.group] = group.count > 0 ? group : nil
            }
            if sign > 0 {
                if event.date >= lastActivity { lastActivity = event.date; lastActivityExact = true }
            } else if event.date >= lastActivity {
                // The latest event left; the next one is looked up only if nothing later arrives.
                lastActivityExact = false
            }
        }
    }

    /// The events of one period start, combined across files and kept current as files change.
    private struct Aggregate {
        var now: Date
        var lastUsed: Int
        /// The cache version each contributing file was counted at.
        var versions: [String: Int] = [:]
        /// The event IDs each file contributed.
        var ids: [String: [String]] = [:]
        /// Files with events after `now`, by the earliest such date; they are counted again once it passes.
        var future: [String: Date] = [:]
        /// The files that hold each event ID, in path order so the combined record does not depend on history.
        var contributors: [String: [String]] = [:]
        var merged: [String: UsageEvent] = [:]
        var totals: [Provider: Totals] = [:]
    }

    private struct AggregateKey: Hashable {
        var root: String
        var provider: Provider
        var start: Date
    }

    private var cache: [String: CachedFile] = [:]
    private var nextVersion = 1
    private var aggregates: [AggregateKey: Aggregate] = [:]
    private var aggregateUses = 0
    /// Periods counted at once: the dashboard's and the menu bar's, with room for a switch between them.
    private static let maximumAggregates = 4
    /// How far back events stay cached; covers every `UsagePeriod`.
    private let retention: TimeInterval
    /// Dropping old events walks a file's events, so it is done at most this often per file.
    private let pruneInterval: TimeInterval
    /// Events looked at while updating totals, for tests that check a scan does not redo them all.
    private(set) var eventsVisited = 0

    /// The recent Codex rollouts the fallback limits read last covered, with the metadata that
    /// identifies their content. Rollout files can be large; unchanged files need no re-read.
    private struct FallbackFile: Equatable {
        var path: String
        var modified: Date
        var size: UInt64
        var inode: UInt64
        /// The first and last bytes, so a rewrite that keeps the size and modification date is still seen.
        var head: Data
        var tail: Data
    }
    private var codexFallbackFiles: [FallbackFile] = []
    private var codexFallbackLimits: LimitSnapshot?
    private var codexFallbackCheckedAt = Date.distantPast

    public init() { self.init(retention: 32 * 86_400, pruneInterval: 86_400) }

    init(retention: TimeInterval, pruneInterval: TimeInterval) {
        self.retention = retention
        self.pruneInterval = pruneInterval
    }

    public func scan(provider: Provider, root: URL, start: Date, now: Date = Date(), bridge: URL? = nil) async -> UsageSnapshot {
        await scanByEndpoint(provider: provider, root: root, start: start, now: now, bridge: bridge)[provider] ?? UsageSnapshot()
    }

    /// Splits one log source into the API endpoints each request actually used. Claude Code
    /// message IDs distinguish Anthropic from OpenCode Go, and Codex records `model_provider`.
    /// `progress` receives the figures counted so far, at most a few times a second, so a long
    /// scan can show numbers while it runs.
    public func scanByEndpoint(provider: Provider, root: URL, start: Date, now: Date = Date(), bridge: URL? = nil,
                               progress: (@Sendable ([Provider: UsageSnapshot]) async -> Void)? = nil) async -> [Provider: UsageSnapshot] {
        var empty = UsageSnapshot()
        empty.endpoint = provider
        guard FileManager.default.fileExists(atPath: root.path) else {
            empty.issues = [.noUsageLogs(providerName: provider.name)]
            if let bridge { empty.limits = readBridge(bridge) }
            // Report the (empty) result so the caller does not keep showing a loading state.
            await progress?([provider: empty])
            return [provider: empty]
        }
        guard let listing = logFiles(under: root, provider: provider) else {
            empty.issues = [.unreadableLogFolder]
            await progress?([provider: empty])
            return [provider: empty]
        }
        let bridgeLimits = bridge.flatMap { readBridge($0) }
        let activePaths = Set(listing.urls.map(\.path))
        var issues = Set<UsageIssue>()
        // Events before this are not needed by this scan or by any usual period.
        let horizon = min(start, now.addingTimeInterval(-retention))

        // The directory walk already prefetched modification dates: reading them adds no stat, and
        // files older than the period never need to be opened.
        var candidates: [(url: URL, modified: Date)] = []
        var recentFiles: [(url: URL, modified: Date)] = []
        var stale: Set<String> = []
        for url in listing.urls {
            let modified: Date
            do {
                modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    ?? .distantPast
            } catch {
                issues.insert(.unreadableLogs)
                continue
            }
            if provider == .codex { recentFiles.append((url, modified)) }
            // Old files cannot have newer events; Codex directory dates alone don't cover resumed sessions.
            if modified >= start { candidates.append((url, modified)) }
            // A file last changed before the horizon cannot hold events for this or any usual period.
            else if modified < horizon { stale.insert(url.path) }
        }
        recentFiles.sort { $0.modified > $1.modified }
        if recentFiles.count > 8 { recentFiles.removeLast(recentFiles.count - 8) }

        // Periods that start before the horizon would need events about to be dropped.
        aggregates = aggregates.filter { $0.key.start >= horizon }
        let key = AggregateKey(root: root.path, provider: provider, start: start)
        var aggregate = aggregates.removeValue(forKey: key).flatMap { $0.now <= now ? $0 : nil }
            ?? Aggregate(now: now, lastUsed: 0)
        aggregateUses += 1
        aggregate.lastUsed = aggregateUses
        aggregate.now = now

        var limits: LimitSnapshot?
        var files = 0
        var counted: Set<String> = []

        func apply(_ part: ChunkResult) {
            for (path, entry) in part.entries {
                var entry = entry
                if entry.changed {
                    entry.version = nextVersion
                    nextVersion += 1
                    entry.changed = false
                }
                cache[path] = entry
                counted.insert(path)
            }
            files += part.files
            issues.formUnion(part.issues)
            if let partLimits = part.limits, limits == nil || partLimits.observedAt > limits!.observedAt {
                limits = partLimits
            }
            // Totals are redone only for files whose events changed, or whose future events are now due.
            for path in part.entries.keys.sorted() {
                guard let entry = cache[path] else { continue }
                let due = aggregate.future[path].map { $0 <= now } ?? false
                if aggregate.versions[path] != entry.version || due {
                    update(&aggregate, path: path, entry: entry, start: start, now: now)
                }
            }
        }

        // Everything after the file walk, so partial and final results are built the same way.
        func build(final: Bool) -> [Provider: UsageSnapshot] {
            var snapshots: [Provider: UsageSnapshot] = [:]
            for (endpoint, totals) in aggregate.totals where totals.count > 0 {
                var snapshot = UsageSnapshot()
                snapshot.endpoint = endpoint
                snapshot.tokens = totals.tokens.usage
                snapshot.usageByGroup = totals.groups.mapValues(\.tokens.usage)
                if !totals.lastActivityExact {
                    var latest = Date.distantPast
                    for event in aggregate.merged.values where event.endpoint == endpoint { latest = max(latest, event.date) }
                    aggregate.totals[endpoint]?.lastActivity = latest
                    aggregate.totals[endpoint]?.lastActivityExact = true
                    snapshot.lastActivity = latest
                } else {
                    snapshot.lastActivity = totals.lastActivity
                }
                snapshot.files = snapshot.tokens.total > 0 ? files : 0
                snapshots[endpoint] = snapshot
            }
            var allIssues = issues
            if listing.enumerationFailed { allIssues.insert(.unreadableFolders) }
            var effectiveLimits = limits
            // Reading the newest rollouts again is only needed once the walk has finished.
            if final, provider == .codex, effectiveLimits == nil {
                let files = recentFiles.map { fallbackFile($0.url, modified: $0.modified) }
                let changed = files != codexFallbackFiles
                // A nil answer is retried occasionally in case a recorded timestamp was ahead of now.
                let retry = codexFallbackLimits == nil
                    && now.timeIntervalSince(codexFallbackCheckedAt) >= 300
                if changed || retry {
                    codexFallbackFiles = files
                    codexFallbackCheckedAt = now
                    var found: LimitSnapshot?
                    for candidate in recentFiles {
                        if let fresh = latestCodexLimits(candidate.url, now: now),
                           found == nil || fresh.observedAt > found!.observedAt {
                            found = fresh
                        }
                    }
                    codexFallbackLimits = found
                }
                effectiveLimits = codexFallbackLimits
            }
            if bridge != nil { effectiveLimits = bridgeLimits }

            // The log provider owns the files/issues/limits; other endpoints found in the same
            // logs (for example OpenCode Go inside Claude Code) get their tokens only.
            var primary = snapshots[provider] ?? UsageSnapshot()
            primary.endpoint = provider
            primary.files = primary.tokens.total > 0 ? files : 0
            primary.issues = allIssues.sorted()
            primary.limits = effectiveLimits
            if !primary.issues.isEmpty { primary.files = files }
            snapshots[provider] = primary
            return snapshots
        }

        var lastProgress = Date.distantPast
        if !candidates.isEmpty {
            let parallelism = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))
            var index = 0
            var slice = 8
            // The first batch is small so figures land quickly; later batches grow so the cores
            // stay busy without paying per-task overhead for every file.
            while index < candidates.count {
                var batch: [[(url: URL, modified: Date)]] = []
                while batch.count < parallelism, index < candidates.count {
                    let end = min(index + slice, candidates.count)
                    batch.append(Array(candidates[index..<end]))
                    index = end
                }
                slice = min(slice * 2, 512)
                let chunks = batch
                // Each chunk gets only the cache entries it needs; merging stays on the actor.
                let cachedChunks: [[String: CachedFile]] = chunks.map { chunk in
                    var cached: [String: CachedFile] = [:]
                    for file in chunk { cached[file.url.path] = cache[file.url.path] }
                    return cached
                }
                let results = ChunkBuffer(count: chunks.count)
                let (pruneInterval, scanStart) = (self.pruneInterval, start)
                DispatchQueue.concurrentPerform(iterations: chunks.count) { position in
                    results.buffer[position] = Self.scanChunk(chunks[position], cache: cachedChunks[position],
                                                              root: root, provider: provider, start: scanStart, now: now,
                                                              horizon: horizon, pruneInterval: pruneInterval)
                }
                for part in results.buffer {
                    if let part { apply(part) }
                }
                if let progress, Date().timeIntervalSince(lastProgress) >= 0.3 {
                    lastProgress = Date()
                    await progress(build(final: false))
                }
            }
        }
        // Files no longer in the period, unreadable this time, or gone take their events with them.
        for path in aggregate.versions.keys where !counted.contains(path) {
            update(&aggregate, path: path, entry: nil, start: start, now: now)
        }
        cache = cache.filter { path, _ in
            !path.hasPrefix(root.path + "/") || (activePaths.contains(path) && !stale.contains(path))
        }
        let result = build(final: true)
        aggregates[key] = aggregate
        if aggregates.count > Self.maximumAggregates,
           let oldest = aggregates.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            aggregates.removeValue(forKey: oldest)
        }
        return result
    }

    /// Replaces what one file contributes to a period's totals. Only that file's events and the
    /// records they share an ID with are looked at.
    private func update(_ aggregate: inout Aggregate, path: String, entry: CachedFile?, start: Date, now: Date) {
        var events: [String] = []
        var future: Date?
        for (id, event) in entry?.parsed.events ?? [:] where event.date >= start {
            if event.date <= now { events.append(id) } else { future = min(future ?? event.date, event.date) }
        }
        eventsVisited += entry?.parsed.events.count ?? 0
        let previous = aggregate.ids[path] ?? []
        for id in previous { aggregate.contributors[id]?.removeAll { $0 == path } }
        for id in events {
            var paths = aggregate.contributors[id] ?? []
            paths.insert(path, at: paths.firstIndex { $0 > path } ?? paths.count)
            aggregate.contributors[id] = paths
        }
        if let entry {
            aggregate.versions[path] = entry.version
            aggregate.ids[path] = events
            aggregate.future[path] = future
        } else {
            aggregate.versions.removeValue(forKey: path)
            aggregate.ids.removeValue(forKey: path)
            aggregate.future.removeValue(forKey: path)
        }
        for id in Set(previous).union(events) {
            var combined: UsageEvent?
            for contributor in aggregate.contributors[id] ?? [] {
                guard let event = cache[contributor]?.parsed.events[id], event.date >= start, event.date <= now else { continue }
                combined = combined.map { $0.combined(with: event) } ?? event
            }
            eventsVisited += 1
            if aggregate.contributors[id]?.isEmpty == true { aggregate.contributors.removeValue(forKey: id) }
            let old = aggregate.merged[id]
            guard old != combined else { continue }
            if let old {
                aggregate.totals[old.endpoint]?.apply(old, sign: -1)
                if aggregate.totals[old.endpoint]?.count == 0 { aggregate.totals.removeValue(forKey: old.endpoint) }
            }
            if let combined { aggregate.totals[combined.endpoint, default: Totals()].apply(combined, sign: 1) }
            aggregate.merged[id] = combined
        }
    }

    /// Reads one slice of files. Runs off the actor, so its cache is a snapshot of the entries it needs.
    private nonisolated static func scanChunk(
        _ candidates: [(url: URL, modified: Date)],
        cache: [String: CachedFile],
        root: URL,
        provider: Provider,
        start: Date,
        now: Date,
        horizon: Date,
        pruneInterval: TimeInterval
    ) -> ChunkResult {
        var result = ChunkResult()
        let manager = FileManager.default
        for candidate in candidates {
            let url = candidate.url
            do {
                let attrs = try manager.attributesOfItem(atPath: url.path)
                guard try Self.isRegularLogFile(url, attributes: attrs, manager: manager) else {
                    // A FIFO or device would block FileHandle forever.
                    result.issues.insert(.unreadableLogs)
                    continue
                }
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                let sessionID = Self.sessionID(for: url, root: root, provider: provider)
                let cached = cache[url.path]
                var entry = cached ?? CachedFile(parsed: ParsedLog(sessionID: sessionID))
                if size < entry.offset || entry.inode != inode || (size == entry.offset && candidate.modified != entry.modified)
                    // Events this period needs were dropped; only a full read brings them back.
                    || entry.parsed.prunedBefore > start {
                    entry = CachedFile(parsed: ParsedLog(sessionID: sessionID))
                }
                let revision = entry.parsed.revision
                if size > entry.offset {
                    try read(url: url, into: &entry, provider: provider)
                }
                // A new, reset or rewritten file has no version yet; any new or changed record bumps the revision.
                entry.changed = entry.version == 0 || entry.parsed.revision != revision
                if horizon.timeIntervalSince(entry.parsed.prunedBefore) >= pruneInterval {
                    // Only events before every period still counted are dropped, so totals do not change.
                    entry.parsed.prune(before: horizon)
                }
                entry.modified = candidate.modified; entry.inode = inode
                result.entries[url.path] = entry
                result.files += 1
                if let entryLimits = entry.parsed.limits, entryLimits.observedAt <= now,
                   result.limits == nil || entryLimits.observedAt > result.limits!.observedAt {
                    result.limits = entryLimits
                }
                if entry.parsed.malformedLines > 0 { result.issues.insert(.malformedLogLines) }
            } catch {
                result.issues.insert(.unreadableLogs)
            }
        }
        return result
    }

    /// A FIFO, socket, or device would block `FileHandle` forever, so only regular files are read.
    /// A symlink is followed only when its target is a regular file.
    nonisolated static func isRegularLogFile(_ url: URL, attributes: [FileAttributeKey: Any],
                                             manager: FileManager = .default) throws -> Bool {
        let type = attributes[.type] as? FileAttributeType
        guard type == .typeSymbolicLink else { return type == .typeRegular }
        let target = url.resolvingSymlinksInPath()
        let targetAttributes = try manager.attributesOfItem(atPath: target.path)
        return targetAttributes[.type] as? FileAttributeType == .typeRegular
    }

    /// A line larger than this is treated as corrupt, so one bad log file cannot buffer forever.
    private static let maximumLineBytes = 16 << 20
    /// Appends leave bytes already read untouched, so this much of the start, and of the bytes
    /// before the read offset, identifies a rewrite.
    private static let prefixBytes = 512

    /// Appends new bytes to a file's cache entry, parsing only the lines that carry usage.
    private nonisolated static func read(url: URL, into entry: inout CachedFile, provider: Provider) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // A file truncated and rewritten in place keeps its inode and can end up longer than the
        // cached offset, which the size/inode check in `scanChunk` cannot see. Appends leave the
        // beginning untouched, so comparing a small prefix catches that rewrite cheaply.
        let prefix = try file.read(upToCount: Self.prefixBytes) ?? Data()
        var rewritten = !entry.prefix.isEmpty && !prefix.starts(with: entry.prefix)
        // A rewrite that keeps the first lines shows up where the last read ended instead: appends
        // never change bytes already read, so the bytes just before the offset must still be there.
        if !rewritten, !entry.tail.isEmpty {
            try file.seek(toOffset: entry.offset - UInt64(entry.tail.count))
            rewritten = try file.read(upToCount: entry.tail.count) != entry.tail
        }
        if rewritten { entry = CachedFile(parsed: ParsedLog(sessionID: entry.parsed.sessionID)) }
        entry.prefix = prefix
        try file.seek(toOffset: entry.offset)
        while let chunk = try file.read(upToCount: 262_144), !chunk.isEmpty {
            entry.offset += UInt64(chunk.count)
            entry.tail = chunk.count >= Self.prefixBytes
                ? Data(chunk.suffix(Self.prefixBytes)) : Data((entry.tail + chunk).suffix(Self.prefixBytes))
            var buffer = entry.pending
            buffer.append(chunk)
            var consumed = 0
            // memchr/memmem instead of Collection.firstIndex: logs are gigabytes of conversation
            // text, and the generic search is an order of magnitude slower.
            buffer.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count, let hit = memchr(base + offset, 10, raw.count - offset) {
                    let end = UnsafeRawPointer(hit) - base
                    if ParsedLog.isRelevant(base + offset, end - offset, provider: provider) {
                        entry.parsed.consume(Data(bytes: base + offset, count: end - offset), provider: provider)
                    }
                    offset = end + 1
                }
                consumed = offset
            }
            entry.pending = consumed == buffer.count ? Data() : Data(buffer[consumed...])
            if entry.pending.count > Self.maximumLineBytes {
                // Discard an unterminated line instead of growing without bound; the fragment
                // cannot be valid JSON anyway, and the next scan picks up after it.
                entry.pending = Data()
                entry.parsed.malformedLines += 1
            }
        }
    }

    /// Every Antigravity transcript is named `transcript.jsonl`, so the conversation's relative path
    /// distinguishes steps across conversations.
    private nonisolated static func sessionID(for url: URL, root: URL, provider: Provider) -> String {
        guard provider == .antigravity else { return url.lastPathComponent }
        let prefix = root.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// NSEnumerator cannot be iterated from async code, and a scan needs its file list up front anyway.
    private func logFiles(under root: URL, provider: Provider) -> (urls: [URL], enumerationFailed: Bool)? {
        var failed = false
        // Antigravity stores transcripts inside hidden `.system_generated/logs/` directories.
        let options: FileManager.DirectoryEnumerationOptions = provider == .antigravity ? [] : [.skipsHiddenFiles]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey],
            options: options, errorHandler: { _, _ in failed = true; return true }) else { return nil }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            if provider == .antigravity {
                // Skip `transcript_full.jsonl` (same turns with full content) and unrelated files.
                if url.lastPathComponent == "transcript.jsonl" { urls.append(url) }
            } else if url.pathExtension == "jsonl" {
                urls.append(url)
            }
        }
        return (urls, failed)
    }

    private func fallbackFile(_ url: URL, modified: Date) -> FallbackFile {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        var head = Data(), tail = Data()
        if (try? Self.isRegularLogFile(url, attributes: attributes)) == true,
           let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            head = (try? handle.read(upToCount: Self.prefixBytes)) ?? Data()
            if size > UInt64(Self.prefixBytes), (try? handle.seek(toOffset: size - UInt64(Self.prefixBytes))) != nil {
                tail = (try? handle.read(upToCount: Self.prefixBytes)) ?? Data()
            }
        }
        return FallbackFile(path: url.path, modified: modified, size: size,
                            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                            head: head, tail: tail)
    }

    private func latestCodexLimits(_ url: URL, now: Date) -> LimitSnapshot? {
        // The fallback list is built before scanChunk's guard, so check the type here too.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (try? Self.isRegularLogFile(url, attributes: attrs)) == true else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard var position = try? handle.seekToEnd() else { return nil }
        var carry = Data()
        let marker = Data("\"rate_limits\"".utf8)
        while position > 0 {
            let count = min(position, 262_144)
            position -= count
            do {
                try handle.seek(toOffset: position)
                guard var block = try handle.read(upToCount: Int(count)) else { return nil }
                block.append(carry)
                let lines = block.split(separator: 10, omittingEmptySubsequences: false)
                let complete = position == 0 ? lines[...] : lines.dropFirst()
                for line in complete.reversed() where line.range(of: marker) != nil {
                    var parsed = ParsedLog(sessionID: url.lastPathComponent)
                    parsed.consume(Data(line), provider: .codex)
                    if let limits = parsed.limits, limits.observedAt <= now { return limits }
                }
                carry = position == 0 ? Data() : Data(lines.first ?? Data.SubSequence())
            } catch { return nil }
        }
        return nil
    }

    private func readBridge(_ url: URL) -> LimitSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LimitSnapshot.self, from: data)
    }
}
