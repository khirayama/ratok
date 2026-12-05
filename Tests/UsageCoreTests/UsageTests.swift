import Darwin
import Foundation
import Testing
@testable import UsageCore

private func line(_ value: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
}

private func codex(_ total: Int, output: Int, last: Int? = nil, at date: String = "2026-10-02T03:00:00Z") throws -> Data {
    try line(["type": "event_msg", "timestamp": date, "payload": [
        "type": "token_count", "info": [
            "total_token_usage": ["input_tokens": total, "output_tokens": output, "cached_input_tokens": total / 2],
            "last_token_usage": ["input_tokens": last ?? total, "output_tokens": output, "cached_input_tokens": (last ?? total) / 2]
        ]
    ]])
}

private func claude(_ id: String, input: Int = 10, output: Int = 20, at date: String = "2026-10-02T03:00:00.123Z",
                    model: String? = nil, effort: String? = nil, perTurnEffort: String? = nil) throws -> Data {
    var message: [String: Any] = ["id": id, "usage": ["input_tokens": input, "output_tokens": output,
                                                   "cache_read_input_tokens": 100, "cache_creation_input_tokens": 50]]
    message["model"] = model
    var object: [String: Any] = ["type": "assistant", "timestamp": date, "requestId": "request-\(id)", "message": message]
    object["effort"] = effort; object["perTurnEffort"] = perTurnEffort
    return try line(object)
}

private func context(model: String?, effort: String?) throws -> Data {
    var payload: [String: Any] = [:]
    payload["model"] = model; payload["effort"] = effort
    return try line(["type": "turn_context", "payload": payload])
}

private func sessionMeta(provider: String, id: String = "session") throws -> Data {
    try line(["type": "session_meta", "payload": ["id": id, "model_provider": provider]])
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-tests-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private actor ProgressRecorder {
    private(set) var snapshots: [[Provider: UsageSnapshot]] = []
    func record(_ snapshot: [Provider: UsageSnapshot]) { snapshots.append(snapshot) }
}

@Test func scannerReportsFiguresWhileTheWalkIsStillRunning() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let count = 80
    for index in 0..<count {
        try (try claude("message-\(index)") + Data([10])).write(to: directory.appendingPathComponent("\(index).jsonl"))
    }
    let recorder = ProgressRecorder()
    let final = await UsageScanner().scanByEndpoint(
        provider: .claude, root: directory,
        start: try #require(ParsedLog.date("2026-10-02T00:00:00Z")),
        now: try #require(ParsedLog.date("2026-10-03T00:00:00Z")),
        progress: { snapshot in await recorder.record(snapshot) })
    let partials = await recorder.snapshots
    // The first batch covers at most 8 workers × 8 files, so it reports less than everything.
    let first = try #require(partials.first?[.claude]?.tokens.input)
    #expect(first > 0)
    #expect(first < final[.claude]?.tokens.input ?? 0)
    #expect(final[.claude]?.tokens.input == count * 160)
}

@Test func keepingLimitsKeepsRestrictionsAndDropsFigures() throws {
    let limits = LimitSnapshot(windows: [LimitWindow(id: "five_hour", title: "5時間", usedPercent: 40, resetsAt: nil)],
                               observedAt: Date(timeIntervalSince1970: 1_000))
    var snapshot = UsageSnapshot()
    snapshot.endpoint = .claude
    snapshot.tokens = TokenUsage(input: 100, output: 20)
    snapshot.usageByGroup = [UsageGroup(tool: .claudeCode): snapshot.tokens]
    snapshot.limits = limits
    snapshot.lastActivity = Date(timeIntervalSince1970: 2_000)
    snapshot.files = 3
    snapshot.issues = [.unreadableLogs]
    let kept = snapshot.keepingLimits()
    #expect(kept.tokens == TokenUsage())
    #expect(kept.usageByGroup.isEmpty)
    #expect(kept.files == 0)
    #expect(kept.lastActivity == nil)
    #expect(kept.endpoint == .claude)
    #expect(kept.limits == limits)
    #expect(kept.issues == [.unreadableLogs])
}

@Test func codexCumulativeCountsDoNotDoubleCountRepeatedEvents() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try codex(100, output: 10), provider: .codex)
    parsed.consume(try codex(100, output: 10, at: "2026-10-02T03:01:00Z"), provider: .codex)
    parsed.consume(try codex(160, output: 30, at: "2026-10-02T03:02:00Z"), provider: .codex)
    let total = parsed.events.values.reduce(TokenUsage()) { $0 + $1.tokens }
    #expect(total == TokenUsage(input: 160, output: 30, cacheRead: 80))
    #expect(parsed.events.count == 2)
}

