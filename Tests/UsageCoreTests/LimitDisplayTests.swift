import Foundation
import Testing
@testable import UsageCore

@Test(arguments: [("five_hour", "seven_day"), ("primary", "secondary")])
func menuBarPrefersFiveHourLimit(_ shortID: String, _ weeklyID: String) {
    let short = LimitWindow(id: shortID, title: "5時間", usedPercent: 35, resetsAt: nil)
    let weekly = LimitWindow(id: weeklyID, title: "週間", usedPercent: 80, resetsAt: nil)
    let limits = LimitSnapshot(windows: [weekly, short], observedAt: Date())
    #expect(limits.menuBarWindow == short)
    #expect(limits.menuBarWindow?.remainingPercent(at: Date()) == 65)
}

@Test(arguments: ["seven_day", "primary", "secondary"])
func menuBarFallsBackToWeeklyLimit(_ id: String) {
    let weekly = LimitWindow(id: id, title: "週間", usedPercent: 80, resetsAt: nil)
    let other = LimitWindow(id: "spend_limit", title: "追加利用", usedPercent: 10, resetsAt: nil)
    #expect(LimitSnapshot(windows: [other, weekly], observedAt: Date()).menuBarWindow == weekly)
    #expect(LimitSnapshot(windows: [other], observedAt: Date()).menuBarWindow == nil)
    #expect(LimitSnapshot(windows: [], observedAt: Date()).menuBarWindow == nil)
}

@Test(arguments: [(-10.0, 100.0), (0.0, 100.0), (23.5, 76.5), (100.0, 0.0), (120.0, 0.0)])
func remainingPercentageIsClamped(_ used: Double, _ expected: Double) {
    let window = LimitWindow(id: "five_hour", title: "5時間", usedPercent: used, resetsAt: nil)
    #expect(window.remainingPercent(at: Date()) == expected)
}

@Test func expiredFiveHourLimitWaitsForFreshData() {
    let now = Date()
    let expired = LimitWindow(id: "primary", title: "5時間", usedPercent: 40, resetsAt: now)
    let weekly = LimitWindow(id: "secondary", title: "週間", usedPercent: 70, resetsAt: now.addingTimeInterval(3600))
    let limits = LimitSnapshot(windows: [expired, weekly], observedAt: now)
    #expect(limits.menuBarWindow == expired)
    #expect(limits.menuBarWindow?.remainingPercent(at: now) == nil)
    #expect(weekly.remainingPercent(at: now) == 30)
}

@Test(arguments: [(true, nil as Double?), (false, nil as Double?)])
func expiredWindowsHaveNoMenuBarValue(remaining: Bool, expected: Double?) {
    let now = Date()
    let window = LimitWindow(id: "primary", title: "5時間", usedPercent: 40, resetsAt: now)
    #expect(window.menuBarPercentage(remaining: remaining, at: now) == expected)
    #expect(window.menuBarPercentage(remaining: remaining, at: now.addingTimeInterval(1)) == expected)
}

@Test func menuBarPercentageFollowsTheSelectedModeUntilReset() {
    let now = Date()
    let window = LimitWindow(id: "secondary", title: "週間", usedPercent: 40, resetsAt: now.addingTimeInterval(60))
    #expect(window.menuBarPercentage(remaining: true, at: now) == 60)
    #expect(window.menuBarPercentage(remaining: false, at: now) == 40)
    let invalid = LimitWindow(id: "primary", title: "5時間", usedPercent: .nan, resetsAt: now.addingTimeInterval(60))
    #expect(invalid.menuBarPercentage(remaining: false, at: now) == nil)
}

@Test(arguments: [Double.nan, .infinity, -.infinity])
func invalidLimitPercentageIsUnavailable(_ used: Double) {
    let window = LimitWindow(id: "five_hour", title: "5時間", usedPercent: used, resetsAt: nil)
    #expect(window.remainingPercent(at: Date()) == nil)
}

