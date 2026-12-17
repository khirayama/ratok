import Foundation
import Observation
import UsageCore

enum OpenCodeGoStatus {
    case idle, available, unauthorized, failed
}

/// The app's state: settings, the figures on screen, and the refresh that keeps them current.
/// Everything it reads from outside comes through `UsageDependencies`; text for the menu bar comes
/// from `MenuBarFormatter`.
@Observable
final class UsageStore {
    @ObservationIgnored private let dependencies: UsageDependencies
    private var defaults: UserDefaults { dependencies.defaults }

    var language: AppLanguage {
        didSet { defaults.set(language.rawValue, forKey: "appLanguage") }
    }
    var providerSettings: [Provider: ProviderSettings] {
        didSet {
            for provider in Provider.allCases where oldValue[provider] != providerSettings[provider] {
                settings(for: provider).save(for: provider, defaults: defaults)
            }
            // A newly shown provider may have been skipped, and its account is polled again.
            let sources = Provider.logSources.map { needsLogScan($0, in: oldValue) }
            let newSources = Provider.logSources.map { needsLogScan($0, in: providerSettings) }
            let visibilityChanged = Provider.allCases.contains {
                oldValue[$0]?.visible != providerSettings[$0]?.visible
            }
            if visibilityChanged || sources != newSources
                || (showsMenuBarUsage && !showsMenuBarUsage(oldValue)) {
                // Invalidate a scan already in flight so it restarts with the new sources instead
                // of applying figures for providers that were hidden when it began.
                scanGeneration += 1
                Task { await refresh() }
            }
        }
    }
    var menuBarPercentageMode: MenuBarPercentageMode {
        didSet { defaults.set(menuBarPercentageMode.rawValue, forKey: "menuBarPercentageMode") }
    }
    var showsMenuBarPercentSign: Bool {
        didSet { defaults.set(showsMenuBarPercentSign, forKey: "showsMenuBarPercentSign") }
    }
    var includeCacheInMenuBarTokens: Bool {
        didSet { defaults.set(includeCacheInMenuBarTokens, forKey: "includeCacheInMenuBarTokens") }
    }
    var menuBarPeriod: UsagePeriod {
        didSet {
            defaults.set(menuBarPeriod.rawValue, forKey: "menuBarPeriod")
            guard oldValue != menuBarPeriod else { return }
            // The new period has not been counted yet; limits stay on screen through `snapshots`,
            // while cost and token figures show as unavailable rather than as zero.
            menuBarSnapshots = [:]
            localMenuBarSnapshots = [:]
            if showsMenuBarUsage {
                Task { await refresh() }
            }
        }
    }
    var period: UsagePeriod {
        didSet {
            guard oldValue != period else { return }
            defaults.set(period.rawValue, forKey: "period")
            // Keep the menu bar's figures while the dashboard switches to another period.
            if oldValue == menuBarPeriod { menuBarSnapshots = snapshots }
            // Limits do not depend on the period, so they stay on screen while the new period is counted.
            scanGeneration += 1
            snapshots = snapshots.mapValues { $0.keepingLimits() }
            liveScans = [:]
            awaitingProviders = Set(Provider.allCases)
            countingUsage = false
        }
    }
    var grouping: UsageGrouping {
        didSet { defaults.set(grouping.rawValue, forKey: "usageGrouping") }
    }
    var snapshots: [Provider: UsageSnapshot] = [:]
    /// Providers with no figures on screen yet for the selected period.
    private(set) var awaitingProviders: Set<Provider> = []
    /// True while a slow scan is still refining the figures on screen.
    private(set) var countingUsage = false
    /// Usage for the menu bar period, scanned only when it differs from the dashboard period.
    var menuBarSnapshots: [Provider: UsageSnapshot] = [:]
    var openCodeGoKeySource: OpenCodeGoKeySource?
    /// True until the background credential lookup finishes, so the UI does not show "not set"
    /// for a key that exists in the Keychain.
    private(set) var openCodeGoCheckingCredential = true
    var openCodeGoStatus: OpenCodeGoStatus = .idle
    var openCodeGoRefreshing = false
    var codexResetCredits: ResetCreditSnapshot?
    var claudeTokenExpired = false
    var autoRenewClaudeToken: Bool {
        didSet {
            defaults.set(autoRenewClaudeToken, forKey: "autoRenewClaudeToken")
            if autoRenewClaudeToken && !oldValue && showsClaudeTokenExpiredNotice {
                renewClaudeTokenIfNeeded(manual: false)
            }
        }
    }
    var claudeTokenRenewing = false
    var claudeTokenRenewError: String?
    @ObservationIgnored private var claudeTokenRenewAttemptedAt: Date?
    var remoteHosts: [RemoteHost] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(remoteHosts) {
                defaults.set(data, forKey: "remoteHosts")
            }
        }
    }
    var remoteStatuses: [UUID: RemoteSyncStatus] = [:]
    @ObservationIgnored private var localSnapshots: [Provider: UsageSnapshot] = [:]
    @ObservationIgnored private var localMenuBarSnapshots: [Provider: UsageSnapshot] = [:]
    @ObservationIgnored private var localCodexResetCredits: ResetCreditSnapshot?
    @ObservationIgnored private var remoteSnapshotsByPeriod: [UsagePeriod: [UUID: RemoteSyncSnapshot]] = [:]
    @ObservationIgnored private var remoteLimitsByHost: [UUID: [Provider: LimitSnapshot]] = [:]
    @ObservationIgnored private var remoteCodexResetCreditsByHost: [UUID: ResetCreditSnapshot] = [:]
    @ObservationIgnored private var remoteRequestedAt: [UUID: [UsagePeriod: Date]] = [:]
    @ObservationIgnored private var remoteInFlight: Set<String> = []
    @ObservationIgnored private var codexAccountLimits: LimitSnapshot?
    @ObservationIgnored private var claudeAccountLimits: LimitSnapshot?
    @ObservationIgnored private var claudeAccountRequestedAt: Date?
    @ObservationIgnored private var antigravityAccountLimits: LimitSnapshot?
    @ObservationIgnored private var antigravityAccountRequestedAt: Date?
    @ObservationIgnored private var openCodeGoKey: String?
    @ObservationIgnored private var openCodeGoLastSnapshot: UsageSnapshot?
    @ObservationIgnored private var openCodeGoRequestedAt: Date?
    @ObservationIgnored private var openCodeGoNextFetch: Date?
    @ObservationIgnored private var openCodeGoGeneration = 0
    /// Bumped when the user saves or removes a key, so a slow startup detection cannot overwrite it.
    @ObservationIgnored private var credentialGeneration = 0
    var refreshing = false
    var updatedAt: Date?
    var bridgeInstalled: Bool
    var error: String?
    var cliStatus: CLIInstallStatus
    var cliError: String?
    /// Figures streamed so far, keyed by the log source they came from.
    @ObservationIgnored private var liveScans: [Provider: [Provider: UsageSnapshot]] = [:]
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var resetCreditsRequestedAt: Date?
    @ObservationIgnored private var resetCreditsNextFetch: Date?
    /// A refresh requested while another one was running; it runs once that pass finishes.
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var manualRefreshQueued = false

    func settings(for provider: Provider) -> ProviderSettings {
        providerSettings[provider] ?? ProviderSettings()
    }

    func updateSettings(for provider: Provider, _ change: (inout ProviderSettings) -> Void) {
        var settings = settings(for: provider)
        change(&settings)
        providerSettings[provider] = settings
    }

    func isVisible(_ provider: Provider) -> Bool { settings(for: provider).visible }

    func showsMenuBarName(for provider: Provider) -> Bool { settings(for: provider).showsName }

    /// Providers shown in the dashboard and menu bar, in menu bar order.
    var visibleProviders: [Provider] {
        Provider.menuBarOrder.filter(isVisible)
    }

    /// OpenCode Go has no useful menu bar entry until a key has been found or saved.
    var menuBarProviders: [Provider] {
        visibleProviders.filter { $0 != .openCodeGo || openCodeGoKeySource != nil }
    }

    var openCodeGoKeyConfigured: Bool { openCodeGoKeySource != nil }
    var openCodeGoUsesSavedKey: Bool { openCodeGoKeySource == .keychain }
    var enabledRemoteHosts: [RemoteHost] { remoteHosts.filter(\.enabled) }

    /// Shows the expired-token notice only when Claude has no fresh limits from status line or SSH remote.
    var showsClaudeTokenExpiredNotice: Bool {
        guard claudeTokenExpired else { return false }
        let now = dependencies.now()
        guard let limits = snapshots[.claude]?.limits, !limits.windows.isEmpty else { return true }
        if limits.windows.allSatisfy({ $0.expired(at: now) }) { return true }
        return now.timeIntervalSince(limits.observedAt) > 600
    }

    /// Limits come from the OpenCode Go account API; token counts come from local logs.
    private func applyOpenCodeGoLimits(to snapshots: inout [Provider: UsageSnapshot]) {
        snapshots.applyOpenCodeGo(openCodeGoLastSnapshot)
    }

    var showsMenuBarUsage: Bool { showsMenuBarUsage(providerSettings) }

    private func showsMenuBarUsage(_ settings: [Provider: ProviderSettings]) -> Bool {
        Provider.allCases.contains { provider in
            guard let settings = settings[provider], settings.visible, settings.showsUsage else { return false }
            return provider != .openCodeGo || openCodeGoKeySource != nil
        }
    }

    /// The period that needs a scan of its own; nil when the dashboard's scan already covers it.
    private var menuBarScanPeriod: UsagePeriod? {
        showsMenuBarUsage && menuBarPeriod != period ? menuBarPeriod : nil
    }

    func menuBarUsage(for provider: Provider) -> UsageSnapshot? {
        guard menuBarPeriod == period else { return menuBarSnapshots[provider] }
        // The figures on screen belong to the previous period until the new one has been counted.
        return awaitingProviders.contains(provider) ? nil : snapshots[provider]
    }

    /// The menu bar's text for the settings and figures on screen now.
    var menuBarFormatter: MenuBarFormatter {
        var usage: [Provider: UsageSnapshot] = [:]
        for provider in Provider.allCases { usage[provider] = menuBarUsage(for: provider) }
        return MenuBarFormatter(language: language, percentageMode: menuBarPercentageMode,
                                showsPercentSign: showsMenuBarPercentSign, includesCache: includeCacheInMenuBarTokens,
                                period: menuBarPeriod, now: dependencies.now(), settings: providerSettings,
                                limits: snapshots.compactMapValues(\.limits), usage: usage)
    }

    func menuBarValues(for provider: Provider) -> [String] { menuBarFormatter.values(for: provider) }

    func menuHelp(for provider: Provider) -> String { menuBarFormatter.help(for: provider) }

    init(dependencies: UsageDependencies = .live) {
        self.dependencies = dependencies
        let defaults = dependencies.defaults
        let savedLanguage = defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:))
        let initialLanguage = savedLanguage
            ?? AppLanguage.initial(defaults: defaults, system: dependencies.systemLanguage())
        // Decided once and saved, so a later change of the macOS language does not switch the app.
        if savedLanguage == nil { defaults.set(initialLanguage.rawValue, forKey: "appLanguage") }
        language = initialLanguage
        providerSettings = Dictionary(uniqueKeysWithValues: Provider.allCases.map {
            ($0, ProviderSettings.load(for: $0, defaults: defaults))
        })
        menuBarPercentageMode = defaults.string(forKey: "menuBarPercentageMode")
            .flatMap(MenuBarPercentageMode.init(rawValue:)) ?? .remaining
        showsMenuBarPercentSign = defaults.object(forKey: "showsMenuBarPercentSign") as? Bool ?? true
        includeCacheInMenuBarTokens = defaults.bool(forKey: "includeCacheInMenuBarTokens")
        autoRenewClaudeToken = defaults.bool(forKey: "autoRenewClaudeToken")
        menuBarPeriod = defaults.string(forKey: "menuBarPeriod").flatMap(UsagePeriod.init(rawValue:)) ?? .today
        period = defaults.string(forKey: "period").flatMap(UsagePeriod.init(rawValue:)) ?? .today
        grouping = defaults.string(forKey: "usageGrouping").flatMap(UsageGrouping.init(rawValue:)) ?? .model
        bridgeInstalled = dependencies.bridgeInstalled()
        cliStatus = dependencies.cliStatus()
        if let data = defaults.data(forKey: "remoteHosts"),
           let decoded = try? JSONDecoder().decode([RemoteHost].self, from: data) {
            remoteHosts = decoded
        }

        // Detection reads the Keychain through a helper process, which can take a moment or show
        // an access prompt. Doing it in the background lets the menu bar appear immediately.
        let generation = credentialGeneration
        // A key detected after launch can turn menu-bar usage on when OpenCode Go was the only
        // shown provider. Otherwise the launch scan already covered the menu bar's period.
        let menuBarUsageBeforeCredential = showsMenuBarUsage
        Task { [weak self] in
            // `security` can wait on a locked keychain or an access prompt. Stop showing the
            // checking state after a while so the card offers the set-key action instead.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.openCodeGoCheckingCredential = false
            }
            guard let detect = self?.dependencies.detectOpenCodeGoCredential else { return }
            let credential = await detect()
            guard let self, generation == self.credentialGeneration else { return }
            self.openCodeGoKey = credential?.key
            self.openCodeGoKeySource = credential?.source
            self.openCodeGoCheckingCredential = false
            if credential != nil {
                self.refreshOpenCodeGo(force: true)
                // Only a scan skipped because OpenCode Go had no key yet needs repeating. Its
                // token figures come from the logs; the limits are merged by the fetch above.
                if !menuBarUsageBeforeCredential, self.menuBarScanPeriod != nil { await self.refresh() }
            }
        }
        if bridgeInstalled { dependencies.refreshBridgeHelper() }
        if dependencies.polls {
            refreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }

    /// Whether a log tree has to be read: its own provider is visible, or OpenCode Go is for
    /// Claude and Codex, because OpenCode Go's token figures are counted from both of those logs.
    private func needsLogScan(_ source: Provider, in settings: [Provider: ProviderSettings]) -> Bool {
        switch source {
        case .claude, .codex:
            settings[source]?.visible == true || settings[.openCodeGo]?.visible == true
        case .antigravity:
            settings[.antigravity]?.visible == true
        case .openCodeGo:
            false
        }
    }

    private func needsLogScan(_ source: Provider) -> Bool {
        needsLogScan(source, in: providerSettings)
    }

    func refresh(manual: Bool = false) async {
        guard !refreshing else {
            // A request made while a scan runs is honored as soon as that pass finishes, so a
            // manual click is never silently dropped.
            refreshQueued = true
            manualRefreshQueued = manualRefreshQueued || manual
            return
        }
        refreshing = true
        defer { refreshing = false }
        var force = manual
        while true {
            // Hidden providers need neither a network call nor a CLI/app-server launch.
            if isVisible(.codex) { refreshCodexAccount(force: force) }
            if isVisible(.claude) { refreshClaudeAccount(force: force) }
            if isVisible(.openCodeGo) { refreshOpenCodeGo(force: force) }
            if isVisible(.antigravity) { refreshAntigravityAccount(force: force) }
            refreshRemotes(force: force)
            let selectedPeriod = period
            let selectedMenuBarPeriod = menuBarScanPeriod
            let now = dependencies.now()
            let generation = scanGeneration
            // Stream figures while counting only when the screen has nothing for this period yet.
            let streaming = !awaitingProviders.isEmpty || snapshots.isEmpty
            if streaming {
                liveScans = [:]
                countingUsage = true
            }
            let usage = await scanUsage(start: selectedPeriod.start(now: now), now: now, generation: generation,
                                        period: selectedPeriod, streaming: streaming)
            countingUsage = false
            var menuUsage: [Provider: UsageSnapshot] = [:]
            if let selectedMenuBarPeriod {
                menuUsage = await scanUsage(start: selectedMenuBarPeriod.start(now: now), now: now, generation: generation,
                                            period: selectedPeriod, streaming: false)
            }
            // A period selection or provider visibility can change while disk reads are in progress.
            if selectedPeriod != period || selectedMenuBarPeriod != menuBarScanPeriod || generation != scanGeneration {
                force = force || manualRefreshQueued
                refreshQueued = false
                manualRefreshQueued = false
                continue
            }
            localSnapshots = usage
            localMenuBarSnapshots = menuUsage
            awaitingProviders = []
            liveScans = [:]
            rebuildDisplayedSnapshots()
            updatedAt = dependencies.now()
            bridgeInstalled = dependencies.bridgeInstalled()
            cliStatus = dependencies.cliStatus()
            guard refreshQueued else { return }
            refreshQueued = false
            force = manualRefreshQueued
            manualRefreshQueued = false
        }
    }

    private func scanUsage(start: Date, now: Date, generation: Int, period selectedPeriod: UsagePeriod,
                           streaming: Bool) async -> [Provider: UsageSnapshot] {
        // Both log trees are read at once, so the wait is the slower of the two rather than their sum.
        func progress(for root: Provider) -> (@Sendable ([Provider: UsageSnapshot]) async -> Void)? {
            guard streaming else { return nil }
            return { snapshots in
                await self.applyPartial(snapshots, from: root, generation: generation, period: selectedPeriod)
            }
        }
        async let claude = scanLogSource(.claude, start: start, now: now, progress: progress(for: .claude))
        async let codex = scanLogSource(.codex, start: start, now: now, progress: progress(for: .codex))
        async let antigravity = scanLogSource(.antigravity, start: start, now: now, progress: progress(for: .antigravity))
        let (claudeSnapshots, codexSnapshots, antigravitySnapshots) = await (claude, codex, antigravity)
        var merged: [Provider: UsageSnapshot] = [:]
        for snapshots in [claudeSnapshots, codexSnapshots, antigravitySnapshots] {
            for (endpoint, snapshot) in snapshots {
                merged[endpoint] = merged[endpoint]?.merging(snapshot) ?? snapshot
            }
        }
        return merged
    }

    /// Reads one log tree when a visible provider needs it. Hiding Claude or ChatGPT skips its
    /// logs, but OpenCode Go keeps both trees in use because its token figures come from each.
    private func scanLogSource(_ source: Provider, start: Date, now: Date,
                               progress: (@Sendable ([Provider: UsageSnapshot]) async -> Void)?) async -> [Provider: UsageSnapshot] {
        guard needsLogScan(source) else { return [:] }
        return await dependencies.scanLogs(source, start, now, progress)
    }

    /// Shows the figures one log source has counted so far, while the other one is still being read.
    private func applyPartial(_ snapshots: [Provider: UsageSnapshot], from root: Provider,
                              generation: Int, period selectedPeriod: UsagePeriod) {
        guard generation == scanGeneration, selectedPeriod == period else { return }
        liveScans[root] = snapshots
        // Start from the limits already on screen so providers that have not reported yet keep theirs.
        var merged = self.snapshots.mapValues { $0.keepingLimits() }
        for scans in liveScans.values {
            for (endpoint, snapshot) in scans {
                merged[endpoint] = merged[endpoint]?.merging(snapshot) ?? snapshot
            }
        }
        applyKnownLimits(to: &merged)
        self.snapshots = merged
        awaitingProviders.subtract(snapshots.keys)
    }

    /// Account and remote limits come from outside the log scan, so they are kept on figures as they stream in.
    private func applyKnownLimits(to snapshots: inout [Provider: UsageSnapshot]) {
        applyOpenCodeGoLimits(to: &snapshots)
        for host in enabledRemoteHosts {
            for (provider, limits) in remoteLimitsByHost[host.id] ?? [:] {
                snapshots.mergeLimits(limits, for: provider)
            }
        }
        snapshots.mergeLimits(codexAccountLimits, for: .codex)
        snapshots.mergeLimits(claudeAccountLimits, for: .claude)
        snapshots.mergeLimits(antigravityAccountLimits, for: .antigravity)
    }

    /// Rollouts record only the pool a session used, so pools such as Luna Reserve come from the app
    /// server; the status line only reports while Claude Code responds, so resets in between come
    /// from the account; Antigravity limits come from `agy usage`. All are merged onto the figures
    /// the log scan produced.
    private func mergeAccountLimits() {
        snapshots.mergeLimits(codexAccountLimits, for: .codex)
        snapshots.mergeLimits(claudeAccountLimits, for: .claude)
        snapshots.mergeLimits(antigravityAccountLimits, for: .antigravity)
    }

    private func rebuildDisplayedSnapshots() {
        let now = dependencies.now()
        snapshots = combinedSnapshots(base: localSnapshots, period: period, now: now)
        if menuBarScanPeriod != nil {
            menuBarSnapshots = combinedSnapshots(base: localMenuBarSnapshots, period: menuBarPeriod, now: now)
        } else {
            menuBarSnapshots = [:]
        }
        var newestCredits = localCodexResetCredits
        for host in enabledRemoteHosts {
            guard let remoteCredits = remoteCodexResetCreditsByHost[host.id] else { continue }
            if newestCredits == nil || remoteCredits.observedAt > newestCredits!.observedAt {
                newestCredits = remoteCredits
            }
        }
        codexResetCredits = newestCredits
    }

    private func combinedSnapshots(base: [Provider: UsageSnapshot], period: UsagePeriod, now: Date) -> [Provider: UsageSnapshot] {
        var result = base
        let periodStart = period.start(now: now)
        for host in enabledRemoteHosts {
            guard let remote = remoteSnapshotsByPeriod[period]?[host.id],
                  remote.fetchedAt >= periodStart else { continue }
            for (provider, remoteSnapshot) in remote.snapshots {
                if let existing = result[provider] {
                    var merged = existing.merging(remoteSnapshot)
                    if merged.files > 0 || merged.tokens.total > 0 {
                        merged.issues.removeAll {
                            if case .noUsageLogs = $0 { return true }
                            return false
                        }
                    }
                    result[provider] = merged
                } else {
                    result[provider] = remoteSnapshot
                }
            }
        }
        applyKnownLimits(to: &result)
        return result
    }

    private func refreshClaudeAccount(force: Bool) {
        // Read every 5 minutes like Codex; a failed read keeps the last known value until the next one.
        let now = dependencies.now()
        if let last = claudeAccountRequestedAt, now.timeIntervalSince(last) < (force ? 10 : 300) { return }
        claudeAccountRequestedAt = now
        Task {
            switch await dependencies.readClaudeAccount() {
            case .available(let limits):
                claudeTokenExpired = false
                claudeTokenRenewError = nil
                claudeAccountLimits = limits
                mergeAccountLimits()
            case .tokenExpired:
                claudeTokenExpired = true
                if autoRenewClaudeToken && showsClaudeTokenExpiredNotice {
                    renewClaudeTokenIfNeeded(manual: false)
                }
            case .unavailable:
                break
            }
        }
    }

    func renewClaudeTokenManually() {
        renewClaudeTokenIfNeeded(manual: true)
    }

    private func renewClaudeTokenIfNeeded(manual: Bool) {
        guard !claudeTokenRenewing else { return }
        let now = dependencies.now()
        if !manual {
            guard showsClaudeTokenExpiredNotice else { return }
            if let last = claudeTokenRenewAttemptedAt, now.timeIntervalSince(last) < 1800 { return }
        }
        claudeTokenRenewAttemptedAt = now
        claudeTokenRenewing = true
        claudeTokenRenewError = nil
        Task {
            let outcome = await dependencies.renewClaudeToken()
            if outcome == .succeeded {
                switch await dependencies.readClaudeAccount() {
                case .available(let limits):
                    claudeTokenExpired = false
                    claudeTokenRenewError = nil
                    claudeAccountLimits = limits
                    rebuildDisplayedSnapshots()
                case .tokenExpired, .unavailable:
                    if manual {
                        claudeTokenRenewError = localized(
                            "Claude CLIを実行しましたがトークンを更新できませんでした。ターミナルで claude auth login を試してください。",
                            "Ran Claude CLI, but the token is still expired. Try running claude auth login in Terminal.",
                            language: language
                        )
                    }
                }
            } else if manual {
                switch outcome {
                case .notInstalled:
                    claudeTokenRenewError = localized("claude コマンドが見つかりません。", "The claude command was not found.", language: language)
                case .timedOut:
                    claudeTokenRenewError = localized("Claude CLIの実行がタイムアウトしました。", "Claude CLI timed out.", language: language)
                case .failed:
                    claudeTokenRenewError = localized("Claude CLIでのトークン更新に失敗しました。", "Could not renew the token via Claude CLI.", language: language)
                case .succeeded:
                    break
                }
            }
            claudeTokenRenewing = false
        }
    }

    private func refreshAntigravityAccount(force: Bool) {
        // Read every 5 minutes; a failed read keeps the last known value until the next one.
        let now = dependencies.now()
        if let last = antigravityAccountRequestedAt, now.timeIntervalSince(last) < (force ? 10 : 300) { return }
        antigravityAccountRequestedAt = now
        Task {
            guard let limits = await dependencies.readAntigravityAccount() else { return }
            antigravityAccountLimits = limits
            mergeAccountLimits()
        }
    }

    private func refreshCodexAccount(force: Bool) {
        // The answer comes from the network: limits are read every 5 minutes, and banked resets, which
        // rarely change, on their own slower schedule when no limits are returned.
        let now = dependencies.now()
        if let last = resetCreditsRequestedAt, now.timeIntervalSince(last) < 10 { return }
        if !force, let next = resetCreditsNextFetch, now < next { return }
        resetCreditsRequestedAt = now
        // Until the answer arrives, don't start a second read on the next 30-second tick.
        resetCreditsNextFetch = now.addingTimeInterval(300)
        Task {
            let read = await dependencies.readCodexAccount()
            let finished = dependencies.now()
            switch read.resetCredits {
            case .available(let credits):
                localCodexResetCredits = credits
                rebuildDisplayedSnapshots()
                resetCreditsNextFetch = credits.nextFetch(after: finished)
            case .unavailable:
                localCodexResetCredits = nil
                rebuildDisplayedSnapshots()
                resetCreditsNextFetch = finished.addingTimeInterval(3600)
            case .failed:
                // Offline, signed out, or Codex missing keeps the last known value; retry sooner.
                resetCreditsNextFetch = finished.addingTimeInterval(300)
            }
            if let limits = read.limits {
                codexAccountLimits = limits
                mergeAccountLimits()
                resetCreditsNextFetch = min(resetCreditsNextFetch ?? .distantFuture, finished.addingTimeInterval(300))
            }
        }
    }

    private func refreshOpenCodeGo(force: Bool) {
        guard let key = openCodeGoKey else { return }
        let now = dependencies.now()
        if let last = openCodeGoRequestedAt, now.timeIntervalSince(last) < (force ? 10 : 300) { return }
        if !force, let next = openCodeGoNextFetch, now < next { return }
        openCodeGoRequestedAt = now
        // Until the answer arrives, don't start a second read on the next 30-second tick.
        openCodeGoNextFetch = now.addingTimeInterval(300)
        openCodeGoRefreshing = true
        let generation = openCodeGoGeneration
        Task {
            let read = await dependencies.readOpenCodeGo(key)
            let finished = dependencies.now()
            guard generation == openCodeGoGeneration else { return }
            openCodeGoRefreshing = false
            switch read {
            case .available(let limits):
                openCodeGoStatus = .available
                var snapshot = UsageSnapshot()
                snapshot.endpoint = .openCodeGo
                snapshot.limits = limits
                openCodeGoLastSnapshot = snapshot
                openCodeGoNextFetch = finished.addingTimeInterval(300)
            case .unauthorized:
                openCodeGoStatus = .unauthorized
                openCodeGoLastSnapshot = openCodeGoSnapshot(issue: .openCodeGoInvalidKey)
            case .failed:
                openCodeGoStatus = .failed
                openCodeGoLastSnapshot = openCodeGoSnapshot(issue: .openCodeGoUnavailable)
            }
            openCodeGoNextFetch = min(openCodeGoNextFetch ?? .distantFuture, finished.addingTimeInterval(300))
            if openCodeGoLastSnapshot != nil {
                // The API only knows limits; keep the token figures and warnings the local logs
                // already counted, and leave the menu bar's separate period untouched when the
                // dashboard's scan has not produced an OpenCode Go entry for it.
                applyOpenCodeGoLimits(to: &snapshots)
                if menuBarSnapshots[.openCodeGo] != nil {
                    applyOpenCodeGoLimits(to: &menuBarSnapshots)
                }
            }
        }
    }

    private func openCodeGoSnapshot(issue: UsageIssue) -> UsageSnapshot {
        var snapshot = openCodeGoLastSnapshot ?? UsageSnapshot()
        snapshot.endpoint = .openCodeGo
        snapshot.issues = [issue]
        return snapshot
    }

    func saveOpenCodeGoKey(_ key: String) throws {
        try dependencies.saveOpenCodeGoKey(key)
        resetOpenCodeGo(OpenCodeGoCredential(key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                             source: .keychain))
        error = nil
        refreshOpenCodeGo(force: true)
    }

    func removeOpenCodeGoKey() {
        dependencies.removeOpenCodeGoKey()
        // The remaining sources (environment, settings files) are looked up off the main actor
        // too: the same Keychain helper that can block at launch runs during the lookup.
        resetOpenCodeGo(nil)
        let generation = credentialGeneration
        let detect = dependencies.detectOpenCodeGoCredential
        Task { [weak self] in
            let credential = await detect()
            guard let self, generation == self.credentialGeneration else { return }
            self.openCodeGoKey = credential?.key
            self.openCodeGoKeySource = credential?.source
            self.openCodeGoCheckingCredential = false
            if credential != nil { self.refreshOpenCodeGo(force: true) }
        }
    }

    /// Switches to a credential and clears the last answer, so the card does not show the old key's
    /// figures while the new key is checked.
    private func resetOpenCodeGo(_ credential: OpenCodeGoCredential?) {
        credentialGeneration += 1
        openCodeGoCheckingCredential = false
        openCodeGoKey = credential?.key
        openCodeGoKeySource = credential?.source
        openCodeGoLastSnapshot = nil
        openCodeGoStatus = .idle
        var go = snapshots[.openCodeGo] ?? UsageSnapshot()
        go.endpoint = .openCodeGo
        go.limits = nil
        go.issues = []
        snapshots[.openCodeGo] = go
        if var menuGo = menuBarSnapshots[.openCodeGo] {
            menuGo.endpoint = .openCodeGo
            menuGo.limits = nil
            menuGo.issues = []
            menuBarSnapshots[.openCodeGo] = menuGo
        }
        openCodeGoRequestedAt = nil
        openCodeGoNextFetch = nil
        openCodeGoGeneration += 1
        openCodeGoRefreshing = false
    }

    func toggleBridge() {
        do {
            if dependencies.bridgeInstalled() { try dependencies.disconnectBridge() }
            else { try dependencies.connectBridge() }
            bridgeInstalled = dependencies.bridgeInstalled()
            error = nil
            Task { await refresh() }
        } catch {
            self.error = localized("Claude連携を変更できませんでした: \(bridgeErrorText(error))",
                                   "Could not change Claude integration: \(bridgeErrorText(error))", language: language)
        }
    }

    private func bridgeErrorText(_ error: any Error) -> String {
        switch error as? BridgeInstallerError {
        case .settingsLinkUnusable(let path):
            localized("\(path) はシンボリックリンクですが、リンク先が自分の所有する通常ファイルではないため変更しませんでした。",
                      "\(path) is a symbolic link whose target is not a regular file you own, so it was left unchanged.",
                      language: language)
        case .unsafeSupportDirectory(let path):
            localized("\(path) は他のユーザーや同期サービスが書き換えられる場所にあるため使えません。",
                      "\(path) could be changed by other users or a sync service, so it is not used.", language: language)
        case nil:
            error.localizedDescription
        }
    }

    func refreshCLIStatus() {
        cliStatus = dependencies.cliStatus()
    }

    func installCLI() {
        do {
            try dependencies.installCLI()
            cliStatus = dependencies.cliStatus()
            cliError = nil
        } catch {
            cliStatus = dependencies.cliStatus()
            cliError = localized("CLIをインストールできませんでした: \(cliErrorText(error))",
                                 "Could not install CLI: \(cliErrorText(error))", language: language)
        }
    }

    func uninstallCLI() {
        do {
            try dependencies.uninstallCLI()
            cliStatus = dependencies.cliStatus()
            cliError = nil
        } catch {
            cliStatus = dependencies.cliStatus()
            cliError = localized("CLIを削除できませんでした: \(cliErrorText(error))",
                                 "Could not remove CLI: \(cliErrorText(error))", language: language)
        }
    }

    // MARK: - Remote SSH Sync

    @discardableResult
    func addRemoteHost(host rawHost: String, commandPath rawCommandPath: String = "") -> String? {
        guard let validHost = RemoteHost.validatedHost(rawHost) else {
            return localized("有効なSSHホスト名を入力してください（空白や先頭の - は使えません）。",
                             "Enter a valid SSH host (no spaces or leading -).", language: language)
        }
        guard let validPath = RemoteHost.validatedCommandPath(rawCommandPath) else {
            return localized("コマンドパスに制御文字は使えません。",
                             "Command path cannot contain control characters.", language: language)
        }
        if remoteHosts.contains(where: { $0.host.caseInsensitiveCompare(validHost) == .orderedSame }) {
            return localized("\(validHost) はすでに登録されています。",
                             "\(validHost) is already registered.", language: language)
        }
        let entry = RemoteHost(host: validHost, commandPath: validPath, enabled: true)
        remoteHosts.append(entry)
        remoteStatuses[entry.id] = .idle
        refreshRemotes(force: true)
        return nil
    }

    func setRemoteHostEnabled(_ id: UUID, enabled: Bool) {
        guard let index = remoteHosts.firstIndex(where: { $0.id == id }) else { return }
        remoteHosts[index].enabled = enabled
        if !enabled {
            pruneRemoteCache(for: id)
            remoteStatuses[id] = .idle
            rebuildDisplayedSnapshots()
        } else {
            refreshRemotes(force: true)
        }
    }

    func removeRemoteHost(_ id: UUID) {
        remoteHosts.removeAll { $0.id == id }
        remoteStatuses.removeValue(forKey: id)
        pruneRemoteCache(for: id)
        rebuildDisplayedSnapshots()
    }

    func syncRemotesNow() {
        refreshRemotes(force: true)
    }

    private func pruneRemoteCache(for id: UUID) {
        for periodKey in remoteSnapshotsByPeriod.keys {
            remoteSnapshotsByPeriod[periodKey]?.removeValue(forKey: id)
        }
        remoteLimitsByHost.removeValue(forKey: id)
        remoteCodexResetCreditsByHost.removeValue(forKey: id)
        remoteRequestedAt.removeValue(forKey: id)
    }

    private func refreshRemotes(force: Bool) {
        let hosts = enabledRemoteHosts
        let providers = visibleProviders
        guard !hosts.isEmpty, !providers.isEmpty else { return }
        var targetPeriods = [period]
        if let menuBarPeriod = menuBarScanPeriod { targetPeriods.append(menuBarPeriod) }
        let now = dependencies.now()

        for host in hosts {
            for targetPeriod in targetPeriods {
                let flightKey = "\(host.id.uuidString):\(targetPeriod.rawValue)"
                if remoteInFlight.contains(flightKey) { continue }
                if let last = remoteRequestedAt[host.id]?[targetPeriod],
                   now.timeIntervalSince(last) < (force ? 5 : 60) {
                    continue
                }
                remoteRequestedAt[host.id, default: [:]][targetPeriod] = now
                remoteInFlight.insert(flightKey)
                if force || remoteStatuses[host.id] == nil || remoteStatuses[host.id] == .idle {
                    remoteStatuses[host.id] = .syncing
                } else if case .failed = remoteStatuses[host.id] {
                    remoteStatuses[host.id] = .syncing
                }
                Task {
                    let result = await dependencies.fetchRemote(host, targetPeriod, providers)
                    remoteInFlight.remove(flightKey)
                    guard remoteHosts.contains(where: { $0.id == host.id && $0.enabled }) else { return }
                    switch result {
                    case .success(let remote):
                        remoteSnapshotsByPeriod[targetPeriod, default: [:]][host.id] = remote
                        var limitsMap = remoteLimitsByHost[host.id] ?? [:]
                        for (provider, snapshot) in remote.snapshots {
                            if let limits = snapshot.limits {
                                limitsMap[provider] = limitsMap[provider]?.merging(limits) ?? limits
                            }
                        }
                        remoteLimitsByHost[host.id] = limitsMap
                        if let credits = remote.codexResetCredits {
                            remoteCodexResetCreditsByHost[host.id] = credits
                        }
                        remoteStatuses[host.id] = .connected(remote.fetchedAt)
                        rebuildDisplayedSnapshots()
                    case .failure(let reason):
                        remoteStatuses[host.id] = .failed(reason)
                    }
                }
            }
        }
    }

    private func cliErrorText(_ error: any Error) -> String {
        switch error as? CLIInstallerError {
        case .missingExecutable(let path):
            localized("RatokCLI が見つかりません（\(path)）。",
                      "RatokCLI was not found at \(path).", language: language)
        case .existingFileConflict(let path):
            localized("\(path) に別のファイルまたはリンクが存在するため変更しませんでした。",
                      "\(path) already exists as another file or link, so it was left unchanged.", language: language)
        case nil:
            error.localizedDescription
        }
    }
}