@Test func codexFirstRecordUsesLastUsageAndResetsAreCounted() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try codex(10_000, output: 10, last: 100), provider: .codex)
    parsed.consume(try codex(50, output: 5, at: "2026-10-02T04:00:00Z"), provider: .codex)
    #expect(parsed.events.values.reduce(0) { $0 + $1.tokens.input } == 150)
}

@Test func claudeStreamingRecordsIncludeCacheAndKeepLatestOutput() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try claude("message", output: 5), provider: .claude)
    parsed.consume(try claude("message", output: 30), provider: .claude)
    let event = try #require(parsed.events.values.first)
    #expect(parsed.events.count == 1)
    #expect(event.tokens == TokenUsage(input: 160, output: 30, cacheRead: 100, cacheWrite: 50))
    #expect(event.tokens.uncachedInput == 10)
    #expect(event.tokens.uncachedTotal == 40)
}

@Test func dailyTotalsUseEventTimestampsAndIncrementalReadsWaitForCompleteLines() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("session.jsonl")
    var bytes = try codex(100, output: 10, at: "2026-10-01T14:59:00Z")
    bytes.append(10)
    let next = try codex(180, output: 30, at: "2026-10-01T15:01:00Z")
    bytes.append(next.prefix(next.count / 2))
    try bytes.write(to: file)
    let scanner = UsageScanner()
    let start = try #require(ParsedLog.date("2026-10-01T15:00:00Z"))
    let now = try #require(ParsedLog.date("2026-10-03T00:00:00Z"))
    let initial = await scanner.scan(provider: .codex, root: directory, start: start, now: now)
    #expect(initial.tokens.total == 0)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: next.suffix(next.count - next.count / 2) + Data([10]))
    try handle.close()
    let completed = await scanner.scan(provider: .codex, root: directory, start: start, now: now)
    #expect(completed.tokens == TokenUsage(input: 80, output: 20, cacheRead: 40))
    #expect(completed.usageByGroup == [UsageGroup(tool: .codex): completed.tokens])
    let unchanged = await scanner.scan(provider: .codex, root: directory, start: start, now: now)
    #expect(unchanged.tokens == completed.tokens)
    #expect(unchanged.usageByGroup == completed.usageByGroup)
}

@Test func duplicateClaudeLogsAndReplacedFilesAreHandled() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = directory.appendingPathComponent("first.jsonl")
    let second = directory.appendingPathComponent("copy.jsonl")
    let data = try claude("same") + Data([10])
    try data.write(to: first); try data.write(to: second)
    let scanner = UsageScanner()
    let start = try #require(ParsedLog.date("2026-10-02T00:00:00Z"))
    let now = try #require(ParsedLog.date("2026-10-03T00:00:00Z"))
    let initial = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    #expect(initial.tokens.input == 160)
    try FileManager.default.removeItem(at: second)
    try (try claude("new", input: 50) + Data([10])).write(to: first, options: .atomic)
    let replaced = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    #expect(replaced.tokens.input == 200)
    #expect(replaced.usageByGroup == [UsageGroup(tool: .claudeCode): replaced.tokens])
}

@Test func codexAttributesDeltasToEachTurnWithoutCarryingMissingSettings() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try codex(100, output: 10), provider: .codex)
    parsed.consume(try context(model: "model-a", effort: "high"), provider: .codex)
    parsed.consume(try codex(160, output: 30, at: "2026-10-02T03:01:00Z"), provider: .codex)
    parsed.consume(try context(model: "model-b", effort: "low"), provider: .codex)
    // A repeated cumulative count after switching model is not new usage.
    parsed.consume(try codex(160, output: 30, at: "2026-10-02T03:02:00Z"), provider: .codex)
    parsed.consume(try codex(200, output: 40, at: "2026-10-02T03:03:00Z"), provider: .codex)
    parsed.consume(try context(model: "model-b", effort: nil), provider: .codex)
    parsed.consume(try codex(250, output: 50, at: "2026-10-02T03:04:00Z"), provider: .codex)
    let events = parsed.events.values.sorted { $0.date < $1.date }
    #expect(events.map(\.group) == [UsageGroup(tool: .codex), UsageGroup(model: "model-a", effort: "high", tool: .codex),
                                    UsageGroup(model: "model-b", effort: "low", tool: .codex), UsageGroup(model: "model-b", tool: .codex)])
    #expect(events.map(\.tokens.input) == [100, 60, 40, 50])
    #expect(events.map(\.tokens.output) == [10, 20, 10, 10])
}

