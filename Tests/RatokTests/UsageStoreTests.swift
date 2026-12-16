import Foundation
import Testing
@testable import Ratok
import UsageCore

@MainActor
private struct Harness {
    let logs = FakeLogs()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var today: Date { UsagePeriod.today.start(now: now) }
    var week: Date { UsagePeriod.week.start(now: now) }
    let limits = LimitSnapshot(windows: [LimitWindow(id: "five_hour", title: "5時間", usedPercent: 40,
                                                     resetsAt: nil, observedAt: Date(timeIntervalSince1970: 1_800_000_000))],
                               observedAt: Date(timeIntervalSince1970: 1_800_000_000))

    init() {
        logs.answers[today] = [.claude: [.claude: snapshot(.claude, input: 100, limits: limits)],
                               .codex: [.codex: snapshot(.codex, input: 10)],
                               .antigravity: [.antigravity: snapshot(.antigravity, input: 25)]]
        logs.answers[week] = [.claude: [.claude: snapshot(.claude, input: 700, limits: limits)],
                              .codex: [.codex: snapshot(.codex, input: 70)],
                              .antigravity: [.antigravity: snapshot(.antigravity, input: 175)]]
    }

    func store(claudeAccount: LimitSnapshot? = nil, antigravityAccount: LimitSnapshot? = nil) -> UsageStore {
        UsageStore(dependencies: makeDependencies(logs: logs, now: now, claudeAccount: claudeAccount,
                                                  antigravityAccount: antigravityAccount))
    }
}

@MainActor
@Test func switchingPeriodKeepsLimitsAndCountsTheNewPeriod() async {
    let harness = Harness()
    let store = harness.store()
    await store.refresh()
    #expect(store.snapshots[.claude]?.tokens.input == 100)
    #expect(store.awaitingProviders.isEmpty)

    store.period = .week
    // Limits stay on screen; token figures are unknown until the week is counted.
    #expect(store.snapshots[.claude]?.limits == harness.limits)
    #expect(store.snapshots[.claude]?.tokens.total == 0)
    #expect(store.awaitingProviders == Set(Provider.allCases))

    await store.refresh()
    #expect(store.snapshots[.claude]?.tokens.input == 700)
    #expect(store.snapshots[.codex]?.tokens.input == 70)
    #expect(store.snapshots[.antigravity]?.tokens.input == 175)
    #expect(store.awaitingProviders.isEmpty)
    #expect(harness.logs.calls.suffix(3).allSatisfy { $0.start == harness.week })
}

@MainActor
@Test func cliInstallUpdatesStatusAndIsolatesErrorsFromClaudeError() {
    let logs = FakeLogs()
    var status: CLIInstallStatus = .notInstalled
    var shouldFail = false
    var deps = makeDependencies(logs: logs, now: Date(timeIntervalSince1970: 1_800_000_000))
    deps.cliStatus = { status }
    deps.installCLI = {
        if shouldFail { throw CLIInstallerError.existingFileConflict(path: "/tmp/ratok") }
        status = .installed
    }
    deps.uninstallCLI = {
        status = .notInstalled
    }

    let store = UsageStore(dependencies: deps)
    #expect(store.cliStatus == .notInstalled)

    store.installCLI()
    #expect(store.cliStatus == .installed)
    #expect(store.cliError == nil)

    shouldFail = true
    store.installCLI()
    #expect(store.cliError != nil)
    #expect(store.error == nil)

    store.uninstallCLI()
    #expect(store.cliStatus == .notInstalled)
    #expect(store.cliError == nil)
}

@MainActor
@Test func aScanThatStartedBeforeAPeriodSwitchIsDiscardedAndRepeated() async {
    let harness = Harness()
    let store = harness.store()
    harness.logs.holds = true
    let refresh = Task { await store.refresh() }
    await waitUntil { harness.logs.heldCount == 3 }
    store.period = .week
    harness.logs.holds = false
    harness.logs.release()
    await refresh.value
    // The figures counted for today never reach the screen; the week is counted instead.
    #expect(store.snapshots[.claude]?.tokens.input == 700)
    #expect(harness.logs.calls.map(\.start) == [harness.today, harness.today, harness.today, harness.week, harness.week, harness.week])
}

@MainActor
@Test func streamedFiguresAppearWhileTheOtherLogIsStillRead() async {
    let harness = Harness()
    let store = harness.store()
    harness.logs.holds = true
    harness.logs.partial[.claude] = [.claude: snapshot(.claude, input: 42)]
    let refresh = Task { await store.refresh() }
    await waitUntil { harness.logs.heldCount == 3 }
    // Claude's partial figures are shown; ChatGPT is still waiting for its first figures.
    #expect(store.snapshots[.claude]?.tokens.input == 42)
    #expect(store.countingUsage)
    #expect(store.snapshots[.codex] == nil)
    harness.logs.holds = false
    harness.logs.release()
    await refresh.value
    #expect(store.snapshots[.claude]?.tokens.input == 100)
    #expect(!store.countingUsage)
}