@Test func openCodeGoUsageParsesAllWindows() throws {
    let now = Date()
    let body = #"{"usage":{"rolling":{"status":"ok","percent":28,"resetsAt":"2026-11-04T07:38:32.000Z"},"weekly":{"status":"ok","percent":11,"resetsAt":"2026-11-09T00:00:00.000Z"},"monthly":{"status":"ok","percent":5,"resetsAt":"2026-12-04T02:31:29.000Z"}}}"#
    let limits = try #require(OpenCodeGoAccount.limits(fromResponse: Data(body.utf8), now: now))
    #expect(limits.windows.map(\.id) == ["primary", "secondary", "monthly"])
    #expect(limits.windows.map(\.title) == ["5時間", "週間", "月間"])
    #expect(limits.windows.map(\.usedPercent) == [28, 11, 5])
    #expect(limits.windows[0].resetsAt == ParsedLog.date("2026-11-04T07:38:32Z"))
    #expect(limits.windows[1].resetsAt == ParsedLog.date("2026-11-09T00:00:00Z"))
    #expect(limits.windows[2].resetsAt == ParsedLog.date("2026-12-04T02:31:29Z"))
    #expect(limits.observedAt == now)
}

@Test func openCodeGoUsageNeedsAtLeastOneValidWindow() {
    #expect(OpenCodeGoAccount.limits(fromResponse: Data(#"{"usage":{}}"#.utf8), now: Date()) == nil)
    #expect(OpenCodeGoAccount.limits(fromResponse: Data(#"{"usage":{"rolling":null}}"#.utf8), now: Date()) == nil)
    #expect(OpenCodeGoAccount.limits(fromResponse: Data("not json".utf8), now: Date()) == nil)
}