@Test func claudeStreamingPreservesMetadataAndUsesPerTurnEffort() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try claude("message", output: 5, model: "model-a", effort: "low", perTurnEffort: "high"), provider: .claude)
    parsed.consume(try claude("message", output: 30), provider: .claude)
    let event = try #require(parsed.events.values.first)
    #expect(parsed.events.count == 1)
    #expect(event.group == UsageGroup(model: "model-a", effort: "high", tool: .claudeCode))
    #expect(event.tokens.output == 30)
    parsed.consume(try claude("fallback", model: "model-b", effort: "medium"), provider: .claude)
    #expect(parsed.events["fallback:request-fallback"]?.group == UsageGroup(model: "model-b", effort: "medium", tool: .claudeCode))
}

@Test func streamingRepeatWithoutAModelKeepsTheEndpoint() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try claude("msg_011Cg4js8MQnDKjXKXjs6pkP", output: 5, model: "deepseek-v4.1-flash"), provider: .claude)
    parsed.consume(try claude("msg_011Cg4js8MQnDKjXKXjs6pkP", output: 30), provider: .claude)
    let event = try #require(parsed.events.values.first)
    #expect(parsed.events.count == 1)
    #expect(event.endpoint == .openCodeGo)
    #expect(event.tokens.output == 30)
    #expect(event.group.model == "deepseek-v4.1-flash")
}

@Test func duplicateAcrossFilesKeepsTheEndpointNamedByAModel() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = try claude("msg_011Cg4js8MQnDKjXKXjs6pkP", output: 5, model: "deepseek-v4.1-flash")
    let final = try claude("msg_011Cg4js8MQnDKjXKXjs6pkP", output: 30)
    try (first + Data([10])).write(to: directory.appendingPathComponent("first.jsonl"))
    try (final + Data([10])).write(to: directory.appendingPathComponent("final.jsonl"))
    let snapshots = await UsageScanner().scanByEndpoint(
        provider: .claude, root: directory,
        start: try #require(ParsedLog.date("2026-10-02T00:00:00Z")),
        now: try #require(ParsedLog.date("2026-10-03T00:00:00Z")))
    #expect(snapshots[.openCodeGo]?.tokens.output == 30)
    #expect((snapshots[.claude]?.tokens.total ?? 0) == 0)
}

@Test func groupedTotalsSharePeriodAndDeduplicationAndSumToOverallUsage() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let entries = [
        try claude("old", input: 9_000, at: "2026-10-01T03:00:00Z", model: "claude-old", effort: "high"),
        try claude("a", output: 5, model: "claude-model-a", effort: "high"),
        try claude("a", output: 30),
        try claude("b", input: 40, output: 10, model: "claude-model-a", effort: "low"),
        try claude("c", input: 100, model: "claude-model-b", effort: "high"),
        try claude("unknown")
    ]
    let data = entries.reduce(into: Data()) { $0.append($1); $0.append(10) }
    try data.write(to: directory.appendingPathComponent("session.jsonl"))
    // Duplicate with less metadata must still count once and keep known settings.
    try (try claude("a", output: 30) + Data([10])).write(to: directory.appendingPathComponent("copy.jsonl"))
    let snapshot = await UsageScanner().scan(provider: .claude, root: directory,
        start: try #require(ParsedLog.date("2026-10-02T00:00:00Z")),
        now: try #require(ParsedLog.date("2026-10-03T00:00:00Z")))
    #expect(snapshot.usageByGroup.count == 4)
    #expect(snapshot.usageByGroup[UsageGroup(model: "claude-model-a", effort: "high", tool: .claudeCode)]?.output == 30)
    #expect(snapshot.usageByGroup[UsageGroup(tool: .claudeCode)] == TokenUsage(input: 160, output: 20, cacheRead: 100, cacheWrite: 50))
    #expect(snapshot.breakdown(by: .model).map(\.id) == [UsageGroup(model: "claude-model-a"), UsageGroup(model: "claude-model-b"), UsageGroup()])
    #expect(snapshot.breakdown(by: .effort).first?.id == UsageGroup(effort: "high"))
    for grouping in UsageGrouping.allCases {
        #expect(snapshot.breakdown(by: grouping).reduce(TokenUsage()) { $0 + $1.tokens } == snapshot.tokens)
    }
}

@Test func incrementalCodexReadsKeepContextAcrossScansAndPeriodChanges() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("session.jsonl")
    let data = try context(model: "model-a", effort: "high") + Data([10])
        + codex(100, output: 10, at: "2026-10-01T23:59:00Z") + Data([10])
    try data.write(to: file)
    let scanner = UsageScanner()
    let today = try #require(ParsedLog.date("2026-10-02T00:00:00Z"))
    let now = try #require(ParsedLog.date("2026-10-03T00:00:00Z"))
    let initial = await scanner.scan(provider: .codex, root: directory, start: today, now: now)
    #expect(initial.usageByGroup.isEmpty)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: try codex(160, output: 30) + Data([10]))
    try handle.close()
    let updated = await scanner.scan(provider: .codex, root: directory, start: today, now: now)
    #expect(updated.usageByGroup == [UsageGroup(model: "model-a", effort: "high", tool: .codex): TokenUsage(input: 60, output: 20, cacheRead: 30)])
    let week = await scanner.scan(provider: .codex, root: directory, start: today.addingTimeInterval(-86_400), now: now)
    #expect(week.usageByGroup == [UsageGroup(model: "model-a", effort: "high", tool: .codex): week.tokens])
    #expect(week.tokens.input == 160)
}

