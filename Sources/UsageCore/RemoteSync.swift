import Darwin
import Foundation

/// A remote Mac polled over non-interactive SSH using `ratok --json`.
public struct RemoteHost: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var host: String
    public var commandPath: String
    public var enabled: Bool

    public init(id: UUID = UUID(), host: String, commandPath: String = "", enabled: Bool = true) {
        self.id = id
        self.host = host
        self.commandPath = commandPath
        self.enabled = enabled
    }

    /// Validates an SSH target (e.g., `mac1` or `user@host`), rejecting leading `-` and shell/control characters.
    public static func validatedHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._:@-[]"))
        guard trimmed.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else { return nil }
        return trimmed
    }

    /// Validates an optional remote `ratok` path, rejecting ASCII control characters.
    public static func validatedCommandPath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else { return nil }
        return trimmed
    }
}

public enum RemoteSyncFailure: Error, Equatable, Sendable {
    case invalidHost
    case commandNotFound
    case connectionFailed
    case timedOut
    case invalidResponse
}

public enum RemoteSyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case connected(Date)
    case failed(RemoteSyncFailure)
}

public struct RemoteSyncSnapshot: Sendable {
    public var hostID: UUID
    public var host: String
    public var period: UsagePeriod
    public var snapshots: [Provider: UsageSnapshot]
    public var codexResetCredits: ResetCreditSnapshot?
    public var fetchedAt: Date

    public init(hostID: UUID, host: String, period: UsagePeriod, snapshots: [Provider: UsageSnapshot],
                codexResetCredits: ResetCreditSnapshot? = nil, fetchedAt: Date) {
        self.hostID = hostID
        self.host = host
        self.period = period
        self.snapshots = snapshots
        self.codexResetCredits = codexResetCredits
        self.fetchedAt = fetchedAt
    }
}

final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func markTimedOut() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isTimedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Fetches usage snapshots from another Mac over non-interactive SSH (`ratok --json`).
public enum SSHRemoteClient {
    static let maximumResponseBytes = 16 << 20

    static func periodArgument(_ period: UsagePeriod) -> String {
        switch period {
        case .today: "today"
        case .week: "7d"
        case .month: "30d"
        case .thisMonth: "month"
        }
    }

    static func providerArgument(_ provider: Provider) -> String {
        switch provider {
        case .codex: "chatgpt"
        case .claude: "claude"
        case .openCodeGo: "opencode-go"
        case .antigravity: "gemini"
        }
    }

    static func remoteCommand(commandPath: String, period: UsagePeriod, providers: [Provider]) -> String {
        let providerList = providers.map(providerArgument).joined(separator: ",")
        let flags = "--json --period \(periodArgument(period)) --providers \(providerList)"
        if !commandPath.isEmpty {
            return "exec \(BridgeInstaller.quote(commandPath)) \(flags)"
        }
        return """
        if [ -x "$HOME/.local/bin/ratok" ]; then exec "$HOME/.local/bin/ratok" \(flags); \
        elif command -v ratok >/dev/null 2>&1; then exec ratok \(flags); \
        elif [ -x "/Applications/Ratok.app/Contents/Helpers/RatokCLI" ]; then exec "/Applications/Ratok.app/Contents/Helpers/RatokCLI" \(flags); \
        else exit 127; fi
        """
    }

    static func sshArguments(host: String, commandPath: String, period: UsagePeriod, providers: [Provider]) -> [String]? {
        guard let validHost = RemoteHost.validatedHost(host),
              let validCommandPath = RemoteHost.validatedCommandPath(commandPath),
              !providers.isEmpty else { return nil }
        return [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2",
            "-o", "ClearAllForwardings=yes",
            "-T", "--", validHost,
            remoteCommand(commandPath: validCommandPath, period: period, providers: providers),
        ]
    }

