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
        UsageStore(dependencies: makeDependencies(logs: logs, now: now,
                                                  claudeAccount: claudeAccount.map(ClaudeAccountRead.available) ?? .unavailable,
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

@MainActor
@Test func remoteSyncMergesTokensLimitsAndClearsExpiredTokenNotice() async {
    let harness = Harness()
    harness.logs.answers[harness.today]?[.claude] = [.claude: snapshot(.claude, input: 100, limits: nil)]
    let freshRemoteLimit = LimitSnapshot(
        windows: [LimitWindow(id: "five_hour", title: "5時間", usedPercent: 18, resetsAt: nil, observedAt: harness.now.addingTimeInterval(60))],
        observedAt: harness.now.addingTimeInterval(60)
    )
    let remoteCredits = ResetCreditSnapshot(availableCount: 3, credits: [], observedAt: harness.now.addingTimeInterval(60))
    let deps = makeDependencies(
        logs: harness.logs,
        now: harness.now,
        claudeAccount: .tokenExpired,
        fetchRemote: { host, period, _ in
            var remoteClaude = snapshot(.claude, input: 250, limits: freshRemoteLimit)
            remoteClaude.usageByGroup = [UsageGroup(model: "claude-opus-4-6", effort: "high", tool: .claudeCode): TokenUsage(input: 250, output: 1)]
            return .success(RemoteSyncSnapshot(
                hostID: host.id,
                host: host.host,
                period: period,
                snapshots: [.claude: remoteClaude],
                codexResetCredits: remoteCredits,
                fetchedAt: harness.now
            ))
        }
    )
    let store = UsageStore(dependencies: deps)
    await store.refresh()
    await waitUntil { store.claudeTokenExpired }
    #expect(store.showsClaudeTokenExpiredNotice)

    #expect(store.addRemoteHost(host: "-oBad") != nil)
    #expect(store.addRemoteHost(host: "mac1") == nil)
    #expect(store.addRemoteHost(host: "MAC1") != nil)

    let hostID = store.remoteHosts[0].id
    await waitUntil { store.remoteStatuses[hostID] == .connected(harness.now) }

    #expect(store.snapshots[.claude]?.tokens.input == 350)
    #expect(store.snapshots[.claude]?.limits?.windows.first?.usedPercent == 18)
    #expect(store.codexResetCredits?.availableCount == 3)
    #expect(!store.showsClaudeTokenExpiredNotice)

    // Disabling immediately drops the remote contribution.
    store.setRemoteHostEnabled(hostID, enabled: false)
    #expect(store.snapshots[.claude]?.tokens.input == 100)
    #expect(store.codexResetCredits == nil)
    #expect(store.showsClaudeTokenExpiredNotice)

    // Persistence check.
    let reloaded = UsageStore(dependencies: deps)
    #expect(reloaded.remoteHosts.count == 1)
    #expect(reloaded.remoteHosts.first?.host == "mac1")
    #expect(reloaded.remoteHosts.first?.enabled == false)

    store.removeRemoteHost(hostID)
    #expect(store.remoteHosts.isEmpty)
}

@MainActor
@Test func autoRenewClaudeTokenDefaultsOffAndSkipsWhenFreshLimitsExist() async {
    let harness = Harness()
    harness.logs.answers[harness.today]?[.claude] = [.claude: snapshot(.claude, input: 100, limits: nil)]
    var accountRead: ClaudeAccountRead = .tokenExpired
    var renewCalls = 0
    var deps = makeDependencies(
        logs: harness.logs,
        now: harness.now,
        claudeAccount: .tokenExpired,
        renewClaudeToken: {
            renewCalls += 1
            accountRead = .available(harness.limits)
            return .succeeded
        }
    )
    deps.readClaudeAccount = { accountRead }

    let store = UsageStore(dependencies: deps)
    #expect(!store.autoRenewClaudeToken)
    await store.refresh()
    await waitUntil { store.claudeTokenExpired }
    #expect(renewCalls == 0)

    store.autoRenewClaudeToken = true
    await waitUntil { !store.claudeTokenExpired && !store.claudeTokenRenewing }
    #expect(renewCalls == 1)
    #expect(store.snapshots[.claude]?.limits == harness.limits)

    // When fresh limits already exist (e.g. from local status line or SSH remote), auto-renew is skipped.
    let harnessFresh = Harness()
    var freshRenewCalls = 0
    var freshAccount: ClaudeAccountRead = .unavailable
    var freshNow = harnessFresh.now
    var freshDeps = makeDependencies(
        logs: harnessFresh.logs,
        now: freshNow,
        claudeAccount: .unavailable,
        renewClaudeToken: {
            freshRenewCalls += 1
            return .succeeded
        }
    )
    freshDeps.now = { freshNow }
    freshDeps.readClaudeAccount = { freshAccount }
    freshDeps.defaults.set(true, forKey: "autoRenewClaudeToken")
    let freshStore = UsageStore(dependencies: freshDeps)
    await freshStore.refresh()
    freshAccount = .tokenExpired
    freshNow = freshNow.addingTimeInterval(15)
    await freshStore.refresh(manual: true)
    await waitUntil { freshStore.claudeTokenExpired }
    #expect(!freshStore.showsClaudeTokenExpiredNotice)
    #expect(freshRenewCalls == 0)
}

@MainActor
@Test func autoRenewRespectsCooldownAndManualRenewSurfacesErrors() async {
    let harness = Harness()
    harness.logs.answers[harness.today]?[.claude] = [.claude: snapshot(.claude, input: 100, limits: nil)]
    var renewCalls = 0
    var nextOutcome: ClaudeTokenRenewalResult = .notInstalled
    var nextRead: ClaudeAccountRead = .tokenExpired
    var deps = makeDependencies(
        logs: harness.logs,
        now: harness.now,
        claudeAccount: .tokenExpired,
        renewClaudeToken: {
            renewCalls += 1
            return nextOutcome
        }
    )
    deps.readClaudeAccount = { nextRead }
    deps.defaults.set(true, forKey: "autoRenewClaudeToken")

    let store = UsageStore(dependencies: deps)
    await store.refresh()
    await waitUntil { renewCalls == 1 && !store.claudeTokenRenewing }
    // Cooldown prevents repeated auto-renew within 30 minutes.
    await store.refresh(manual: true)
    #expect(renewCalls == 1)

    // Manual renew surfaces errors and clears them once renewal succeeds.
    store.renewClaudeTokenManually()
    await waitUntil { renewCalls == 2 && !store.claudeTokenRenewing }
    #expect(store.claudeTokenRenewError != nil)

    nextOutcome = .succeeded
    nextRead = .available(harness.limits)
    store.renewClaudeTokenManually()
    await waitUntil { renewCalls == 3 && !store.claudeTokenRenewing }
    #expect(store.claudeTokenRenewError == nil)
    #expect(!store.claudeTokenExpired)
}