@Test func rateLimitOnlyEventsWorkWithoutTokenUsage() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try line(["type": "event_msg", "timestamp": "2026-10-02T03:00:00Z", "payload": [
        "type": "token_count", "info": NSNull(), "rate_limits": ["limit_id": "codex", "plan_type": "plus",
            "primary": ["used_percent": 35.0, "window_minutes": 300, "resets_at": 1_790_924_645]]
    ]]), provider: .codex)
    #expect(parsed.events.isEmpty)
    let limit = try #require(parsed.limits)
    #expect(limit.windows.first?.usedPercent == 35)
    #expect(limit.plan == "plus")
    #expect(limit.windows.first?.expired(at: .distantFuture) == true)
}

@Test func bridgeStoresOnlyLimitsAndKeepsLastKnownWindows() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try ClaudeBridge.capture(try line(["cwd": "private/path", "session_id": "private-id", "rate_limits": [
        "five_hour": ["used_percentage": 23.5, "resets_at": 1_790_924_645]
    ]]), directory: directory)
    let file = directory.appendingPathComponent("claude-limits.json")
    let saved = try Data(contentsOf: file)
    #expect(!String(decoding: saved, as: UTF8.self).contains("private"))
    let limits = try JSONDecoder().decode(LimitSnapshot.self, from: saved)
    #expect(limits.windows.first?.usedPercent == 23.5)
    try ClaudeBridge.capture(try line([:]), directory: directory)
    #expect(try Data(contentsOf: file) == saved)
    try ClaudeBridge.capture(try line(["rate_limits": [
        "seven_day": ["used_percentage": 80, "resets_at": 1_791_000_000]
    ]]), directory: directory)
    let merged = try JSONDecoder().decode(LimitSnapshot.self, from: Data(contentsOf: file))
    #expect(merged.windows.map(\.id) == ["five_hour", "seven_day"])
    #expect(merged.windows.first?.usedPercent == 23.5)
}

@Test func bridgeStopsCarryingWindowsFromAnOldSnapshot() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let base = try #require(ParsedLog.date("2026-10-02T00:00:00Z"))
    let file = directory.appendingPathComponent("claude-limits.json")
    try ClaudeBridge.capture(try line(["rate_limits": ["five_hour": ["used_percentage": 20.0]]]),
                             directory: directory, now: base)
    try ClaudeBridge.capture(try line(["rate_limits": ["seven_day": ["used_percentage": 30.0]]]),
                             directory: directory, now: base.addingTimeInterval(60))
    var limits = try JSONDecoder().decode(LimitSnapshot.self, from: Data(contentsOf: file))
    #expect(limits.windows.map(\.id) == ["five_hour", "seven_day"])
    // Keep updating one window. The carried window keeps its own time and must age out.
    for minute in stride(from: 300, through: 1800, by: 300) {
        try ClaudeBridge.capture(try line(["rate_limits": ["seven_day": ["used_percentage": 30.0]]]),
                                 directory: directory, now: base.addingTimeInterval(TimeInterval(minute)))
    }
    limits = try JSONDecoder().decode(LimitSnapshot.self, from: Data(contentsOf: file))
    #expect(limits.windows.map(\.id) == ["seven_day"])
}

