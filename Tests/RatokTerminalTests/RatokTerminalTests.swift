import Foundation
import Testing
@testable import RatokTerminal
import UsageCore

// MARK: Text width

@Test func wideCharactersTakeTwoColumns() {
    #expect(displayWidth("abc") == 3)
    #expect(displayWidth("5時間") == 5)
    #expect(displayWidth("（あと3時間）") == 13)
    #expect(displayWidth("█░·…●") == 5)
}

@Test func truncationKeepsWithinTheWidthAndMarksTheCut() {
    let line = StyledLine([Span("ab", .bold), Span("あいう", .red)])
    let cut = line.truncated(to: 5)
    #expect(cut.width <= 5)
    #expect(cut.plainText == "abあ…")
    #expect(line.truncated(to: 8) == line)
    #expect(line.padded(to: 10).width == 10)
}

@Test func colorIsOnlyAddedWhenAsked() {
    let line = StyledLine([Span("x", .red), Span("y")])
    #expect(line.rendered(color: false) == "xy")
    #expect(line.rendered(color: true) == "\u{1B}[31mx\u{1B}[0my")
}

// MARK: Arguments

@Test func otherModesAreLeftToTheStatusLineCommands() {
    #expect(TerminalOptions.parse(["RatokCLI", "--diagnose"]) == nil)
    #expect(TerminalOptions.parse(["RatokCLI", "--capture-claude"]) == nil)
}

@Test func argumentsSelectOutputPeriodGroupingAndProviders() throws {
    let tui = try #require(TerminalOptions.parse(["RatokCLI", "--tui"])).get()
    #expect(tui.output == .interactive)
    #expect(tui.period == .today)
    #expect(tui.grouping == .model)
    #expect(tui.providers == Provider.menuBarOrder)

    let once = try #require(TerminalOptions.parse(
        ["RatokCLI", "--once", "--period", "7d", "--group", "tool-model", "--providers", "gemini,claude"])).get()
    #expect(once.output == .text)
    #expect(once.period == .week)
    #expect(once.grouping == .toolAndModel)
    // Always in the dashboard's order, whatever order they were given in.
    #expect(once.providers == [.claude, .antigravity])

    #expect(try #require(TerminalOptions.parse(["RatokCLI", "--json", "--period", "month"])).get().period == .thisMonth)
    #expect(try #require(TerminalOptions.parse(["RatokCLI", "--json", "--period", "30d"])).get().period == .month)
}

@Test func invalidArgumentsAreReported() {
    #expect(TerminalOptions.parse(["RatokCLI", "--tui", "--json"]) == .failure(.conflictingOutputs))
    #expect(TerminalOptions.parse(["RatokCLI", "--tui", "--period"]) == .failure(.missingValue("--period")))
    #expect(TerminalOptions.parse(["RatokCLI", "--tui", "--period", "year"])
        == .failure(.invalidValue(option: "--period", value: "year")))
    #expect(TerminalOptions.parse(["RatokCLI", "--once", "--providers", "claude,bard"])
        == .failure(.invalidValue(option: "--providers", value: "claude,bard")))
    #expect(TerminalOptions.parse(["RatokCLI", "--once", "--verbose"]) == .failure(.unknownArgument("--verbose")))
}

// MARK: Keys

@Test func keysAreDecodedFromRawInput() {
    #expect(decodeKeys(Array("q1g".utf8)) == [.character("q"), .character("1"), .character("g")])
    #expect(decodeKeys(Array("\u{1B}[A\u{1B}[B\u{1B}[6~".utf8)) == [.up, .down, .pageDown])
    #expect(decodeKeys([0x1B]) == [.escape])
    #expect(decodeKeys([0x03]) == [.interrupt])
    // Unknown sequences such as Ctrl+Right are skipped rather than read as Escape and letters.
    #expect(decodeKeys(Array("\u{1B}[1;5Cr".utf8)) == [.character("r")])
}

// MARK: Layout

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func codexState(used: Double = 80, resetsIn: TimeInterval = 2 * 3600, counting: Bool = false) -> DashboardState {
    var snapshot = UsageSnapshot()
    snapshot.endpoint = .codex
    snapshot.tokens = TokenUsage(input: 1_000_000, output: 100_000)
    snapshot.usageByGroup = [UsageGroup(model: "gpt-6.2-sol", tool: .codex): snapshot.tokens]
    snapshot.limits = LimitSnapshot(windows: [
        LimitWindow(id: "primary", title: "5時間", usedPercent: used, resetsAt: now.addingTimeInterval(resetsIn), observedAt: now),
    ], observedAt: now)
    var state = DashboardState(providers: [.codex], period: .today, grouping: .model, now: now)
    state.snapshots = [.codex: snapshot]
    state.countingUsage = counting
    state.updatedAt = now
    return state
}

