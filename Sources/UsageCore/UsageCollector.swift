import Foundation

/// Limits read from each account rather than from the logs. A failed read keeps the last known
/// value, so each source is applied as it answers.
public struct AccountLimits: Sendable {
    public var claude: LimitSnapshot?
    public var codex: LimitSnapshot?
    public var antigravity: LimitSnapshot?
    /// OpenCode Go's limits and any warning about its key; its token figures come from the logs.
    public var openCodeGo: UsageSnapshot?
    public var codexResetCredits: ResetCreditSnapshot?
    public init() {}

    public mutating func apply(_ read: AccountRead) {
        switch read {
        case .claude(let limits):
            if let limits { claude = limits }
        case .antigravity(let limits):
            if let limits { antigravity = limits }
        case .codex(let read):
            if let limits = read.limits { codex = limits }
            switch read.resetCredits {
            case .available(let credits): codexResetCredits = credits
            case .unavailable: codexResetCredits = nil
            case .failed: break
            }
        case .openCodeGo(let read):
            switch read {
            case .available(let limits):
                var snapshot = UsageSnapshot()
                snapshot.endpoint = .openCodeGo
                snapshot.limits = limits
                openCodeGo = snapshot
            case .unauthorized: openCodeGo = openCodeGoSnapshot(issue: .openCodeGoInvalidKey)
            case .failed: openCodeGo = openCodeGoSnapshot(issue: .openCodeGoUnavailable)
            }
        }
    }

    /// The last limits stay on screen with the warning, as the app does.
    private func openCodeGoSnapshot(issue: UsageIssue) -> UsageSnapshot {
        var snapshot = openCodeGo ?? UsageSnapshot()
        snapshot.endpoint = .openCodeGo
        snapshot.issues = [issue]
        return snapshot
    }
}

/// One answer from an account source.
public enum AccountRead: Sendable {
    case claude(LimitSnapshot?)
    case codex(CodexAccountRead)
    case antigravity(LimitSnapshot?)
    case openCodeGo(OpenCodeGoRead)
}

public extension Dictionary where Key == Provider, Value == UsageSnapshot {
    /// Adds account limits to a provider's figures; each window comes from whichever source read it last.
    mutating func mergeLimits(_ limits: LimitSnapshot?, for provider: Provider) {
        guard let limits, var snapshot = self[provider] else { return }
        snapshot.limits = snapshot.limits?.merging(limits) ?? limits
        self[provider] = snapshot
    }

    /// OpenCode Go's limits come only from its account API; its token figures and warnings from the logs stay.
    mutating func applyOpenCodeGo(_ account: UsageSnapshot?) {
        var go = self[.openCodeGo] ?? UsageSnapshot()
        go.endpoint = .openCodeGo
        if let account {
            go.limits = account.limits
            for issue in account.issues where !go.issues.contains(issue) {
                go.issues.append(issue)
            }
        }
        self[.openCodeGo] = go
    }

    /// Account limits merged onto the figures the log scan produced.
    mutating func apply(_ accounts: AccountLimits) {
        applyOpenCodeGo(accounts.openCodeGo)
        mergeLimits(accounts.codex, for: .codex)
        mergeLimits(accounts.claude, for: .claude)
        mergeLimits(accounts.antigravity, for: .antigravity)
    }
}

/// Reads usage for a set of providers outside the app: the log trees they need, and their accounts.
/// Keeping one collector across reads lets each scanner read only what changed since the last one.
public struct UsageCollector: Sendable {
    private let claudeScanner = UsageScanner(), codexScanner = UsageScanner(), antigravityScanner = UsageScanner()
    public init() {}

    /// The log trees a set of providers needs: OpenCode Go's token figures come from the Claude and Codex logs.
    public static func logSources(for providers: [Provider]) -> [Provider] {
        Provider.logSources.filter { source in
            switch source {
            case .claude, .codex: providers.contains(source) || providers.contains(.openCodeGo)
            case .antigravity: providers.contains(.antigravity)
            case .openCodeGo: false
            }
        }
    }

    /// Token figures per endpoint for the period, with the limits the logs carry. Every requested
    /// provider has an entry, so account limits can be merged onto it even without logs.
    public func scanLogs(period: UsagePeriod, providers: [Provider], now: Date = Date()) async -> [Provider: UsageSnapshot] {
        let start = period.start(now: now)
        let sources = Self.logSources(for: providers)
        let results = await withTaskGroup(of: [Provider: UsageSnapshot].self) { group in
            for source in sources {
                group.addTask { await scan(source, start: start, now: now) }
            }
            var all: [[Provider: UsageSnapshot]] = []
            for await result in group { all.append(result) }
            return all
        }
        var merged: [Provider: UsageSnapshot] = [:]
        for snapshots in results {
            for (endpoint, snapshot) in snapshots where providers.contains(endpoint) {
                merged[endpoint] = merged[endpoint]?.merging(snapshot) ?? snapshot
            }
        }
        for provider in providers where merged[provider] == nil {
            var snapshot = UsageSnapshot()
            snapshot.endpoint = provider
            merged[provider] = snapshot
        }
        return merged
    }

    private func scan(_ source: Provider, start: Date, now: Date) async -> [Provider: UsageSnapshot] {
        switch source {
        case .claude:
            await claudeScanner.scanByEndpoint(provider: .claude, root: UsagePaths.claude.appendingPathComponent("projects"),
                                               start: start, now: now, bridge: UsagePaths.claudeLimits)
        case .codex:
            await codexScanner.scanByEndpoint(provider: .codex, root: UsagePaths.codex.appendingPathComponent("sessions"),
                                              start: start, now: now)
        case .antigravity:
            await antigravityScanner.scanByEndpoint(provider: .antigravity,
                                                    root: UsagePaths.antigravity.appendingPathComponent("brain"),
                                                    start: start, now: now)
        case .openCodeGo:
            [:]
        }
    }

    /// Reads one provider's account; nil for OpenCode Go without a key. The app server, the agy CLI,
    /// and the Keychain helper block while they run, so they run off the caller's executor.
    public static func readAccount(_ provider: Provider, openCodeGoKey: String?) async -> AccountRead? {
        switch provider {
        case .claude:
            return .claude(await ClaudeAccount.readLimits())
        case .codex:
            return .codex(await Task.detached { CodexAppServer.readAccount() }.value)
        case .antigravity:
            return .antigravity(await Task.detached { AntigravityAccount.readLimits() }.value)
        case .openCodeGo:
            guard let openCodeGoKey else { return nil }
            return .openCodeGo(await OpenCodeGoAccount.readLimits(key: openCodeGoKey))
        }
    }

    /// Reads every provider's account at once and returns them applied over `current`.
    public static func readAccounts(_ providers: [Provider], openCodeGoKey: String?,
                                    into current: AccountLimits = AccountLimits()) async -> AccountLimits {
        await withTaskGroup(of: AccountRead?.self) { group in
            for provider in providers {
                group.addTask { await readAccount(provider, openCodeGoKey: openCodeGoKey) }
            }
            var limits = current
            for await read in group {
                if let read { limits.apply(read) }
            }
            return limits
        }
    }
}