@Test func limitWindowsDecodeWithoutAPerWindowFetchTime() throws {
    let window = try JSONDecoder().decode(LimitWindow.self,
                                         from: Data(#"{"id":"five_hour","title":"5時間","usedPercent":20}"#.utf8))
    #expect(window.observedAt == nil)
    #expect(window.resetsAt == nil)
}

@Test func codexLimitsRemainVisibleOutsideTheTokenPeriod() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("yesterday.jsonl")
    let oldDate = try #require(ParsedLog.date("2026-10-01T03:00:00Z"))
    let data = try line(["type": "event_msg", "timestamp": "2026-10-01T03:00:00Z", "payload": [
        "type": "token_count", "rate_limits": ["primary": ["used_percent": 75.0, "window_minutes": 300]]
    ]]) + Data([10])
    try data.write(to: file)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: file.path)
    let scanner = UsageScanner()
    let start = try #require(ParsedLog.date("2026-10-02T00:00:00Z"))
    let snapshot = await scanner.scan(provider: .codex, root: directory, start: start,
                                     now: try #require(ParsedLog.date("2026-10-02T12:00:00Z")))
    #expect(snapshot.tokens.total == 0)
    #expect(snapshot.files == 0)
    #expect(snapshot.limits?.windows.first?.usedPercent == 75)
    // The fallback answer is reused while the rollout files are unchanged.
    let repeated = await scanner.scan(provider: .codex, root: directory, start: start,
                                      now: try #require(ParsedLog.date("2026-10-02T12:00:00Z")))
    #expect(repeated.limits?.windows.first?.usedPercent == 75)
    // Rewriting a rollout outside the period must invalidate the reused answer. A tool can keep
    // the old mtime, so the file's size and inode are part of the signature.
    let updatedData = try line(["type": "event_msg", "timestamp": "2026-10-01T03:00:00Z", "payload": [
        "type": "token_count", "rate_limits": ["primary": ["used_percent": 5.0, "window_minutes": 300]]
    ]]) + Data([10])
    try updatedData.write(to: file)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: file.path)
    let updated = await scanner.scan(provider: .codex, root: directory, start: start,
                                     now: try #require(ParsedLog.date("2026-10-02T12:00:00Z")))
    #expect(updated.limits?.windows.first?.usedPercent == 5)
}

@Test func scannerReadsOnlyRegularLogFiles() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let regular = directory.appendingPathComponent("regular.jsonl")
    try Data("{}\n".utf8).write(to: regular)
    let fifo = directory.appendingPathComponent("pipe.jsonl")
    #expect(mkfifo(fifo.path, 0o600) == 0)
    let link = directory.appendingPathComponent("link.jsonl")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)
    let fifoLink = directory.appendingPathComponent("fifo-link.jsonl")
    try FileManager.default.createSymbolicLink(at: fifoLink, withDestinationURL: fifo)
    let manager = FileManager.default
    func readable(_ url: URL) throws -> Bool {
        try UsageScanner.isRegularLogFile(url, attributes: manager.attributesOfItem(atPath: url.path),
                                          manager: manager)
    }
    #expect(try readable(regular))
    #expect(try readable(link))
    #expect(try !readable(fifo))
    #expect(try !readable(fifoLink))
}

@Test func bridgeInstallerPreservesExistingStatusLineAndOtherSettings() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let support = directory.appendingPathComponent("support ' quoted")
    let settingsURL = directory.appendingPathComponent("settings.json")
    let original: [String: Any] = ["type": "command", "command": "printf 'existing-output'", "padding": 2, "refreshInterval": 5]
    try line(["statusLine": original, "theme": "dark"]).write(to: settingsURL)
    let executable = directory.appendingPathComponent("fake-helper")
    try Data("#!/bin/sh\n/bin/cat >/dev/null\n".utf8).write(to: executable)
    let installer = BridgeInstaller(settingsURL: settingsURL, directory: support, home: directory)
    try installer.install(executable: executable)
    #expect(installer.installed)
    try installer.install(executable: executable)
    let wrapped = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
    #expect(wrapped?["theme"] as? String == "dark")
    #expect((wrapped?["statusLine"] as? [String: Any])?["padding"] as? Int == 2)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [support.appendingPathComponent("claude-statusline.sh").path]
    let input = Pipe(); let output = Pipe()
    process.standardInput = input; process.standardOutput = output
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Data("{}".utf8))
    try input.fileHandleForWriting.close()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    #expect(String(decoding: result, as: UTF8.self) == "existing-output")
    try installer.uninstall()
    #expect(!installer.installed)
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
    #expect((restored?["statusLine"] as? NSDictionary) == (original as NSDictionary))
    #expect(restored?["theme"] as? String == "dark")
}

@Test func bridgeHelperIsRefreshedAfterAnAppUpdate() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    let support = directory.appendingPathComponent("support")
    let first = directory.appendingPathComponent("first")
    try Data("first build".utf8).write(to: first)
    let installer = BridgeInstaller(settingsURL: settings, directory: support, home: directory)
    try installer.install(executable: first)
    let second = directory.appendingPathComponent("second")
    try Data("second build".utf8).write(to: second)
    try installer.refreshHelper(executable: second)
    #expect(try Data(contentsOf: support.appendingPathComponent("RatokCLI")) == Data("second build".utf8))
    // Without an installation, the helper is left alone.
    try FileManager.default.removeItem(at: settings)
    try installer.refreshHelper(executable: first)
    #expect(try Data(contentsOf: support.appendingPathComponent("RatokCLI")) == Data("second build".utf8))
}