    /// Runs `/usr/bin/ssh` non-interactively and parses the remote `ratok --json` output.
    public static func fetch(host: RemoteHost, period: UsagePeriod, providers: [Provider],
                             timeout: TimeInterval = 15, now: Date = Date()) -> Result<RemoteSyncSnapshot, RemoteSyncFailure> {
        guard let arguments = sshArguments(host: host.host, commandPath: host.commandPath,
                                           period: period, providers: providers) else {
            return .failure(.invalidHost)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failure(.connectionFailed) }

        let timeoutFlag = TimeoutFlag()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning {
                timeoutFlag.markTimedOut()
                process.terminate()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }

        var data = Data()
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > Self.maximumResponseBytes {
                if process.isRunning { process.terminate() }
                return .failure(.invalidResponse)
            }
        }
        process.waitUntilExit()
        if timeoutFlag.isTimedOut { return .failure(.timedOut) }
        if process.terminationStatus == 127 { return .failure(.commandNotFound) }
        guard process.terminationStatus == 0 else { return .failure(.connectionFailed) }
        guard let snapshot = parseReport(data, host: host, period: period, now: now) else {
            return .failure(.invalidResponse)
        }
        return .success(snapshot)
    }

    // MARK: - JSON Decoding

    private struct DecodedReport: Decodable {
        struct Tokens: Decodable {
            var input, output, cacheRead, cacheWrite, cacheWrite1h: Int
        }
        struct Limit: Decodable {
            var id, title: String
            var usedPercent: Double
            var resetsAt, observedAt: Date?
        }
        struct Row: Decodable {
            var model, effort, tool: String?
            var tokens: Tokens
        }
        struct ResetCredits: Decodable {
            struct Credit: Decodable {
                var id: String
                var title: String?
                var expiresAt: Date?
            }
            var remaining: Int
            var nextExpiry: Date?
            var observedAt: Date?
            var credits: [Credit]?
        }
        struct ProviderReport: Decodable {
            var id: String
            var tokens: Tokens
            var limits: [Limit]
            var limitPlan: String?
            var breakdown: [Row]?
            var groups: [Row]?
            var resetCredits: ResetCredits?
            var lastActivity: Date?
            var files: Int
        }
        var generatedAt: Date?
        var providers: [ProviderReport]
    }

    static func parseReport(_ data: Data, host: RemoteHost, period: UsagePeriod, now: Date) -> RemoteSyncSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded: DecodedReport
        if let direct = try? decoder.decode(DecodedReport.self, from: data) {
            decoded = direct
        } else if let start = data.firstIndex(of: UInt8(ascii: "{")),
                  let end = data.lastIndex(of: UInt8(ascii: "}")),
                  start < end,
                  let sliced = try? decoder.decode(DecodedReport.self, from: data[start...end]) {
            decoded = sliced
        } else {
            return nil
        }

        let fallbackObserved = decoded.generatedAt ?? now
        var snapshots: [Provider: UsageSnapshot] = [:]
        var codexCredits: ResetCreditSnapshot?

        for report in decoded.providers {
            guard let provider = Provider(rawValue: report.id) else { continue }
            var snapshot = UsageSnapshot()
            snapshot.endpoint = provider
            snapshot.tokens = TokenUsage(
                input: report.tokens.input,
                output: report.tokens.output,
                cacheRead: report.tokens.cacheRead,
                cacheWrite: report.tokens.cacheWrite,
                cacheWrite1h: report.tokens.cacheWrite1h
            )
            snapshot.files = max(0, report.files)
            snapshot.lastActivity = report.lastActivity
            snapshot.issues = []

            let rows = report.groups ?? report.breakdown ?? []
            var byGroup: [UsageGroup: TokenUsage] = [:]
            for row in rows {
                let tool = row.tool.flatMap(Tool.init(rawValue:))
                let group = UsageGroup(model: row.model, effort: row.effort, tool: tool)
                let usage = TokenUsage(
                    input: row.tokens.input,
                    output: row.tokens.output,
                    cacheRead: row.tokens.cacheRead,
                    cacheWrite: row.tokens.cacheWrite,
                    cacheWrite1h: row.tokens.cacheWrite1h
                )
                byGroup[group] = (byGroup[group] ?? TokenUsage()) + usage
            }
            snapshot.usageByGroup = byGroup

            let windows = report.limits.compactMap { limit -> LimitWindow? in
                guard limit.usedPercent.isFinite else { return nil }
                return LimitWindow(
                    id: limit.id,
                    title: limit.title,
                    usedPercent: max(0, limit.usedPercent),
                    resetsAt: limit.resetsAt,
                    observedAt: limit.observedAt ?? fallbackObserved
                )
            }
            if !windows.isEmpty {
                let newest = windows.compactMap(\.observedAt).max() ?? fallbackObserved
                snapshot.limits = LimitSnapshot(windows: windows, observedAt: newest, plan: report.limitPlan)
            }

            if provider == .codex, let rc = report.resetCredits {
                let observed = rc.observedAt ?? fallbackObserved
                let credits: [ResetCredit]
                if let list = rc.credits {
                    credits = list.map { ResetCredit(id: $0.id, title: $0.title, expiresAt: $0.expiresAt) }
                } else if let expiry = rc.nextExpiry, rc.remaining > 0 {
                    credits = [ResetCredit(id: "remote-next", title: nil, expiresAt: expiry)]
                } else {
                    credits = []
                }
                codexCredits = ResetCreditSnapshot(availableCount: max(0, rc.remaining), credits: credits, observedAt: observed)
            }

            snapshots[provider] = snapshot
        }

        return RemoteSyncSnapshot(
            hostID: host.id,
            host: host.host,
            period: period,
            snapshots: snapshots,
            codexResetCredits: codexCredits,
            fetchedAt: now
        )
    }
}