@Test func openCodeGoCredentialsAreReadFromWrappers() throws {
    #expect(OpenCodeGoCredentials.key(fromEnvironment: ["OPENCODE_API_KEY": "  oc_sk_test  "]) == "oc_sk_test")
    #expect(OpenCodeGoCredentials.key(fromEnvironment: [
        "ANTHROPIC_AUTH_TOKEN": "oc_sk_claude",
        "ANTHROPIC_BASE_URL": "https://opencode.ai/inference/go/anthropic",
    ]) == "oc_sk_claude")
    #expect(OpenCodeGoCredentials.key(fromEnvironment: [
        "ANTHROPIC_AUTH_TOKEN": "claude-token",
        "ANTHROPIC_BASE_URL": "https://api.anthropic.com",
    ]) == nil)

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-tests-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let auth = directory.appendingPathComponent("auth.json")
    try Data(#"{"opencode-go":{"key":"oc_sk_auth"}}"#.utf8).write(to: auth)
    #expect(OpenCodeGoCredentials.key(fromOpenCodeAuth: auth) == "oc_sk_auth")

    let settings = directory.appendingPathComponent("settings.json")
    try Data(#"{"env":{"ANTHROPIC_AUTH_TOKEN":"oc_sk_settings","ANTHROPIC_BASE_URL":"https://opencode.ai/inference/go/anthropic"}}"#.utf8).write(to: settings)
    #expect(OpenCodeGoCredentials.key(fromClaudeSettings: settings) == "oc_sk_settings")
}

@Test(arguments: [
    ("https://opencode.ai/inference/go", true),
    ("https://opencode.ai/inference/go/anthropic", true),
    ("https://OpenCode.ai/inference/go", true),
    ("http://opencode.ai/inference/go", false),
    ("https://proxy.example/opencode.ai/inference/go", false),
    ("https://opencode.ai.evil/inference/go", false),
    ("https://opencode.ai/inference/gopher", false),
    ("https://opencode.ai:8443/inference/go", false)
])
func openCodeGoBaseURLIsMatchedExactly(_ url: String, _ matches: Bool) {
    #expect(OpenCodeGoCredentials.isOpenCodeGoBaseURL(url) == matches)
}

@Test func openCodeGoStatusCodesClassifyAsExpected() throws {
    let now = Date()
    let body = Data(#"{"usage":{"rolling":{"percent":10,"resetsAt":"2026-11-04T07:38:32.000Z"}}}"#.utf8)
    guard case .available(let limits) = OpenCodeGoAccount.readResult(statusCode: 200, data: body, now: now) else {
        Issue.record("A valid usage response must be available")
        return
    }
    #expect(limits.windows.first?.usedPercent == 10)
    #expect(OpenCodeGoAccount.readResult(statusCode: 200, data: Data("not json".utf8), now: now) == .failed)
    #expect(OpenCodeGoAccount.readResult(statusCode: 401, data: body, now: now) == .unauthorized)
    #expect(OpenCodeGoAccount.readResult(statusCode: 403, data: body, now: now) == .unauthorized)
    #expect(OpenCodeGoAccount.readResult(statusCode: 500, data: body, now: now) == .failed)
}

private func snapshot(_ read: ResetCreditRead?) throws -> ResetCreditSnapshot {
    guard case .available(let snapshot) = try #require(read) else { throw CocoaError(.coderInvalidValue) }
    return snapshot
}

@Test func codexResetCreditsKeepAvailableCreditsAndExpiry() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let line = Data(#"{"id":2,"result":{"rateLimitResetCredits":{"availableCount":3,"credits":[{"id":"a","resetType":"codexRateLimits","status":"available","grantedAt":1,"expiresAt":5000,"title":"Full reset","description":null},{"id":"b","status":"available","expiresAt":2000,"title":""},{"id":"c","status":"available","expiresAt":500,"title":null},{"id":"d","status":"redeemed","expiresAt":1500}]}}}"#.utf8)
    let credits = try snapshot(CodexAppServer.resetCredits(fromResponse: line, id: 2, now: now))
    #expect(credits.credits.map(\.id) == ["a", "b", "c"])
    #expect(credits.credits[0].title == "Full reset")
    #expect(credits.credits[1].title == nil)
    // `availableCount` is the server's count at the read, so a credit already past its expiry
    // then is not taken off a second time.
    #expect(credits.remainingCount(at: now) == 3)
    #expect(credits.nextExpiry(at: now) == Date(timeIntervalSince1970: 2000))
    // A credit that expires after the read is no longer usable.
    #expect(credits.remainingCount(at: Date(timeIntervalSince1970: 2_500)) == 2)
    #expect(credits.remainingCount(at: Date(timeIntervalSince1970: 6_000)) == 1)
}

@Test func codexResetCreditsWithoutDetailsKeepTheCount() throws {
    let line = Data(#"{"id":2,"result":{"rateLimitResetCredits":{"availableCount":1,"credits":null}}}"#.utf8)
    let credits = try snapshot(CodexAppServer.resetCredits(fromResponse: line, id: 2, now: Date()))
    #expect(credits.remainingCount(at: Date()) == 1)
    #expect(credits.nextExpiry(at: Date()) == nil)
}

@Test(arguments: [
    (#"{"id":2,"result":{"rateLimitResetCredits":null}}"#, ResetCreditRead.unavailable),
    (#"{"id":2,"error":{"code":-32600,"message":"not signed in"}}"#, .failed),
    (#"{"id":1,"result":{"rateLimitResetCredits":{"availableCount":1,"credits":[]}}}"#, nil),
    (#"{"method":"account/updated","params":{}}"#, nil),
    ("not json", nil),
] as [(String, ResetCreditRead?)])
func codexResetCreditsClassifyOtherMessages(_ line: String, _ expected: ResetCreditRead?) {
    #expect(CodexAppServer.resetCredits(fromResponse: Data(line.utf8), id: 2, now: Date()) == expected)
}

@Test func resetCreditsRefetchDailyUntilTheEarliestExpiryAndHourlyWhenEmpty() {
    let now = Date(timeIntervalSince1970: 0)
    func credits(_ expiries: [TimeInterval]) -> ResetCreditSnapshot {
        let rows = expiries.enumerated().map { ResetCredit(id: "\($0.offset)", expiresAt: Date(timeIntervalSince1970: $0.element)) }
        return ResetCreditSnapshot(availableCount: rows.count, credits: rows, observedAt: now)
    }
    #expect(credits([10.0 * 86_400, 20.0 * 86_400]).nextFetch(after: now) == Date(timeIntervalSince1970: 86_400))
    #expect(credits([3_000.0, 20.0 * 86_400]).nextFetch(after: now) == Date(timeIntervalSince1970: 3_000))
    #expect(credits([]).nextFetch(after: now) == Date(timeIntervalSince1970: 3_600))
    #expect(ResetCreditSnapshot(availableCount: 1, credits: [], observedAt: now).nextFetch(after: now) == Date(timeIntervalSince1970: 86_400))
}

@Test func codexAppServerLimitsIncludeLunaReserveWeekly() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let line = Data(#"{"id":2,"result":{"rateLimits":{"limitId":"codex","planType":"plus","primary":{"usedPercent":13,"windowDurationMins":300,"resetsAt":5000},"secondary":{"usedPercent":79,"windowDurationMins":10080,"resetsAt":9000}},"rateLimitsByLimitId":{"base_model_inference":{"limitId":"base_model_inference","limitName":"gpt-reserve","primary":{"usedPercent":6,"windowDurationMins":10080,"resetsAt":7000},"secondary":null},"codex":{"limitId":"codex","limitName":null,"primary":{"usedPercent":13,"windowDurationMins":300,"resetsAt":5000},"secondary":{"usedPercent":79,"windowDurationMins":10080,"resetsAt":9000}}},"rateLimitResetCredits":null}}"#.utf8)
    let limits = try #require(CodexAppServer.limits(fromResponse: line, id: 2, now: now))
    #expect(limits.windows.map(\.id) == ["primary", "secondary", "base_model_inference_primary"])
    #expect(limits.windows[2] == LimitWindow(id: "base_model_inference_primary", title: "Luna Reserve · 週間",
                                             usedPercent: 6, resetsAt: Date(timeIntervalSince1970: 7000), observedAt: now))
    #expect(limits.plan == "plus")
    #expect(limits.menuBarWindow?.id == "primary")
    #expect(CodexAppServer.limits(fromResponse: line, id: 3, now: now) == nil)
    #expect(CodexAppServer.limits(fromResponse: Data(#"{"id":2,"result":{"rateLimitResetCredits":null}}"#.utf8), id: 2, now: now) == nil)
}

@Test func codexAppServerKeepsMainLimitsWhenThePerIDMapOmitsThem() throws {
    let line = Data(#"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":13,"windowDurationMins":300}},"rateLimitsByLimitId":{"base_model_inference":{"limitId":"base_model_inference","primary":{"usedPercent":6,"windowDurationMins":10080}}}}}"#.utf8)
    let limits = try #require(CodexAppServer.limits(fromResponse: line, id: 2, now: Date()))
    #expect(limits.windows.map(\.id) == ["primary", "base_model_inference_primary"])
}

@Test func codexAppServerDoesNotDuplicateTheMainPoolListedUnderAnotherKey() throws {
    let line = Data(#"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":13,"windowDurationMins":300}},"rateLimitsByLimitId":{"main":{"limitId":"codex","primary":{"usedPercent":13,"windowDurationMins":300}}}}}"#.utf8)
    let limits = try #require(CodexAppServer.limits(fromResponse: line, id: 2, now: Date()))
    #expect(limits.windows.map(\.id) == ["primary"])
}

@Test func reservePoolIDsAreCanonicalAcrossLogsAndTheAppServer() throws {
    let logLine = Data(#"{"type":"event_msg","timestamp":"2026-10-02T03:00:00Z","payload":{"type":"token_count","additional_rate_limits":[{"limit_name":"gpt-reserve","rate_limit":{"primary":{"used_percent":6,"window_duration_mins":10080,"resets_at":7000}}}]}}"#.utf8)
    var parsed = ParsedLog(sessionID: "session")
    parsed.consume(logLine, provider: .codex)
    let log = try #require(parsed.limits)
    #expect(log.windows.map(\.id) == ["base_model_inference_primary"])
    #expect(log.windows.first?.title == "Luna Reserve · 週間")
    let appLine = Data(#"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":13,"windowDurationMins":300}},"rateLimitsByLimitId":{"base_model_inference":{"limitId":"base_model_inference","limitName":"gpt-reserve","primary":{"usedPercent":6,"windowDurationMins":10080,"resetsAt":7000}}}}}"#.utf8)
    let app = try #require(CodexAppServer.limits(fromResponse: appLine, id: 2, now: Date()))
    let merged = log.merging(app)
    #expect(merged.windows.filter { $0.title == "Luna Reserve · 週間" }.count == 1)
}

@Test func mergedLimitsPreferTheNewerSourceAndKeepOtherPools() {
    let old = Date(timeIntervalSince1970: 0), new = Date(timeIntervalSince1970: 60)
    let reserve = LimitWindow(id: "base_model_inference_primary", title: "Luna Reserve · 週間", usedPercent: 6, resetsAt: nil)
    let account = LimitSnapshot(windows: [LimitWindow(id: "primary", title: "5時間", usedPercent: 10, resetsAt: nil), reserve],
                                observedAt: old, plan: "plus")
    let log = LimitSnapshot(windows: [LimitWindow(id: "primary", title: "5時間", usedPercent: 12, resetsAt: nil)], observedAt: new)
    for merged in [log.merging(account), account.merging(log)] {
        #expect(merged.windows.map(\.usedPercent) == [12, 6])
        #expect(merged.observedAt == new)
        #expect(merged.plan == "plus")
    }
    // A rollout from a reserve-only session still shows the main windows first.
    let reserveLog = LimitSnapshot(windows: [reserve], observedAt: new)
    #expect(reserveLog.merging(account).windows.map(\.id) == ["primary", "base_model_inference_primary"])
}

@Test func claudeAccountLimitsReadWindowsAndEnabledExtraUsage() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let body = #"{"five_hour":{"utilization":6.0,"resets_at":"2026-10-11T06:49:59.587124+00:00"},"seven_day":{"utilization":95,"resets_at":"2026-10-13T03:59:59.587142+00:00"},"seven_day_opus":null,"extra_usage":{"is_enabled":false,"utilization":null}}"#
    let limits = try #require(ClaudeAccount.limits(fromResponse: Data(body.utf8), now: now))
    #expect(limits.windows.map(\.id) == ["five_hour", "seven_day"])
    #expect(limits.windows.map(\.usedPercent) == [6, 95])
    #expect(limits.windows[0].resetsAt.map { Int($0.timeIntervalSince1970) } == 1_791_701_399)
    #expect(limits.observedAt == now)
    let extra = #"{"five_hour":null,"extra_usage":{"is_enabled":true,"utilization":40}}"#
    #expect(ClaudeAccount.limits(fromResponse: Data(extra.utf8), now: now)?.windows.map(\.id) == ["spend_limit"])
    #expect(ClaudeAccount.limits(fromResponse: Data(#"{"five_hour":null,"seven_day":null}"#.utf8), now: now) == nil)
    #expect(ClaudeAccount.limits(fromResponse: Data("not json".utf8), now: now) == nil)
}

@Test func resetTimesAreDisplayedToTheNearestMinute() throws {
    // Claude reports the instant just before the minute; its dashboard shows the whole minute.
    let fiveHour = try #require(ParsedLog.date("2026-11-09T01:09:59.571855+00:00"))
    let weekly = try #require(ParsedLog.date("2026-11-10T03:59:59.571876+00:00"))
    #expect(fiveHour.roundedToNearestMinute == ParsedLog.date("2026-11-09T01:10:00Z"))
    #expect(weekly.roundedToNearestMinute == ParsedLog.date("2026-11-10T04:00:00Z"))
    // OpenCode reports plain seconds; 21 seconds past keeps the same minute.
    let rolling = try #require(ParsedLog.date("2026-11-09T01:38:21Z"))
    #expect(rolling.roundedToNearestMinute == ParsedLog.date("2026-11-09T01:38:00Z"))
}

@Test func claudeAccessTokenIsUsedOnlyUntilItExpires() {
    let now = Date(timeIntervalSince1970: 1_000)
    func token(_ json: String) -> String? { ClaudeAccount.accessToken(fromCredentials: Data(json.utf8), now: now) }
    #expect(token(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":1000001}}"#) == "t")
    #expect(token(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":1000000}}"#) == nil)
    #expect(token(#"{"claudeAiOauth":{"accessToken":"t"}}"#) == "t")
    #expect(token(#"{"claudeAiOauth":{"accessToken":""}}"#) == nil)
    #expect(token(#"{"mcpOAuth":{}}"#) == nil)
}

@Test func claudeAccessTokenFallsBackToTheFileWhenTheKeychainItemIsUnusable() {
    let now = Date(timeIntervalSince1970: 1_000)
    let expired = Data(#"{"claudeAiOauth":{"accessToken":"old","expiresAt":1}}"#.utf8)
    let valid = Data(#"{"claudeAiOauth":{"accessToken":"new","expiresAt":2000000}}"#.utf8)
    #expect(ClaudeAccount.accessToken(keychainData: expired, fileData: valid, now: now) == "new")
    #expect(ClaudeAccount.accessToken(keychainData: valid, fileData: expired, now: now) == "new")
    #expect(ClaudeAccount.accessToken(keychainData: nil, fileData: valid, now: now) == "new")
    #expect(ClaudeAccount.accessToken(keychainData: expired, fileData: nil, now: now) == nil)
    #expect(ClaudeAccount.accessToken(keychainData: nil, fileData: nil, now: now) == nil)
    #expect(ClaudeAccount.lookupAccessToken(keychainData: expired, fileData: nil, now: now) == .expired)
    #expect(ClaudeAccount.lookupAccessToken(keychainData: nil, fileData: nil, now: now) == .missing)
    #expect(ClaudeAccount.lookupAccessToken(keychainData: expired, fileData: valid, now: now) == .valid("new"))
}

@Test func claudeRenewalCommandAndExecutableResolution() throws {
    #expect(ClaudeAccount.renewalArguments.contains("-p"))
    #expect(ClaudeAccount.renewalArguments.contains("--no-session-persistence"))
    #expect(ClaudeAccount.renewalArguments.contains("--strict-mcp-config"))
    let shell = ClaudeAccount.renewalShellCommand()
    #expect(shell.contains("'--tools' ''"))
    #expect(shell.hasSuffix("'.'"))

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-claude-cli-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let binary = directory.appendingPathComponent("claude")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    let resolved = ClaudeAccount.resolveClaudeExecutable(environment: ["PATH": directory.path], home: directory)
    #expect(resolved?.path == binary.path)
}

@Test func menuBarShowsSelectedWindowsInOrder() {
    let short = LimitWindow(id: "primary", title: "5時間", usedPercent: 10, resetsAt: nil)
    let weekly = LimitWindow(id: "secondary", title: "週間", usedPercent: 20, resetsAt: nil)
    let monthly = LimitWindow(id: "monthly", title: "月間", usedPercent: 30, resetsAt: nil)
    let limits = LimitSnapshot(windows: [monthly, weekly, short], observedAt: Date())
    #expect(limits.menuBarWindows(for: [.fiveHour, .monthly]) == [short, monthly])
    #expect(limits.menuBarWindows(for: [.fiveHour, .weekly, .monthly]) == [short, weekly, monthly])
    #expect(limits.menuBarWindows(for: []) == [])
}

@Test func menuBarMarksMissingSelectedWindows() {
    let short = LimitWindow(id: "five_hour", title: "5時間", usedPercent: 10, resetsAt: nil)
    let limits = LimitSnapshot(windows: [short], observedAt: Date())
    #expect(limits.menuBarWindows(for: [.fiveHour, .weekly]) == [short, nil])
}

@Test func menuBarFallsBackWhenNoSelectedWindowIsKnown() {
    // A weekly-only Codex plan reports its weekly window as primary.
    let weekly = LimitWindow(id: "primary", title: "週間", usedPercent: 20, resetsAt: nil)
    let limits = LimitSnapshot(windows: [weekly], observedAt: Date())
    #expect(limits.window(.fiveHour) == nil)
    #expect(limits.window(.weekly) == weekly)
    #expect(limits.menuBarWindows(for: [.fiveHour]) == [weekly])
    #expect(LimitSnapshot(windows: [], observedAt: Date()).menuBarWindows(for: [.fiveHour, .weekly]) == [nil, nil])
}

@Test func additionalPoolsAreNotMenuBarWindows() {
    let pool = LimitWindow(id: "luna_primary", title: "Luna Reserve · 5時間", usedPercent: 50, resetsAt: nil)
    #expect(LimitWindowKind.allCases.allSatisfy { !$0.matches(pool) })
}

@Test func codexAppServerAddsAMainPoolWithoutALimitID() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    // The per-ID map lists only Luna Reserve; the main pool has no `limitId` and is Codex's own.
    let line = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":13,"windowDurationMins":300}},"rateLimitsByLimitId":{"base_model_inference":{"limitId":"base_model_inference","primary":{"usedPercent":6,"windowDurationMins":10080}}}}}"#.utf8)
    let limits = try #require(CodexAppServer.limits(fromResponse: line, id: 2, now: now))
    #expect(limits.windows.map(\.id) == ["primary", "base_model_inference_primary"])
    // The same pool listed in the map under another key is not added twice.
    let duplicate = Data(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":13,"windowDurationMins":300}},"rateLimitsByLimitId":{"main":{"primary":{"usedPercent":13,"windowDurationMins":300}}}}}"#.utf8)
    let single = try #require(CodexAppServer.limits(fromResponse: duplicate, id: 2, now: now))
    #expect(single.windows.count == 1)
}

@Test func mergingLimitsKeepsTheLatestReadOfEachWindow() {
    let base = Date(timeIntervalSince1970: 10_000)
    // The status line read the 5-hour window just now but still carries a weekly figure from earlier.
    let bridge = LimitSnapshot(windows: [
        LimitWindow(id: "five_hour", title: "5時間", usedPercent: 40, resetsAt: nil, observedAt: base),
        LimitWindow(id: "seven_day", title: "週間", usedPercent: 10, resetsAt: nil, observedAt: base.addingTimeInterval(-600)),
    ], observedAt: base)
    let account = LimitSnapshot(windows: [
        LimitWindow(id: "five_hour", title: "5時間", usedPercent: 30, resetsAt: nil, observedAt: base.addingTimeInterval(-60)),
        LimitWindow(id: "seven_day", title: "週間", usedPercent: 12, resetsAt: nil, observedAt: base.addingTimeInterval(-60)),
    ], observedAt: base.addingTimeInterval(-60))
    for merged in [bridge.merging(account), account.merging(bridge)] {
        #expect(merged.windows.map(\.usedPercent) == [40, 12])
        #expect(merged.observedAt == base)
    }
    // A window from a file without per-window times takes its snapshot's time.
    let legacy = LimitSnapshot(windows: [LimitWindow(id: "seven_day", title: "週間", usedPercent: 50, resetsAt: nil)],
                               observedAt: base.addingTimeInterval(60))
    #expect(bridge.merging(legacy).windows.first { $0.id == "seven_day" }?.observedAt == base.addingTimeInterval(60))
}

@Test func everyLimitSourceRecordsWhenEachWindowWasRead() throws {
    let now = Date(timeIntervalSince1970: 5_000)
    let claude = try #require(ClaudeAccount.limits(fromResponse: Data(#"{"five_hour":{"utilization":10},"extra_usage":{"is_enabled":true,"utilization":3}}"#.utf8), now: now))
    let go = try #require(OpenCodeGoAccount.limits(fromResponse: Data(#"{"usage":{"rolling":{"percent":1},"monthly":{"percent":2}}}"#.utf8), now: now))
    let codex = try #require(CodexAppServer.limits(fromResponse: Data(#"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":13}}}}"#.utf8), id: 2, now: now))
    let agy = try #require(AntigravityAccount.limits(fromResponse: Data(#"{"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.9,"reset_time":"2026-12-05T09:12:41Z"}]}]}}}"#.utf8), now: now))
    for limits in [claude, go, codex, agy] {
        #expect(!limits.windows.isEmpty)
        #expect(limits.windows.allSatisfy { $0.observedAt == now })
    }
}

@Test func antigravityLimitsParsePoolsOrderWindowsAndIgnoreEpochReset() throws {
    let now = try #require(ParsedLog.date("2026-12-05T05:00:00Z"))
    let body = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.8,"reset_time":"2026-12-05T09:00:00Z"}]},{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.98,"reset_time":"2026-12-12T04:12:41Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.94,"reset_time":"2026-12-05T09:12:41Z"}]}]}}}"#
    let limits = try #require(AntigravityAccount.limits(fromResponse: Data(body.utf8), now: now))
    #expect(limits.windows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
    #expect(limits.windows.map(\.title) == ["Gemini · 5時間", "Gemini · 週間", "Claude & GPT · 5時間", "Claude & GPT · 週間"])
    #expect(abs(limits.windows[0].usedPercent - 6) < 0.0001)
    #expect(abs(limits.windows[1].usedPercent - 2) < 0.0001)
    #expect(abs(limits.windows[2].usedPercent - 20) < 0.0001)
    #expect(limits.windows[3].usedPercent == 0)
    // Unix epoch 0 means the quota window has not started yet and must not show as expired.
    #expect(limits.windows[3].resetsAt == nil)
    #expect(!limits.windows[3].expired(at: now))
    // Menu bar selections match the primary Gemini pool and ignore the third-party pool.
    #expect(limits.menuBarWindows(for: [.fiveHour, .weekly]).map { $0?.id } == ["gemini-5h", "gemini-weekly"])
    #expect(LimitWindowKind.allCases.allSatisfy { !$0.matches(limits.windows[2]) && !$0.matches(limits.windows[3]) })
    // Login-shell startup chatter ahead of the JSON payload is tolerated.
    let prefixed = Data(("Welcome\n" + body + "\n").utf8)
    #expect(AntigravityAccount.limits(fromResponse: prefixed, now: now)?.windows.map(\.id) == limits.windows.map(\.id))
    #expect(AntigravityAccount.limits(fromResponse: Data("not json".utf8), now: now) == nil)
}
