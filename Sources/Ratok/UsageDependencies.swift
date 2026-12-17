import Foundation
import UsageCore

/// Everything `UsageStore` reads or changes outside itself: the clock, the log scan, the account
/// endpoints, the Keychain, the status line connection and settings storage. The app uses `.live`;
/// tests replace each part, so period switches and streamed figures can be checked without the app.
struct UsageDependencies {
    var now: () -> Date
    /// Reads one log tree (`.claude` or `.codex`) for the period starting at `start`, split by endpoint.
    var scanLogs: (_ source: Provider, _ start: Date, _ now: Date,
                   _ progress: (@Sendable ([Provider: UsageSnapshot]) async -> Void)?) async -> [Provider: UsageSnapshot]
    var readClaudeAccount: () async -> ClaudeAccountRead
    var renewClaudeToken: () async -> ClaudeTokenRenewalResult
    var readCodexAccount: () async -> CodexAccountRead
    var readAntigravityAccount: () async -> LimitSnapshot?
    var readOpenCodeGo: (_ key: String) async -> OpenCodeGoRead
    var fetchRemote: (_ host: RemoteHost, _ period: UsagePeriod, _ providers: [Provider]) async -> Result<RemoteSyncSnapshot, RemoteSyncFailure>
    var detectOpenCodeGoCredential: () async -> OpenCodeGoCredential?
    var saveOpenCodeGoKey: (_ key: String) throws -> Void
    var removeOpenCodeGoKey: () -> Void
    var bridgeInstalled: () -> Bool
    var connectBridge: () throws -> Void
    var disconnectBridge: () throws -> Void
    /// Brings the status line's copy of the helper up to date after an app update.
    var refreshBridgeHelper: () -> Void
    var cliStatus: () -> CLIInstallStatus
    var installCLI: () throws -> Void
    var uninstallCLI: () throws -> Void
    var defaults: UserDefaults
    var systemLanguage: () -> AppLanguage
    /// Refreshes every 30 seconds; tests call `refresh` themselves.
    var polls: Bool
}

extension UsageDependencies {
    static var live: UsageDependencies {
        // Separate scanners so Claude, ChatGPT, and Antigravity logs are counted at the same time.
        let claudeScanner = UsageScanner(), codexScanner = UsageScanner(), antigravityScanner = UsageScanner()
        return UsageDependencies(
            now: Date.init,
            scanLogs: { source, start, now, progress in
                switch source {
                case .claude:
                    return await claudeScanner.scanByEndpoint(
                        provider: .claude, root: UsagePaths.claude.appendingPathComponent("projects"),
                        start: start, now: now, bridge: UsagePaths.claudeLimits, progress: progress)
                case .codex:
                    return await codexScanner.scanByEndpoint(
                        provider: .codex, root: UsagePaths.codex.appendingPathComponent("sessions"),
                        start: start, now: now, progress: progress)
                case .antigravity:
                    return await antigravityScanner.scanByEndpoint(
                        provider: .antigravity, root: UsagePaths.antigravity.appendingPathComponent("brain"),
                        start: start, now: now, progress: progress)
                case .openCodeGo:
                    return [:]
                }
            },
            readClaudeAccount: { await ClaudeAccount.readAccount() },
            renewClaudeToken: { await Task.detached { ClaudeAccount.renewToken() }.value },
            // The app server, agy CLI, and Keychain helper block while they run, so they stay off the main actor.
            readCodexAccount: { await Task.detached { CodexAppServer.readAccount() }.value },
            readAntigravityAccount: { await Task.detached { AntigravityAccount.readLimits() }.value },
            readOpenCodeGo: { await OpenCodeGoAccount.readLimits(key: $0) },
            fetchRemote: { host, period, providers in
                await Task.detached { SSHRemoteClient.fetch(host: host, period: period, providers: providers) }.value
            },
            detectOpenCodeGoCredential: { await Task.detached { OpenCodeGoCredentials.detect() }.value },
            saveOpenCodeGoKey: { try OpenCodeGoCredentials.saveToKeychain($0) },
            removeOpenCodeGoKey: { OpenCodeGoCredentials.removeFromKeychain() },
            bridgeInstalled: { BridgeInstaller().installed },
            connectBridge: {
                guard let executable = statusLineHelper else { throw CocoaError(.fileNoSuchFile) }
                try BridgeInstaller().install(executable: executable)
            },
            disconnectBridge: { try BridgeInstaller().uninstall() },
            refreshBridgeHelper: {
                // The status line runs a copy of the bundled helper; bring it up to date once per launch
                // after an app update. This also replaces copies of the app binary made by earlier
                // versions, which cannot start outside the bundle. Only an app bundle may replace it, so
                // running a debug build from the command line cannot overwrite the helper of an installed release.
                guard BridgeInstaller().installed, Bundle.main.bundleURL.pathExtension == "app",
                      let executable = statusLineHelper else { return }
                Task.detached { try? BridgeInstaller().refreshHelper(executable: executable) }
            },
            cliStatus: { CLIInstaller().status(for: statusLineHelper) },
            installCLI: {
                guard let executable = statusLineHelper else {
                    throw CLIInstallerError.missingExecutable(
                        path: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RatokCLI").path)
                }
                try CLIInstaller().install(executable: executable)
            },
            uninstallCLI: { try CLIInstaller().uninstall() },
            defaults: .standard,
            systemLanguage: { AppLanguage.systemDefault() },
            polls: true)
    }

    /// The Sparkle-free helper the status line runs: `Contents/Helpers/RatokCLI` in the app bundle,
    /// or next to the executable in a SwiftPM build folder. The app binary itself is no use there:
    /// it loads Sparkle from the bundle's Frameworks folder, so a copy outside the bundle cannot start.
    static var statusLineHelper: URL? {
        let candidates = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RatokCLI"),
                          Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("RatokCLI")]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
