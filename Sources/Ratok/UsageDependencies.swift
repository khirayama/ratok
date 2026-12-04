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
    var readClaudeAccount: () async -> LimitSnapshot?
    var readCodexAccount: () async -> CodexAccountRead
    var readOpenCodeGo: (_ key: String) async -> OpenCodeGoRead
    var detectOpenCodeGoCredential: () async -> OpenCodeGoCredential?
    var saveOpenCodeGoKey: (_ key: String) throws -> Void
    var removeOpenCodeGoKey: () -> Void
    var bridgeInstalled: () -> Bool
    var connectBridge: () throws -> Void
    var disconnectBridge: () throws -> Void
    /// Brings the status line's copy of the helper up to date after an app update.
    var refreshBridgeHelper: () -> Void
    var defaults: UserDefaults
    var systemLanguage: () -> AppLanguage
    /// Refreshes every 30 seconds; tests call `refresh` themselves.
    var polls: Bool
}

extension UsageDependencies {
    static var live: UsageDependencies {
        // Separate scanners so the Claude and ChatGPT logs are counted at the same time.
        let claudeScanner = UsageScanner(), codexScanner = UsageScanner()
        return UsageDependencies(
            now: Date.init,
            scanLogs: { source, start, now, progress in
                let claude = source == .claude
                let root = claude ? UsagePaths.claude.appendingPathComponent("projects")
                    : UsagePaths.codex.appendingPathComponent("sessions")
                return await (claude ? claudeScanner : codexScanner).scanByEndpoint(
                    provider: source, root: root, start: start, now: now,
                    bridge: claude ? UsagePaths.claudeLimits : nil, progress: progress)
            },
            readClaudeAccount: { await ClaudeAccount.readLimits() },
            // The app server and the Keychain helper block while they run, so they stay off the main actor.
            readCodexAccount: { await Task.detached { CodexAppServer.readAccount() }.value },
            readOpenCodeGo: { await OpenCodeGoAccount.readLimits(key: $0) },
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
