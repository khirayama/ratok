import Foundation
import Testing
@testable import UsageCore

// Differential check for UsageScanner's incremental reads.
//
// Property: after any sequence of log writes, a long-lived scanner that re-reads only what changed
// reports exactly what a brand-new scanner reports when it reads every file from the start.
// Generated writes cut lines at any byte, cross the 256 KiB read chunk, repeat Claude message IDs
// across files, reset Codex counters, and replace files under the same path. A third test also moves
// the clock forward, switches between period starts, drops events past a short retention, and ages
// files out of the period.

/// Deterministic generator, so a seed in a failure message replays the same run.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Everything one file will ever contain, written to disk a prefix at a time.
private struct LogStream {
    var bytes = Data()
    var written = 0
}

private struct Writer {
    let provider: Provider
    var rng: SplitMix64
    let now: Date
    /// Spread timestamps over several days and sometimes ahead of the clock, around period starts and the retention.
    var spread = false
    var codexTotals = (input: 0, output: 0, cached: 0)
    var hugeLinesLeft = 1

    private mutating func timestamp() -> String {
        let offset = !spread ? -Int.random(in: 60...86_000, using: &rng)
            : Int.random(in: 0..<10, using: &rng) == 0 ? Int.random(in: 1...7_200, using: &rng)
            : -Int.random(in: 60...(5 * 86_400), using: &rng)
        let date = now.addingTimeInterval(Double(offset))
        return ISO8601DateFormatter.string(from: date, timeZone: .gmt, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
    }

    /// Occasionally a line long enough to straddle UsageScanner's 256 KiB read chunk.
    private mutating func padding() -> String {
        if hugeLinesLeft > 0, Int.random(in: 0..<12, using: &rng) == 0 {
            hugeLinesLeft -= 1
            return String(repeating: "x", count: Int.random(in: 200_000...400_000, using: &rng))
        }
        return String(repeating: "y", count: Int.random(in: 0...300, using: &rng))
    }

    private func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    mutating func line() -> Data {
        var line: Data
        switch provider {
        case .claude: line = claudeLine()
        case .codex: line = codexLine()
        case .antigravity: line = antigravityLine()
        case .openCodeGo: line = Data()
        }
        line.append(10)
        return line
    }

    private mutating func claudeLine() -> Data {
        switch Int.random(in: 0..<10, using: &rng) {
        case 0:
            return json(["type": "user", "timestamp": timestamp(), "message": ["content": padding()]])
        case 1:
            return Data("{\"type\":\"assistant\",\"usage\":".utf8) // malformed: counted as an issue on both sides
        default:
            // A small ID pool, so streaming repeats and cross-file duplicates happen often.
            let ids = ["msg_01AAAAAAAAAAAAAAAAAAAAAA", "msg_01BBBBBBBBBBBBBBBBBBBBBB", "msg_01CCCCCCCCCCCCCCCCCCCCCC",
                       "msg_01DDDDDDDDDDDDDDDDDDDDDD", "0123456789abcdef0123456789abcdef0123456789abcdef",
                       "msg_0123456789abcdef0123456789abcdef"]
            let models: [String?] = ["claude-opus-5-5", "claude-sonnet-5-5", "kimi-k3", nil]
            var message: [String: Any] = [
                "id": ids.randomElement(using: &rng)!,
                "usage": ["input_tokens": Int.random(in: 0...5_000, using: &rng),
                          "output_tokens": Int.random(in: 0...5_000, using: &rng),
                          "cache_read_input_tokens": Int.random(in: 0...9_000, using: &rng),
                          "cache_creation_input_tokens": Int.random(in: 0...2_000, using: &rng)],
                "content": padding()]
            message["model"] = models.randomElement(using: &rng)!
            var object: [String: Any] = ["type": "assistant", "timestamp": timestamp(), "message": message,
                                         "requestId": "req_\(Int.random(in: 0..<3, using: &rng))"]
            if Bool.random(using: &rng) { object["perTurnEffort"] = ["low", "high"].randomElement(using: &rng)! }
            return json(object)
        }
    }

    private mutating func codexLine() -> Data {
        switch Int.random(in: 0..<10, using: &rng) {
        case 0:
            return json(["type": "session_meta", "timestamp": timestamp(),
                         "payload": ["id": "s", "model_provider": ["openai", "opencode-go"].randomElement(using: &rng)!]])
        case 1:
            return json(["type": "turn_context", "timestamp": timestamp(),
                         "payload": ["model": ["gpt-5.5", "gpt-6-sol"].randomElement(using: &rng)!,
                                     "effort": ["low", "high"].randomElement(using: &rng)!]])
        case 2:
            return json(["type": "response_item", "timestamp": timestamp(), "payload": ["text": padding()]])
        default:
            if Int.random(in: 0..<8, using: &rng) == 0 { codexTotals = (0, 0, 0) } // a counter reset
            let last = (input: Int.random(in: 0...4_000, using: &rng), output: Int.random(in: 0...2_000, using: &rng))
            codexTotals.input += last.input; codexTotals.output += last.output; codexTotals.cached += last.input / 2
            var payload: [String: Any] = [
                "type": "token_count",
                "info": ["total_token_usage": ["input_tokens": codexTotals.input, "output_tokens": codexTotals.output,
                                               "cached_input_tokens": codexTotals.cached],
                         "last_token_usage": ["input_tokens": last.input, "output_tokens": last.output,
                                              "cached_input_tokens": last.input / 2]]]
            if Bool.random(using: &rng) {
                payload["rate_limits"] = ["primary": ["used_percent": Double(Int.random(in: 0...100, using: &rng)),
                                                      "window_minutes": 300]]
            }
            return json(["type": "event_msg", "timestamp": timestamp(), "payload": payload])
        }
    }

    private mutating func antigravityLine() -> Data {
        switch Int.random(in: 0..<10, using: &rng) {
        case 0:
            return json(["step_index": Int.random(in: 0..<6, using: &rng), "type": "GENERIC",
                         "created_at": timestamp(), "content": padding()])
        case 1:
            return Data("{\"type\":\"PLANNER_RESPONSE\",\"input_tokens\":".utf8)
        case 2:
            return json(["step_index": Int.random(in: 0..<6, using: &rng), "type": "PLANNER_RESPONSE",
                         "created_at": timestamp(), "content": padding()])
        default:
            let models: [String?] = ["gemini-4-neon-high", "gemini-4-hydrogen-xhigh", "claude-opus-5-5-medium",
                                     "gemini-pro-orchestrator-neon", nil]
            var object: [String: Any] = [
                "step_index": Int.random(in: 0..<6, using: &rng),
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "created_at": timestamp(),
                "input_tokens": Int.random(in: 0...5_000, using: &rng),
                "cache_read_tokens": Int.random(in: 0...9_000, using: &rng),
                "output_tokens": Int.random(in: 0...5_000, using: &rng),
                "content": padding(),
            ]
            object["model"] = models.randomElement(using: &rng)!
            return json(object)
        }
    }

    mutating func stream(lines: Int) -> LogStream {
        var stream = LogStream()
        for _ in 0..<lines { stream.bytes.append(line()) }
        return stream
    }
}

/// The endpoint figures a user sees, in a comparable form.
private func view(_ snapshots: [Provider: UsageSnapshot]) -> String {
    snapshots.keys.sorted { $0.rawValue < $1.rawValue }.map { endpoint in
        let s = snapshots[endpoint]!
        let groups = s.usageByGroup.map { "\($0.key.model ?? "-")/\($0.key.effort ?? "-")/\($0.key.tool.map { "\($0)" } ?? "-")=\($0.value)" }.sorted()
        return "\(endpoint.rawValue): tokens=\(s.tokens) groups=\(groups) limits=\(String(describing: s.limits)) "
            + "last=\(String(describing: s.lastActivity)) files=\(s.files) issues=\(s.issues)"
    }.joined(separator: "\n")
}

private enum Mutation { case appendOnly, withInPlaceRewrite, withPeriodsAndRetention }

/// Half the time, the first one to four lines of a file's content, as a tool rewriting a log keeps
/// its header; then the beginning of the file alone cannot tell the new content apart.
private func keptLines(of stream: LogStream, rng: inout SplitMix64) -> Data {
    guard Bool.random(using: &rng) else { return Data() }
    return stream.bytes.split(separator: 10, omittingEmptySubsequences: false)
        .prefix(Int.random(in: 1...4, using: &rng))
        .reduce(into: Data()) { $0.append(contentsOf: $1); $0.append(10) }
}

/// Runs one generated history and returns nil, or the counterexample in the code's terms.
private func counterexample(seed: UInt64, provider: Provider, mutations: Mutation) async throws -> String? {
    var rng = SplitMix64(state: seed)
    let now = Date()
    let periods = mutations == .withPeriodsAndRetention
    var writer = Writer(provider: provider, rng: SplitMix64(state: seed ^ 0xA5A5), now: now, spread: periods)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-property-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let names = provider == .antigravity
        ? ["a/.system_generated/logs/transcript.jsonl", "b/.system_generated/logs/transcript.jsonl"]
        : ["a.jsonl", "b.jsonl"]
    var streams = [writer.stream(lines: 8), writer.stream(lines: 8)]
    // A short retention, so dropped events and full re-reads happen within a few generated steps.
    let retention: TimeInterval = 2 * 86_400, pruneInterval: TimeInterval = 3 * 3_600
    func scanner() -> UsageScanner {
        periods ? UsageScanner(retention: retention, pruneInterval: pruneInterval) : UsageScanner()
    }
    let incremental = scanner()
    var clock: TimeInterval = 0
    var trace: [String] = []

    for name in names {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data())
    }
    // Period histories need more scans: a file has to leave a period that was counted before.
    for _ in 0..<Int.random(in: periods ? 8...20 : 4...14, using: &rng) {
        let index = Int.random(in: 0..<names.count, using: &rng)
        let url = root.appendingPathComponent(names[index])
        switch Int.random(in: 0..<(periods ? 12 : 10), using: &rng) {
        case 0...4:
            // A writer flushes any number of bytes, often ending mid-line.
            if streams[index].written == streams[index].bytes.count { streams[index].bytes.append(writer.line()) }
            let remaining = streams[index].bytes.count - streams[index].written
            let count = Int.random(in: 1...remaining, using: &rng)
            let piece = streams[index].bytes[streams[index].written..<(streams[index].written + count)]
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd(); try handle.write(contentsOf: piece); try handle.close()
            streams[index].written += count
            let midLine = streams[index].bytes[streams[index].written - 1] != 10
            trace.append("append \(count) bytes to \(names[index])\(midLine ? " (ends mid-line)" : "")")
        case 5:
            // Replaced by a new file under the same path (rename: new inode), possibly shorter or longer.
            let kept = keptLines(of: streams[index], rng: &rng)
            var replacement = writer.stream(lines: Int.random(in: 1...8, using: &rng))
            replacement.bytes = kept + replacement.bytes
            streams[index] = replacement
            let count = Int.random(in: 0...streams[index].bytes.count, using: &rng)
            let temporary = root.appendingPathComponent(".replace")
            try streams[index].bytes.prefix(count).write(to: temporary)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            streams[index].written = count
            trace.append("replace \(names[index]) with a new \(count)-byte file (new inode\(kept.isEmpty ? "" : ", first \(kept.count) bytes kept"))")
        case 6 where mutations != .appendOnly:
            // Rewritten in place: same inode, truncated, new content of any length.
            let kept = keptLines(of: streams[index], rng: &rng)
            var rewrite = writer.stream(lines: Int.random(in: 1...8, using: &rng))
            rewrite.bytes = kept + rewrite.bytes
            streams[index] = rewrite
            let count = Int.random(in: 0...streams[index].bytes.count, using: &rng)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0); try handle.write(contentsOf: streams[index].bytes.prefix(count)); try handle.close()
            streams[index].written = count
            trace.append("rewrite \(names[index]) in place to \(count) bytes (same inode\(kept.isEmpty ? "" : ", first \(kept.count) bytes kept"))")
        case 10...11:
            // A file last changed long ago drops out of a period and, past the retention, out of the cache.
            let age = Double(Int.random(in: 0...(5 * 86_400), using: &rng))
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            trace.append("set \(names[index]) modification date to now - \(Int(age))s")
        default:
            var start = Date.distantPast, scanNow = now, label = "scan"
            if periods {
                // The clock moves forward, and the period is one of a few starts, as the dashboard and menu bar switch.
                clock += Double(Int.random(in: 0...10_800, using: &rng))
                scanNow = now.addingTimeInterval(clock)
                // One day is chosen most, so a file that leaves it is often seen by a period counted before.
                let starts: [(String, Date)] = [("all", .distantPast), ("3 days", now.addingTimeInterval(-3 * 86_400)),
                                                ("1 day", now.addingTimeInterval(-86_400)), ("1 day", now.addingTimeInterval(-86_400)),
                                                ("6 hours", now.addingTimeInterval(-21_600))]
                let chosen = starts.randomElement(using: &rng)!
                start = chosen.1
                label = "scan period \(chosen.0) at now + \(Int(clock))s"
            }
            let kept = await incremental.scanByEndpoint(provider: provider, root: root, start: start, now: scanNow)
            let fresh = await scanner().scanByEndpoint(provider: provider, root: root, start: start, now: scanNow)
            trace.append(label)
            let (keptView, freshView) = (view(kept), view(fresh))
            if keptView != freshView {
                return "seed \(seed), \(provider.rawValue) logs:\n  " + trace.joined(separator: "\n  ")
                    + "\nincremental scanner:\n\(keptView)\nfresh scanner:\n\(freshView)"
            }
        }
    }
    return nil
}

