import Foundation
import Testing
@testable import UsageCore

private func jsonLine(_ value: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) + Data([10])
}

private func assistant(_ id: String, input: Int = 10, output: Int = 20, at date: String) throws -> Data {
    try jsonLine(["type": "assistant", "timestamp": date, "requestId": "request-\(id)",
                  "message": ["id": id, "model": "claude-opus-5-5",
                              "usage": ["input_tokens": input, "output_tokens": output]]])
}

private func scratchDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-retention-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func append(_ data: Data, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
    try handle.close()
}

private func date(_ text: String) throws -> Date { try #require(ParsedLog.date(text)) }

@Test func repeatedScansOnlyRecountTheFilesThatChanged() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for file in 0..<20 {
        var data = Data()
        for message in 0..<50 { data += try assistant("m-\(file)-\(message)", at: "2026-10-20T03:00:00Z") }
        try data.write(to: directory.appendingPathComponent("\(file).jsonl"))
    }
    let scanner = UsageScanner()
    let start = try date("2026-10-01T00:00:00Z"), now = try date("2026-10-30T00:00:00Z")
    let first = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    #expect(first.tokens.input == 20 * 50 * 10)
    let afterFirst = await scanner.eventsVisited
    #expect(afterFirst >= 1_000)

    // Nothing changed: no event is looked at again.
    let unchanged = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    #expect(unchanged.tokens == first.tokens)
    #expect(await scanner.eventsVisited == afterFirst)

    // One file grew: only that file's events are counted again.
    try append(try assistant("new", input: 7, at: "2026-10-29T03:00:00Z"), to: directory.appendingPathComponent("3.jsonl"))
    let grown = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    #expect(grown.tokens.input == first.tokens.input + 7)
    #expect(await scanner.eventsVisited - afterFirst <= 2 * 51 + 1)
    #expect(grown.lastActivity == (try date("2026-10-29T03:00:00Z")))
}

@Test func eventsBeforeTheRetentionAreDroppedAndAnEarlierPeriodReadsThemAgain() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("session.jsonl")
    try (try assistant("old", input: 1_000, at: "2026-09-01T03:00:00Z")
        + assistant("recent", input: 10, at: "2026-10-29T03:00:00Z")).write(to: file)
    let scanner = UsageScanner()
    let now = try date("2026-10-30T00:00:00Z")
    let today = try date("2026-10-29T00:00:00Z")
    let recent = await scanner.scan(provider: .claude, root: directory, start: today, now: now)
    #expect(recent.tokens.input == 10)
    // The old event was dropped, but a period that reaches it still counts it.
    let year = await scanner.scan(provider: .claude, root: directory, start: try date("2026-01-01T00:00:00Z"), now: now)
    let fresh = await UsageScanner().scan(provider: .claude, root: directory, start: try date("2026-01-01T00:00:00Z"), now: now)
    #expect(year.tokens.input == 1_010)
    #expect(year.tokens == fresh.tokens)
    let again = await scanner.scan(provider: .claude, root: directory, start: today, now: now)
    #expect(again.tokens.input == 10)
}

@Test func aRepeatOfADroppedMessageIsNotCountedAsNew() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("session.jsonl")
    try (try assistant("same", input: 10, at: "2026-09-01T03:00:00Z")).write(to: file)
    let scanner = UsageScanner()
    let now = try date("2026-10-30T00:00:00Z")
    let start = try date("2026-10-29T00:00:00Z")
    _ = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    // A full read merges this repeat into the old message, which lies before the period.
    try append(try assistant("same", input: 50, at: "2026-10-29T03:00:00Z"), to: file)
    let kept = await scanner.scan(provider: .claude, root: directory, start: start, now: now)
    let fresh = await UsageScanner().scan(provider: .claude, root: directory, start: start, now: now)
    #expect(kept.tokens == fresh.tokens)
    #expect(kept.tokens.total == 0)
}

@Test func eventsDatedAfterTheScanAreCountedOnceTheirTimeComes() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try (try assistant("now", input: 10, at: "2026-10-29T03:00:00Z")
        + assistant("later", input: 5, at: "2026-10-29T05:00:00Z")).write(to: directory.appendingPathComponent("a.jsonl"))
    let scanner = UsageScanner()
    let start = try date("2026-10-29T00:00:00Z")
    let early = await scanner.scan(provider: .claude, root: directory, start: start, now: try date("2026-10-29T04:00:00Z"))
    #expect(early.tokens.input == 10)
    let later = await scanner.scan(provider: .claude, root: directory, start: start, now: try date("2026-10-29T06:00:00Z"))
    #expect(later.tokens.input == 15)
    #expect(later.lastActivity == (try date("2026-10-29T05:00:00Z")))
    // A clock set back starts over instead of keeping figures from the future.
    let back = await scanner.scan(provider: .claude, root: directory, start: start, now: try date("2026-10-29T04:00:00Z"))
    #expect(back.tokens.input == 10)
}

@Test func filesLastChangedBeforeTheRetentionAreForgotten() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let old = directory.appendingPathComponent("old.jsonl")
    try (try assistant("old", input: 10, at: "2026-08-01T03:00:00Z")).write(to: old)
    try FileManager.default.setAttributes([.modificationDate: try date("2026-08-01T03:00:00Z")], ofItemAtPath: old.path)
    let scanner = UsageScanner()
    let now = try date("2026-10-30T00:00:00Z")
    let all = await scanner.scan(provider: .claude, root: directory, start: try date("2026-01-01T00:00:00Z"), now: now)
    #expect(all.tokens.input == 10)
    let today = await scanner.scan(provider: .claude, root: directory, start: try date("2026-10-29T00:00:00Z"), now: now)
    #expect(today.tokens.total == 0)
    let visited = await scanner.eventsVisited
    // Reading it again for a long period works as before.
    let again = await scanner.scan(provider: .claude, root: directory, start: try date("2026-01-01T00:00:00Z"), now: now)
    #expect(again.tokens.input == 10)
    #expect(await scanner.eventsVisited > visited)
}

@Test func codexFallbackNoticesARewriteThatKeepsSizeAndDate() async throws {
    let directory = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("rollout.jsonl")
    let oldDate = try date("2026-10-01T03:00:00Z")
    func limits(_ percent: Double) throws -> Data {
        try jsonLine(["type": "event_msg", "timestamp": "2026-10-01T03:00:00Z", "payload": [
            "type": "token_count", "rate_limits": ["primary": ["used_percent": percent, "window_minutes": 300]]]])
    }
    try limits(75).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: file.path)
    let scanner = UsageScanner()
    let start = try date("2026-10-02T00:00:00Z"), now = try date("2026-10-02T12:00:00Z")
    #expect(await scanner.scan(provider: .codex, root: directory, start: start, now: now).limits?.windows.first?.usedPercent == 75)
    // Same size, same inode, and the modification date put back.
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: try limits(25))
    try handle.close()
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: file.path)
    #expect(await scanner.scan(provider: .codex, root: directory, start: start, now: now).limits?.windows.first?.usedPercent == 25)
}
