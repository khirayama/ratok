import Foundation

/// The command-line modes shared by the status line helper (`RatokCLI`) and the app binary, which
/// keeps them so documented commands such as `Ratok --diagnose` go on working.
public enum RatokCommandLine {
    public enum Mode: Equatable, Sendable {
        /// Reads the Claude Code status line JSON on stdin and stores its rate limits.
        case captureClaude(directory: URL)
        /// Prints today's figures and the account limits, for support and verification.
        case diagnose
    }

    public static let usage = "usage: RatokCLI --capture-claude [--support-directory <dir>] | --diagnose\n"

    /// The mode the arguments ask for, or nil when they name none.
    public static func mode(for arguments: [String]) -> Mode? {
        if arguments.contains("--capture-claude") {
            if let index = arguments.firstIndex(of: "--support-directory"), arguments.indices.contains(index + 1) {
                return .captureClaude(directory: URL(fileURLWithPath: arguments[index + 1]))
            }
            return .captureClaude(directory: UsagePaths.support)
        }
        return arguments.contains("--diagnose") ? .diagnose : nil
    }

    /// Exits 1 on failure so the status line wrapper carries on with the original status line.
    public static func captureClaude(_ input: Data, directory: URL) -> Int32 {
        do { try ClaudeBridge.capture(input, directory: directory) } catch { return 1 }
        return 0
    }

    /// Runs `mode` and exits with its status.
    public static func runAndExit(_ mode: Mode) -> Never {
        switch mode {
        case .captureClaude(let directory):
            exit(captureClaude(FileHandle.standardInput.readDataToEndOfFile(), directory: directory))
        case .diagnose:
            Task {
                await diagnose()
                exit(0)
            }
            dispatchMain()
        }
    }

    /// Today's figures per endpoint and the account limits, without any conversation content.
    static func diagnose() async {
        let scanner = UsageScanner()
        var combined: [Provider: UsageSnapshot] = [:]
        for logProvider in Provider.logSources {
            let root: URL
            switch logProvider {
            case .claude: root = UsagePaths.claude.appendingPathComponent("projects")
            case .codex: root = UsagePaths.codex.appendingPathComponent("sessions")
            case .antigravity: root = UsagePaths.antigravity.appendingPathComponent("brain")
            case .openCodeGo: continue
            }
            let snapshots = await scanner.scanByEndpoint(
                provider: logProvider, root: root, start: UsagePeriod.today.start(now: Date()),
                bridge: logProvider == .claude ? UsagePaths.claudeLimits : nil)
            for (endpoint, snapshot) in snapshots {
                combined[endpoint] = combined[endpoint]?.merging(snapshot) ?? snapshot
            }
        }
        for endpoint in [Provider.claude, .codex, .openCodeGo, .antigravity] {
            guard let snapshot = combined[endpoint] else { continue }
            let cost = snapshot.estimatedCost
            let usd = cost.amountUSD.map { String(format: "%.6f", $0) } ?? "unavailable"
            print("\(endpoint.name) [\(endpoint.endpointName)]: input=\(snapshot.tokens.input) output=\(snapshot.tokens.output) cacheRead=\(snapshot.tokens.cacheRead) cacheWrite=\(snapshot.tokens.cacheWrite) files=\(snapshot.files) limits=\(snapshot.limits?.windows.count ?? 0) issues=\(snapshot.issues.count) apiEstimateUSD=\(usd) unpricedTokens=\(cost.unpricedTokens)")
        }
        switch await ClaudeAccount.readAccount() {
        case .available(let account):
            print("Claude account limits: " + account.windows.map { "\($0.id)=\($0.usedPercent)%" }.joined(separator: " "))
        case .tokenExpired:
            print("Claude account limits: token expired")
        case .unavailable:
            print("Claude account limits: unavailable")
        }
        let antigravity = await Task.detached { AntigravityAccount.readLimits() }.value
        print("Antigravity limits: " + (antigravity?.windows.map { "\($0.id)=\($0.usedPercent)%" }.joined(separator: " ") ?? "unavailable"))
        if let key = OpenCodeGoCredentials.detect()?.key {
            switch await OpenCodeGoAccount.readLimits(key: key) {
            case .available(let limits):
                print("OpenCode Go limits: " + limits.windows.map { "\($0.id)=\($0.usedPercent)%" }.joined(separator: " "))
            case .unauthorized:
                print("OpenCode Go limits: API key rejected")
            case .failed:
                print("OpenCode Go limits: unavailable")
            }
        } else {
            print("OpenCode Go limits: API key not found")
        }
    }
}