private let runs = Int(ProcessInfo.processInfo.environment["RATOK_PROPERTY_RUNS"] ?? "") ?? 150
private let firstSeed = UInt64(ProcessInfo.processInfo.environment["RATOK_PROPERTY_SEED"] ?? "") ?? 1

@Test(arguments: [Provider.claude, .codex, .antigravity])
func incrementalScansMatchAFreshScanForAppendsAndReplacements(provider: Provider) async throws {
    for seed in firstSeed..<(firstSeed + UInt64(runs)) {
        if let failure = try await counterexample(seed: seed, provider: provider, mutations: .appendOnly) {
            Issue.record(Comment(rawValue: failure))
            return
        }
    }
}

/// A file truncated and rewritten in place keeps its inode and can grow past the last read
/// offset; the scanner must notice that the old events are stale, including when the rewrite
/// kept the file's first lines.
@Test(arguments: [Provider.claude, .codex, .antigravity])
func incrementalScansMatchAFreshScanForInPlaceRewrites(provider: Provider) async throws {
    for seed in firstSeed..<(firstSeed + UInt64(runs)) {
        if let failure = try await counterexample(seed: seed, provider: provider, mutations: .withInPlaceRewrite) {
            Issue.record(Comment(rawValue: failure))
            return
        }
    }
}

/// Scans move the clock forward and switch between period starts while the scanner drops events
/// past a short retention and forgets files that aged out of every period; a scan that reaches
/// further back than what was kept must read those files again.
@Test(arguments: [Provider.claude, .codex, .antigravity])
func incrementalScansMatchAFreshScanAcrossPeriodsAndRetention(provider: Provider) async throws {
    for seed in firstSeed..<(firstSeed + UInt64(runs)) {
        if let failure = try await counterexample(seed: seed, provider: provider, mutations: .withPeriodsAndRetention) {
            Issue.record(Comment(rawValue: failure))
            return
        }
    }
}
