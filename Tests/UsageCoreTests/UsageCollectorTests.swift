import Foundation
import Testing
@testable import UsageCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func limits(_ used: Double, at time: Date = now) -> LimitSnapshot {
    LimitSnapshot(windows: [LimitWindow(id: "five_hour", title: "5時間", usedPercent: used, resetsAt: nil, observedAt: time)],
                  observedAt: time)
}

@Test func logSourcesFollowTheProvidersShown() {
    #expect(UsageCollector.logSources(for: [.claude]) == [.claude])
    #expect(UsageCollector.logSources(for: [.antigravity]) == [.antigravity])
    // OpenCode Go's tokens are counted from the Claude Code and Codex logs.
    #expect(UsageCollector.logSources(for: [.openCodeGo]) == [.claude, .codex])
    #expect(UsageCollector.logSources(for: Provider.menuBarOrder) == Provider.logSources)
}

@Test func failedReadsKeepTheLastKnownLimits() {
    var accounts = AccountLimits()
    accounts.apply(.claude(limits(40)))
    accounts.apply(.claude(nil))
    #expect(accounts.claude == limits(40))

    let credits = ResetCreditSnapshot(availableCount: 2, credits: [], observedAt: now)
    accounts.apply(.codex(CodexAccountRead(resetCredits: .available(credits), limits: limits(10))))
    accounts.apply(.codex(CodexAccountRead(resetCredits: .failed)))
    #expect(accounts.codexResetCredits == credits)
    #expect(accounts.codex == limits(10))
    accounts.apply(.codex(CodexAccountRead(resetCredits: .unavailable)))
    #expect(accounts.codexResetCredits == nil)
}

@Test func openCodeGoKeepsItsLimitsWithTheWarning() {
    var accounts = AccountLimits()
    accounts.apply(.openCodeGo(.available(limits(55))))
    accounts.apply(.openCodeGo(.unauthorized))
    #expect(accounts.openCodeGo?.limits == limits(55))
    #expect(accounts.openCodeGo?.issues == [.openCodeGoInvalidKey])
    accounts.apply(.openCodeGo(.failed))
    #expect(accounts.openCodeGo?.issues == [.openCodeGoUnavailable])
}

@Test func accountLimitsMergeOntoLogFigures() {
    var claude = UsageSnapshot()
    claude.endpoint = .claude
    claude.tokens = TokenUsage(input: 10, output: 5)
    claude.limits = limits(20, at: now.addingTimeInterval(-600))
    var go = UsageSnapshot()
    go.endpoint = .openCodeGo
    go.issues = [.malformedLogLines]
    var snapshots: [Provider: UsageSnapshot] = [.claude: claude, .openCodeGo: go]

    var accounts = AccountLimits()
    accounts.claude = limits(35)
    accounts.codex = limits(70)
    accounts.apply(.openCodeGo(.unauthorized))
    snapshots.apply(accounts)

    // The newer read wins, and the log's token figures stay.
    #expect(snapshots[.claude]?.limits?.windows.first?.usedPercent == 35)
    #expect(snapshots[.claude]?.tokens.total == 15)
    // A provider without log figures gets no entry from its account alone.
    #expect(snapshots[.codex] == nil)
    #expect(snapshots[.openCodeGo]?.issues == [.malformedLogLines, .openCodeGoInvalidKey])
}

@Test func codexIsStartedDirectlyOnlyWhenItIsOnThePath() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(CodexAppServer.executableOnPath(environment: ["PATH": directory.path]) == nil)
    #expect(CodexAppServer.executableOnPath(environment: [:]) == nil)
    let codex = directory.appendingPathComponent("codex")
    try Data("#!/bin/sh\n".utf8).write(to: codex)
    #expect(CodexAppServer.executableOnPath(environment: ["PATH": directory.path]) == nil)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
    #expect(CodexAppServer.executableOnPath(environment: ["PATH": "/nonexistent::\(directory.path)"])?.path == codex.path)
}