@Test func bridgeUninstallKeepsUserChangesMadeAfterInstallation() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    let executable = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    let installer = BridgeInstaller(settingsURL: settings, directory: directory.appendingPathComponent("support"), home: directory)
    try installer.install(executable: executable)
    try line(["statusLine": ["type": "command", "command": "my-new-command"]]).write(to: settings)
    try installer.uninstall()
    let changed = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
    #expect((changed?["statusLine"] as? [String: Any])?["command"] as? String == "my-new-command")
}

@Test func bridgeInstallerRepairsMissingFilesWithoutLosingTheBackup() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    let support = directory.appendingPathComponent("support")
    let executable = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    try line(["statusLine": ["type": "command", "command": "printf 'original'"]]).write(to: settings)
    let installer = BridgeInstaller(settingsURL: settings, directory: support, home: directory)
    try installer.install(executable: executable)
    let backup = try Data(contentsOf: support.appendingPathComponent("previous-statusline.json"))
    try FileManager.default.removeItem(at: support.appendingPathComponent("RatokCLI"))
    try FileManager.default.removeItem(at: support.appendingPathComponent("claude-statusline.sh"))
    #expect(!installer.installed)
    try installer.install(executable: executable)
    #expect(installer.installed)
    #expect(try Data(contentsOf: support.appendingPathComponent("previous-statusline.json")) == backup)
}

@Test func bridgeUninstallWithoutABackupStillRemovesItsCommand() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    let support = directory.appendingPathComponent("support")
    let executable = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    let installer = BridgeInstaller(settingsURL: settings, directory: support, home: directory)
    try installer.install(executable: executable)
    try FileManager.default.removeItem(at: support.appendingPathComponent("previous-statusline.json"))
    try installer.uninstall()
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
    #expect(restored?["statusLine"] == nil)
    #expect(!installer.installed)
}

@Test func bridgeUninstallRemovesCapturedLimitsFromBothDirectories() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    let support = directory.appendingPathComponent("support")
    let legacy = directory.appendingPathComponent("legacy")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    try line(["statusLine": ["type": "command", "command": "echo original"]])
        .write(to: legacy.appendingPathComponent("previous-statusline.json"))
    try Data("legacy".utf8).write(to: legacy.appendingPathComponent("claude-limits.json"))
    try Data("current".utf8).write(to: support.appendingPathComponent("claude-limits.json"))
    let legacyWrapper = legacy.appendingPathComponent("claude-statusline.sh")
    try line(["statusLine": ["type": "command", "command": "/bin/sh " + BridgeInstaller.quote(legacyWrapper.path)]])
        .write(to: settings)
    let installer = BridgeInstaller(settingsURL: settings, directory: support, legacyDirectory: legacy, home: directory)
    try installer.uninstall()
    #expect(!FileManager.default.fileExists(atPath: legacy.appendingPathComponent("claude-limits.json").path))
    #expect(!FileManager.default.fileExists(atPath: support.appendingPathComponent("claude-limits.json").path))
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
    #expect((restored?["statusLine"] as? [String: Any])?["command"] as? String == "echo original")
}

@Test func periodsFollowLocalCalendarIncludingDST() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let now = try #require(ParsedLog.date("2026-03-09T12:00:00Z"))
    #expect(UsagePeriod.week.start(now: now, calendar: calendar) == ParsedLog.date("2026-03-03T05:00:00Z"))
    #expect(UsagePeriod.thisMonth.start(now: now, calendar: calendar) == ParsedLog.date("2026-03-01T05:00:00Z"))
}

@Test func claudeMessageIDsSplitAnthropicAndOpenCodeGoEndpoints() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try claude("msg_anthropic", model: "claude-opus-5-5"), provider: .claude)
    parsed.consume(try claude(String(repeating: "a", count: 64), model: "deepseek-v4.1-flash"), provider: .claude)
    let events = parsed.events.values
    #expect(Set(events.map(\.endpoint)) == [.claude, .openCodeGo])
    #expect(events.allSatisfy { $0.group.tool == .claudeCode })
}

@Test func openCodeGoMessagePrefixIDsAndNonClaudeModelsStayWithOpenCodeGo() throws {
    var parsed = ParsedLog(sessionID: "session")
    // OpenCode Go's newer Anthropic-compatible IDs: msg_ plus 32 lowercase hex characters.
    parsed.consume(try claude("msg_980fb38c70ba473390ccfa9a032b09a6", model: "deepseek-v4.1-flash"), provider: .claude)
    // Anthropic-shaped IDs still belong to OpenCode Go when the model is not a Claude model.
    parsed.consume(try claude("msg_011Cg4js8MQnDKjXKXjs6pkP", model: "deepseek-v4.1-flash"), provider: .claude)
    // Anthropic's own IDs keep the Claude endpoint.
    parsed.consume(try claude("msg_011Cgr6zeTwxinp3WgogGMq6", model: "claude-sonnet-5-5"), provider: .claude)
    let events = parsed.events.values
    #expect(events.filter { $0.endpoint == .openCodeGo }.count == 2)
    #expect(events.filter { $0.endpoint == .claude }.count == 1)
    #expect(events.first { $0.endpoint == .claude }?.group.model == "claude-sonnet-5-5")
}

