import Foundation
@testable import Ratok
import UsageCore

/// A scripted log scan: answers per period start and log tree, and can hold scans open so a test
/// can change the store while they run.
@MainActor
final class FakeLogs {
    struct Call: Equatable { var source: Provider; var start: Date }
    var answers: [Date: [Provider: [Provider: UsageSnapshot]]] = [:]
    /// Figures sent through `progress` before a held scan waits.
    var partial: [Provider: [Provider: UsageSnapshot]] = [:]
    var holds = false
    private(set) var calls: [Call] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    var heldCount: Int { held.count }

    func scan(_ source: Provider, _ start: Date, _ now: Date,
              _ progress: (@Sendable ([Provider: UsageSnapshot]) async -> Void)?) async -> [Provider: UsageSnapshot] {
        calls.append(Call(source: source, start: start))
        if holds {
            if let figures = partial[source], let progress { await progress(figures) }
            await withCheckedContinuation { held.append($0) }
        }
        return answers[start]?[source] ?? [:]
    }

    func release() {
        let waiting = held
        held = []
        for continuation in waiting { continuation.resume() }
    }
}

@MainActor
func makeDependencies(logs: FakeLogs, now: Date,
                      claudeAccount: ClaudeAccountRead = .unavailable, codexAccount: LimitSnapshot? = nil,
                      antigravityAccount: LimitSnapshot? = nil,
                      renewClaudeToken: @escaping () async -> ClaudeTokenRenewalResult = { .failed },
                      fetchRemote: @escaping (_ host: RemoteHost, _ period: UsagePeriod, _ providers: [Provider]) async -> Result<RemoteSyncSnapshot, RemoteSyncFailure> = { _, _, _ in .failure(.connectionFailed) },
                      language: AppLanguage = .english) -> UsageDependencies {
    UsageDependencies(
        now: { now },
        scanLogs: { await logs.scan($0, $1, $2, $3) },
        readClaudeAccount: { claudeAccount },
        renewClaudeToken: renewClaudeToken,
        readCodexAccount: { CodexAccountRead(resetCredits: .unavailable, limits: codexAccount) },
        readAntigravityAccount: { antigravityAccount },
        readOpenCodeGo: { _ in .failed },
        fetchRemote: fetchRemote,
        detectOpenCodeGoCredential: { nil },
        saveOpenCodeGoKey: { _ in },
        removeOpenCodeGoKey: {},
        bridgeInstalled: { false },
        connectBridge: {},
        disconnectBridge: {},
        refreshBridgeHelper: {},
        cliStatus: { .notInstalled },
        installCLI: {},
        uninstallCLI: {},
        defaults: UserDefaults(suiteName: "ratok-tests-\(UUID())")!,
        systemLanguage: { language },
        polls: false)
}

func snapshot(_ endpoint: Provider, input: Int, limits: LimitSnapshot? = nil) -> UsageSnapshot {
    var snapshot = UsageSnapshot()
    snapshot.endpoint = endpoint
    snapshot.tokens = TokenUsage(input: input, output: 1)
    snapshot.usageByGroup = [UsageGroup(model: "model"): snapshot.tokens]
    snapshot.files = 1
    snapshot.limits = limits
    return snapshot
}

/// Lets queued main-actor work run until `condition` holds.
@MainActor
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<1_000 where !condition() { await Task.yield() }
}