private func renderer(width: Int = 100) -> DashboardRenderer {
    DashboardRenderer(width: width, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
}

@Test func sectionShowsLimitsTokensCostAndBreakdown() {
    let text = renderer().body(codexState()).map(\.plainText).joined(separator: "\n")
    #expect(text.contains("ChatGPT"))
    #expect(text.contains("推定 $3.00"))
    #expect(text.contains("5時間"))
    #expect(text.contains("80% 使用 · 残20%"))
    #expect(text.contains("あと2時間"))
    #expect(text.contains("入力 1M"))
    #expect(text.contains("出力 100K"))
    #expect(text.contains("gpt-6.2-sol"))
}

@Test func highUsageIsColored() {
    let line = renderer().body(codexState(used: 92)).first { $0.plainText.contains("5時間") }
    #expect(line?.spans.contains { $0.style == .red && $0.text.contains("92%") } == true)
}

@Test func expiredWindowWaitsForRefresh() {
    let text = renderer().body(codexState(resetsIn: -60)).map(\.plainText).joined(separator: "\n")
    #expect(text.contains("再取得待ち"))
    #expect(text.contains("リセット時刻を過ぎています"))
    #expect(!text.contains("80% 使用"))
}

@Test func tokensWaitWhileThePeriodIsCounted() {
    let text = renderer().body(codexState(counting: true)).map(\.plainText).joined(separator: "\n")
    #expect(text.contains("集計中…"))
    #expect(!text.contains("推定"))
    // Limits do not depend on the period and stay on screen.
    #expect(text.contains("80% 使用"))
}

@Test(arguments: [40, 60, 80, 120])
func linesFitTheTerminalWidth(_ width: Int) {
    var state = codexState()
    state.providers = Provider.menuBarOrder
    state.openCodeGoKeyFound = false
    let renderer = renderer(width: width)
    #expect(renderer.header(state).width <= width)
    for line in renderer.body(state) { #expect(line.width <= width) }
}

@Test func missingOpenCodeGoKeyIsExplained() {
    var state = DashboardState(providers: [.openCodeGo], period: .today, grouping: .model, now: now)
    state.openCodeGoKeyFound = false
    state.updatedAt = now
    let text = renderer().body(state).map(\.plainText).joined()
    #expect(text.contains("APIキーが見つかりません"))
}

@Test func longBreakdownsAreCut() {
    var state = codexState()
    var snapshot = state.snapshots[.codex]!
    for index in 0..<12 {
        snapshot.usageByGroup[UsageGroup(model: "model-\(index)")] = TokenUsage(input: 100 + index, output: 1)
    }
    state.snapshots[.codex] = snapshot
    let text = DashboardRenderer(width: 100, breakdownLimit: 5).body(state).map(\.plainText).joined(separator: "\n")
    #expect(text.contains("… 他8件"))
}

@Test func relativeTimesReadToTheMinute() {
    #expect(relative(now.addingTimeInterval(45 * 60), now: now) == "あと45分")
    #expect(relative(now.addingTimeInterval(2 * 3600), now: now) == "あと2時間")
    #expect(relative(now.addingTimeInterval(2 * 3600 + 30 * 60), now: now) == "あと2時間30分")
    #expect(relative(now.addingTimeInterval(27 * 3600), now: now) == "あと1日3時間")
    #expect(elapsed(since: now.addingTimeInterval(-15 * 60), now: now) == "15分前")
}

// MARK: JSON

@Test func jsonReportCarriesFiguresAndLimits() throws {
    let data = try UsageJSON(state: codexState()).encoded()
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["period"] as? String == "today")
    let provider = try #require((object["providers"] as? [[String: Any]])?.first)
    #expect(provider["id"] as? String == "codex")
    #expect((provider["tokens"] as? [String: Any])?["input"] as? Int == 1_000_000)
    #expect((provider["estimatedCost"] as? [String: Any])?["usd"] as? Double == 3)
    let limit = try #require((provider["limits"] as? [[String: Any]])?.first)
    #expect(limit["usedPercent"] as? Double == 80)
    #expect(limit["expired"] as? Bool == false)
    #expect((provider["breakdown"] as? [[String: Any]])?.first?["model"] as? String == "gpt-6.2-sol")
}