@Test func syntheticRecordsWithoutModelStayWithClaude() throws {
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(try claude("msg_synthetic", model: "<synthetic>"), provider: .claude)
    #expect(parsed.events.values.map(\.endpoint) == [.claude])
}

@Test func codexModelProviderSplitsOpenCodeGoFromOpenAI() throws {
    var go = ParsedLog(sessionID: "session")
    go.consume(try sessionMeta(provider: "opencode-go"), provider: .codex)
    go.consume(try context(model: "deepseek-v4.1-flash", effort: "high"), provider: .codex)
    go.consume(try codex(100, output: 10), provider: .codex)
    #expect(go.events.values.map(\.endpoint) == [.openCodeGo])
    #expect(go.events.values.map(\.group.tool) == [.codex])

    var openai = ParsedLog(sessionID: "session")
    openai.consume(try sessionMeta(provider: "openai"), provider: .codex)
    openai.consume(try codex(100, output: 10), provider: .codex)
    #expect(openai.events.values.map(\.endpoint) == [.codex])
}

@Test func scannerSplitsOneClaudeLogIntoEndpointSnapshots() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let data = try claude("msg_anthropic", model: "claude-opus-5-5")
        + Data([10])
        + claude(String(repeating: "b", count: 64), model: "deepseek-v4.1-flash")
        + Data([10])
    try data.write(to: directory.appendingPathComponent("session.jsonl"))
    let snapshots = await UsageScanner().scanByEndpoint(
        provider: .claude, root: directory,
        start: try #require(ParsedLog.date("2026-10-02T00:00:00Z")),
        now: try #require(ParsedLog.date("2026-10-03T00:00:00Z")))
    #expect(snapshots[.claude]?.tokens == TokenUsage(input: 160, output: 20, cacheRead: 100, cacheWrite: 50))
    #expect(snapshots[.openCodeGo]?.tokens == TokenUsage(input: 160, output: 20, cacheRead: 100, cacheWrite: 50))
    #expect(snapshots[.claude]?.endpoint == .claude)
    #expect(snapshots[.openCodeGo]?.endpoint == .openCodeGo)
}

@Test func missingLogFolderReportsAStructuredIssueForTheProvider() async throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-missing-\(UUID())")
    let snapshot = await UsageScanner().scan(provider: .claude, root: missing,
                                             start: try #require(ParsedLog.date("2026-10-02T00:00:00Z")))
    #expect(snapshot.endpoint == .claude)
    #expect(snapshot.issues == [.noUsageLogs(providerName: "Claude")])
}

@Test func mergingSnapshotsKeepsEachWarningOnlyOnce() {
    var first = UsageSnapshot()
    first.issues = [.unreadableLogs, .malformedLogLines]
    var second = UsageSnapshot()
    second.issues = [.malformedLogLines, .unreadableLogFolder]
    #expect(first.merging(second).issues == [.malformedLogLines, .unreadableLogFolder, .unreadableLogs])
    #expect(first.merging(second).issues == second.merging(first).issues)
}

@Test func scannerSplitsCodexLogByModelProvider() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let data = try sessionMeta(provider: "opencode-go")
        + Data([10])
        + context(model: "deepseek-v4.1-flash", effort: "high")
        + Data([10])
        + codex(100, output: 10)
        + Data([10])
    try data.write(to: directory.appendingPathComponent("session.jsonl"))
    let snapshots = await UsageScanner().scanByEndpoint(
        provider: .codex, root: directory,
        start: try #require(ParsedLog.date("2026-10-02T00:00:00Z")),
        now: try #require(ParsedLog.date("2026-10-03T00:00:00Z")))
    #expect(snapshots[.openCodeGo]?.tokens.total == 110)
    #expect(snapshots[.codex]?.tokens.total == 0)
    #expect(snapshots[.openCodeGo]?.usageByGroup.keys.first?.model == "deepseek-v4.1-flash")
    #expect(snapshots[.openCodeGo]?.usageByGroup.keys.first?.tool == .codex)
}


