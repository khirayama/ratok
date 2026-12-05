import Foundation
import Testing
@testable import Ratok
import UsageCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private func formatter(_ language: AppLanguage = .english, mode: MenuBarPercentageMode = .remaining,
                       kinds: [LimitWindowKind] = [.fiveHour], windows: [LimitWindow] = [],
                       usage: UsageSnapshot? = nil, showsCost: Bool = false, showsTokens: Bool = false) -> MenuBarFormatter {
    var settings = ProviderSettings()
    settings.limitWindows = kinds
    settings.showsCost = showsCost
    settings.showsTokens = showsTokens
    return MenuBarFormatter(language: language, percentageMode: mode, showsPercentSign: true, includesCache: false,
                            period: .today, now: now, settings: [.codex: settings],
                            limits: windows.isEmpty ? [:] : [.codex: LimitSnapshot(windows: windows, observedAt: now)],
                            usage: usage.map { [.codex: $0] } ?? [:])
}

private let fiveHour = LimitWindow(id: "primary", title: "5時間", usedPercent: 30, resetsAt: now.addingTimeInterval(600))
private let weekly = LimitWindow(id: "secondary", title: "週間", usedPercent: 80, resetsAt: now.addingTimeInterval(86_400))

@MainActor
@Test func limitValuesShareOnePercentSign() {
    #expect(formatter(kinds: [.fiveHour, .weekly], windows: [fiveHour, weekly]).values(for: .codex) == ["70/20%"])
    #expect(formatter(mode: .used, kinds: [.fiveHour, .weekly], windows: [fiveHour, weekly]).values(for: .codex) == ["30/80%"])
    #expect(formatter(kinds: [.fiveHour, .weekly], windows: [weekly]).values(for: .codex) == ["—/20%"])
    #expect(formatter(windows: []).values(for: .codex) == ["—"])
}

@MainActor
@Test func anExpiredWindowHasNoValueAndSaysItWaits() {
    let expired = LimitWindow(id: "primary", title: "5時間", usedPercent: 30, resetsAt: now.addingTimeInterval(-1))
    let english = formatter(windows: [expired])
    #expect(english.values(for: .codex) == ["—"])
    #expect(english.help(for: .codex) == "ChatGPT: 5-hour waiting for refresh")
    #expect(formatter(.japanese, windows: [expired]).help(for: .codex) == "ChatGPT: 5時間枠は再取得待ち")
}

@MainActor
@Test func usageFiguresWaitForTheirPeriodAndThenShowCostAndTokens() {
    let counting = formatter(kinds: [], showsCost: true, showsTokens: true)
    #expect(counting.values(for: .codex) == ["—", "—"])
    #expect(counting.help(for: .codex) == "ChatGPT: loading usage for Today")
    var usage = UsageSnapshot()
    usage.endpoint = .codex
    usage.tokens = TokenUsage(input: 1_500, output: 500, cacheRead: 1_000)
    let counted = formatter(kinds: [], usage: usage, showsTokens: true)
    #expect(counted.values(for: .codex) == ["1K"])
    #expect(counted.help(for: .codex) == "ChatGPT: Today 1,000 tokens (input 500 · output 500, excluding cache)")
}

@MainActor
@Test func antigravityMenuBarShowsGeminiPoolWithLocalizedTitle() {
    var settings = ProviderSettings()
    settings.limitWindows = [.fiveHour, .weekly]
    let limits = LimitSnapshot(windows: [
        LimitWindow(id: "gemini-5h", title: "Gemini · 5時間", usedPercent: 6, resetsAt: now.addingTimeInterval(600)),
        LimitWindow(id: "gemini-weekly", title: "Gemini · 週間", usedPercent: 2, resetsAt: now.addingTimeInterval(86_400)),
        LimitWindow(id: "3p-5h", title: "Claude & GPT · 5時間", usedPercent: 50, resetsAt: now.addingTimeInterval(600)),
    ], observedAt: now)
    let english = MenuBarFormatter(language: .english, percentageMode: .remaining, showsPercentSign: true,
                                   includesCache: false, period: .today, now: now,
                                   settings: [.antigravity: settings], limits: [.antigravity: limits], usage: [:])
    #expect(english.values(for: .antigravity) == ["94/98%"])
    #expect(english.help(for: .antigravity) == "Gemini: Gemini · 5-hour remaining 94%\nGemini: Gemini · Weekly remaining 98%")
}