@MainActor
@Test func streamedFiguresFromAnEarlierPeriodAreIgnored() async {
    let harness = Harness()
    let store = harness.store()
    await store.refresh()
    harness.logs.holds = true
    harness.logs.partial[.claude] = [.claude: snapshot(.claude, input: 1)]
    store.period = .week
    let refresh = Task { await store.refresh() }
    await waitUntil { harness.logs.heldCount == 3 }
    #expect(store.snapshots[.claude]?.tokens.input == 1)
    // Switching back invalidates the week's scan; its late figures must not be shown for today.
    store.period = .today
    harness.logs.holds = false
    harness.logs.release()
    await refresh.value
    #expect(store.snapshots[.claude]?.tokens.input == 100)
}

@MainActor
@Test func hidingAProviderStopsReadingItsLogsAndRefreshes() async {
    let harness = Harness()
    let store = harness.store()
    await store.refresh()
    let before = harness.logs.calls.count
    // OpenCode Go also counts from Claude and Codex logs, so both must be hidden for a log to be skipped.
    store.updateSettings(for: .openCodeGo) { $0.visible = false }
    store.updateSettings(for: .codex) { $0.visible = false }
    store.updateSettings(for: .antigravity) { $0.visible = false }
    await waitUntil { !store.refreshing && harness.logs.calls.count > before }
    await waitUntil { !store.refreshing }
    await store.refresh()
    #expect(harness.logs.calls.suffix(1).map(\.source) == [.claude])
    #expect(store.snapshots[.codex] == nil)
    #expect(store.snapshots[.antigravity] == nil)
    #expect(store.visibleProviders == [.claude])
}

@MainActor
@Test func accountLimitsMergeWithLogLimitsPerWindowByFetchTime() async {
    let harness = Harness()
    // The account read the 5-hour window later than the status line, and also knows the weekly one.
    let later = harness.now.addingTimeInterval(120)
    let account = LimitSnapshot(windows: [
        LimitWindow(id: "five_hour", title: "5時間", usedPercent: 55, resetsAt: nil, observedAt: later),
        LimitWindow(id: "seven_day", title: "週間", usedPercent: 20, resetsAt: nil, observedAt: later),
    ], observedAt: later)
    let store = harness.store(claudeAccount: account)
    await store.refresh()
    await waitUntil { store.snapshots[.claude]?.limits?.windows.count == 2 }
    let windows = store.snapshots[.claude]?.limits?.windows ?? []
    #expect(windows.map(\.id) == ["five_hour", "seven_day"])
    #expect(windows.first?.usedPercent == 55)
    #expect(store.menuBarValues(for: .claude) == ["45%"])
}

@MainActor
@Test func antigravityAccountLimitsPopulateDashboardAndMenuBarFromGeminiPool() async {
    let harness = Harness()
    let account = LimitSnapshot(windows: [
        LimitWindow(id: "gemini-5h", title: "Gemini · 5時間", usedPercent: 12, resetsAt: nil, observedAt: harness.now),
        LimitWindow(id: "gemini-weekly", title: "Gemini · 週間", usedPercent: 4, resetsAt: nil, observedAt: harness.now),
        LimitWindow(id: "3p-5h", title: "Claude & GPT · 5時間", usedPercent: 50, resetsAt: nil, observedAt: harness.now),
    ], observedAt: harness.now)
    let store = harness.store(antigravityAccount: account)
    await store.refresh()
    await waitUntil { store.snapshots[.antigravity]?.limits?.windows.count == 3 }
    #expect(store.snapshots[.antigravity]?.limits?.windows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h"])
    #expect(store.menuBarValues(for: .antigravity) == ["88%"])
}

@MainActor
@Test func aFirstLaunchFollowsTheSystemAndEarlierInstallationsKeepJapanese() {
    let logs = FakeLogs()
    var dependencies = makeDependencies(logs: logs, now: Date(), language: .english)
    let first = UsageStore(dependencies: dependencies)
    #expect(first.language == .english)
    // The choice is saved, so a later change of the macOS language does not switch the app.
    #expect(dependencies.defaults.string(forKey: "appLanguage") == "en")
    dependencies.systemLanguage = { .japanese }
    #expect(UsageStore(dependencies: dependencies).language == .english)

    // An installation from before this version, which never saved a language, was shown in Japanese.
    let existing = makeDependencies(logs: logs, now: Date(), language: .english)
    existing.defaults.set("week", forKey: "period")
    #expect(UsageStore(dependencies: existing).language == .japanese)
    #expect(existing.defaults.string(forKey: "appLanguage") == "ja")
}

@MainActor
@Test(arguments: [(["ja-JP", "en-US"], AppLanguage.japanese), (["ja"], .japanese), (["en-GB", "ja-JP"], .english),
                  (["fr-FR"], .english), ([], .english)])
func systemLanguageDefault(preferred: [String], expected: AppLanguage) {
    #expect(AppLanguage.systemDefault(preferredLanguages: preferred) == expected)
}