@Test func duplicateClaudeRecordsKeepOneRecordsTokensWhole() throws {
    var parsed = ParsedLog(sessionID: "session")
    func record(input: Int, output: Int, read: Int, write: Int, model: String?) throws -> Data {
        var message: [String: Any] = ["id": "message", "usage": [
            "input_tokens": input, "output_tokens": output,
            "cache_read_input_tokens": read, "cache_creation_input_tokens": write]]
        message["model"] = model
        return try line(["type": "assistant", "timestamp": "2026-10-02T03:00:00Z", "requestId": "r", "message": message])
    }
    // The first record has the larger total; the second has more cache reads but less of the rest.
    parsed.consume(try record(input: 100, output: 50, read: 10, write: 40, model: nil), provider: .claude)
    parsed.consume(try record(input: 5, output: 5, read: 90, write: 0, model: "claude-opus-5-5"), provider: .claude)
    let event = try #require(parsed.events.values.first)
    #expect(parsed.events.count == 1)
    // Field-wise maxima would give 90 cache reads with 40 writes, which no record reported.
    #expect(event.tokens == TokenUsage(input: 150, output: 50, cacheRead: 10, cacheWrite: 40))
    #expect(event.group.model == "claude-opus-5-5")
}

private func antigravity(step: Int, input: Int = 200, cacheRead: Int = 1_000, output: Int = 50,
                         model: String? = "gemini-4-neon-high", at date: String = "2026-12-05T04:14:07Z") throws -> Data {
    var object: [String: Any] = [
        "step_index": step,
        "source": "MODEL",
        "type": "PLANNER_RESPONSE",
        "status": "DONE",
        "created_at": date,
        "input_tokens": input,
        "cache_read_tokens": cacheRead,
        "output_tokens": output,
    ]
    object["model"] = model
    return try line(object)
}

@Test func antigravityParsesTokensModelsAndEffortAndDeduplicatesSteps() throws {
    var parsed = ParsedLog(sessionID: "conv-1")
    // Earlier agy versions omitted token counts; those lines are ignored.
    parsed.consume(try line(["step_index": 0, "type": "PLANNER_RESPONSE", "created_at": "2026-12-05T04:14:00Z"]),
                   provider: .antigravity)
    parsed.consume(try antigravity(step: 1, input: 200, cacheRead: 1_000, output: 50, model: "gemini-4-neon-high"),
                   provider: .antigravity)
    parsed.consume(try antigravity(step: 1, input: 200, cacheRead: 1_000, output: 80, model: "gemini-4-neon-high"),
                   provider: .antigravity)
    parsed.consume(try antigravity(step: 2, input: 100, cacheRead: 0, output: 20, model: "claude-opus-5-5-medium"),
                   provider: .antigravity)
    parsed.consume(try antigravity(step: 3, input: 50, cacheRead: 0, output: 10, model: "gemini-pro-orchestrator-neon"),
                   provider: .antigravity)
    #expect(parsed.events.count == 3)
    let first = try #require(parsed.events["agy:conv-1:1"])
    #expect(first.endpoint == .antigravity)
    #expect(first.tokens == TokenUsage(input: 1_200, output: 80, cacheRead: 1_000))
    #expect(first.tokens.uncachedInput == 200)
    #expect(first.group == UsageGroup(model: "gemini-4-neon", effort: "high", tool: .antigravity))
    #expect(parsed.events["agy:conv-1:2"]?.group == UsageGroup(model: "claude-opus-5-5", effort: "medium", tool: .antigravity))
    #expect(parsed.events["agy:conv-1:3"]?.group == UsageGroup(model: "gemini-pro-orchestrator-neon", effort: nil, tool: .antigravity))
}

@Test func antigravityScannerReadsHiddenTranscriptsSkipsFullCopiesAndKeepsConversationsSeparate() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    for id in ["conv-a", "conv-b"] {
        let logs = root.appendingPathComponent("\(id)/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let record = try antigravity(step: 1, input: 300, cacheRead: 700, output: 50, model: "gemini-4-hydrogen-xhigh") + Data([10])
        try record.write(to: logs.appendingPathComponent("transcript.jsonl"))
        // The full transcript mirrors the same turns and must not be double-counted.
        try record.write(to: logs.appendingPathComponent("transcript_full.jsonl"))
        try Data("not json\n".utf8).write(to: logs.appendingPathComponent("other.jsonl"))
    }
    let snapshot = await UsageScanner().scan(
        provider: .antigravity, root: root,
        start: try #require(ParsedLog.date("2026-12-05T00:00:00Z")),
        now: try #require(ParsedLog.date("2026-12-06T00:00:00Z")))
    #expect(snapshot.endpoint == .antigravity)
    #expect(snapshot.files == 2)
    #expect(snapshot.issues.isEmpty)
    #expect(snapshot.tokens == TokenUsage(input: 2_000, output: 100, cacheRead: 1_400))
    #expect(snapshot.usageByGroup == [UsageGroup(model: "gemini-4-hydrogen", effort: "xhigh", tool: .antigravity): snapshot.tokens])
}
