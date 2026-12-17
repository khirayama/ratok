import Foundation

/// Outcome of running `claude -p` to renew an expired OAuth token.
public enum ClaudeTokenRenewalResult: Equatable, Sendable {
    case succeeded
    case notInstalled
    case timedOut
    case failed
}

/// Outcome of reading Claude subscription limits from the OAuth usage endpoint.
public enum ClaudeAccountRead: Sendable, Equatable {
    case available(LimitSnapshot)
    case tokenExpired
    case unavailable
}

/// Reads Claude subscription limits from the endpoint behind Claude Code's `/usage`, so they stay current
/// while Claude Code is not running. The endpoint is not a documented API and may change without notice.
public enum ClaudeAccount {
    enum AccessTokenLookup: Equatable {
        case valid(String)
        case expired
        case missing
    }
    /// Parses the usage response; returns nil unless it has at least one limit window.
    static func limits(fromResponse data: Data, now: Date) -> LimitSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var windows = [("five_hour", "5時間"), ("seven_day", "週間")].compactMap { key, title -> LimitWindow? in
            guard let value = object[key] as? [String: Any],
                  let percent = (value["utilization"] as? NSNumber)?.doubleValue, percent.isFinite else { return nil }
            return LimitWindow(id: key, title: title, usedPercent: max(0, percent),
                               resetsAt: (value["resets_at"] as? String).flatMap(ParsedLog.date), observedAt: now)
        }
        if let extra = object["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true,
           let percent = (extra["utilization"] as? NSNumber)?.doubleValue, percent.isFinite {
            windows.append(LimitWindow(id: "spend_limit", title: "追加利用", usedPercent: max(0, percent), resetsAt: nil,
                                       observedAt: now))
        }
        guard !windows.isEmpty else { return nil }
        return LimitSnapshot(windows: windows, observedAt: now)
    }

    /// Extracts Claude Code's access token from its stored credentials; `.expired` when present but expired.
    /// Claude Code renews the token itself, so an expired one is left alone until Claude Code runs again.
    static func lookupAccessToken(fromCredentials data: Data, now: Date) -> AccessTokenLookup {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return .missing }
        if let expires = (oauth["expiresAt"] as? NSNumber)?.doubleValue, expires / 1000 <= now.timeIntervalSince1970 {
            return .expired
        }
        return .valid(token)
    }

    /// Picks the first usable token. An expired or malformed keychain item must not hide a
    /// valid credentials file left by a Claude Code update.
    static func lookupAccessToken(keychainData: Data?, fileData: Data?, now: Date) -> AccessTokenLookup {
        var sawExpired = false
        for data in [keychainData, fileData].compactMap({ $0 }) {
            switch lookupAccessToken(fromCredentials: data, now: now) {
            case .valid(let token): return .valid(token)
            case .expired: sawExpired = true
            case .missing: break
            }
        }
        return sawExpired ? .expired : .missing
    }

    static func accessToken(fromCredentials data: Data, now: Date) -> String? {
        if case .valid(let token) = lookupAccessToken(fromCredentials: data, now: now) { return token }
        return nil
    }

    static func accessToken(keychainData: Data?, fileData: Data?, now: Date) -> String? {
        if case .valid(let token) = lookupAccessToken(keychainData: keychainData, fileData: fileData, now: now) { return token }
        return nil
    }

    /// Claude Code keeps its credentials in the login keychain on macOS and in a file elsewhere.
    private static func credentialData() -> (keychain: Data?, file: Data?) {
        (Keychain.read(service: "Claude Code-credentials"),
         try? Data(contentsOf: UsagePaths.claude.appendingPathComponent(".credentials.json")))
    }

    /// Returns `.tokenExpired` when stored credentials are expired or the endpoint answers 401;
    /// `.unavailable` when signed out, offline, or the answer is unexpected.
    public static func readAccount(timeout: TimeInterval = 20, now: Date = Date()) async -> ClaudeAccountRead {
        let credentials = credentialData()
        switch lookupAccessToken(keychainData: credentials.keychain, fileData: credentials.file, now: now) {
        case .valid(let token):
            return await readAccount(token: token, timeout: timeout, now: now)
        case .expired:
            return .tokenExpired
        case .missing:
            return .unavailable
        }
    }

    /// Returns nil when signed out, offline, the token has expired, or the answer is unexpected;
    /// the last known value stays valid. The token is sent only to Anthropic and never stored.
    public static func readLimits(timeout: TimeInterval = 20, now: Date = Date()) async -> LimitSnapshot? {
        if case .available(let limits) = await readAccount(timeout: timeout, now: now) { return limits }
        return nil
    }

    // A dedicated ephemeral session keeps account responses out of the shared disk cache and
    // prevents an authenticated request from being redirected to another URL.
    static func readAccount(token: String, timeout: TimeInterval = 20, now: Date = Date(),
                            configuration: URLSessionConfiguration = AccountSession.configuration()) async -> ClaudeAccountRead {
        let url = URL(string: "https://api.anthropic.com/api/oauth/usage")!
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        let session = AccountSession.make(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await AccountSession.data(for: request, session: session),
              let http = response as? HTTPURLResponse else { return .unavailable }
        if http.statusCode == 401 { return .tokenExpired }
        guard http.statusCode == 200, let limits = limits(fromResponse: data, now: now) else { return .unavailable }
        return .available(limits)
    }

    static func readLimits(token: String, timeout: TimeInterval = 20, now: Date = Date(),
                           configuration: URLSessionConfiguration = AccountSession.configuration()) async -> LimitSnapshot? {
        if case .available(let limits) = await readAccount(token: token, timeout: timeout, now: now, configuration: configuration) {
            return limits
        }
        return nil
    }

    static let renewalArguments = [
        "-p", "--model", "haiku", "--max-turns", "1", "--no-session-persistence",
        "--tools", "", "--strict-mcp-config", ".",
    ]

    static func resolveClaudeExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        manager: FileManager = .default
    ) -> URL? {
        var candidates: [URL] = []
        if let path = environment["PATH"] {
            for directory in path.split(separator: ":") where !directory.isEmpty {
                candidates.append(URL(fileURLWithPath: String(directory)).appendingPathComponent("claude"))
            }
        }
        candidates.append(contentsOf: [
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ])
        return candidates.first { manager.isExecutableFile(atPath: $0.path) }
    }

    static func renewalShellCommand() -> String {
        "exec claude " + renewalArguments.map(BridgeInstaller.quote).joined(separator: " ")
    }

    /// Runs a minimal `claude -p` invocation so Claude Code refreshes its own OAuth token.
    public static func renewToken(timeout: TimeInterval = 30) -> ClaudeTokenRenewalResult {
        let process = Process()
        if let executable = resolveClaudeExecutable() {
            process.executableURL = executable
            process.arguments = renewalArguments
        } else {
            process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            process.arguments = ["-lc", renewalShellCommand()]
        }
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failed }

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
        process.waitUntilExit()
        if timeoutFlag.isTimedOut { return .timedOut }
        if process.terminationStatus == 0 { return .succeeded }
        if process.terminationStatus == 127 { return .notInstalled }
        return .failed
    }
}
