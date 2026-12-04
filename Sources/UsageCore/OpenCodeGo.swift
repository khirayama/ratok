import Foundation

public enum OpenCodeGoKeySource: String, Sendable, Equatable {
    case keychain
    case environment
    case claudeSettings
    case opencodeAuth
}

public struct OpenCodeGoCredential: Sendable, Equatable {
    public var key: String
    public var source: OpenCodeGoKeySource
    public init(key: String, source: OpenCodeGoKeySource) {
        self.key = key
        self.source = source
    }
}

public struct OpenCodeGoKeychainError: Error, LocalizedError, Sendable {
    public var status: Int32
    public var errorDescription: String? {
        "OpenCode Go APIキーをKeychainに保存できませんでした（\(status)）。"
    }
}

/// Finds the OpenCode Go API key without reading shell startup files. A key saved in Ratok's
/// Keychain wins; otherwise the same environment variables and local settings used by the
/// Claude Code / Codex wrappers are checked.
public enum OpenCodeGoCredentials {
    private static let service = "dev.ratok.mac.opencode-go"
    private static let account = "api-key"

    public static func detect(environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              claudeDirectory: URL = UsagePaths.claude) -> OpenCodeGoCredential? {
        if let key = keychainKey() {
            return OpenCodeGoCredential(key: key, source: .keychain)
        }
        if let key = key(fromEnvironment: environment) {
            return OpenCodeGoCredential(key: key, source: .environment)
        }
        if let key = key(fromClaudeSettings: claudeDirectory.appendingPathComponent("settings.json")) {
            return OpenCodeGoCredential(key: key, source: .claudeSettings)
        }
        if let key = key(fromOpenCodeAuth: home.appendingPathComponent(".local/share/opencode/auth.json")) {
            return OpenCodeGoCredential(key: key, source: .opencodeAuth)
        }
        return nil
    }

    static func key(fromEnvironment environment: [String: String]) -> String? {
        if let key = usable(environment["OPENCODE_API_KEY"]) { return key }
        guard isOpenCodeGoBaseURL(environment["ANTHROPIC_BASE_URL"] ?? "") else { return nil }
        return usable(environment["ANTHROPIC_AUTH_TOKEN"])
    }

    /// Only the exact OpenCode Go HTTPS endpoint counts. A substring match would accept a
    /// lookalike gateway and send its token to opencode.ai.
    static func isOpenCodeGoBaseURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "opencode.ai",
              components.port == nil || components.port == 443 else { return false }
        return components.path == "/inference/go" || components.path.hasPrefix("/inference/go/")
    }

    static func key(fromClaudeSettings url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let env = object["env"] as? [String: Any] else { return nil }
        let values = env.compactMapValues { $0 as? String }
        return key(fromEnvironment: values)
    }

    static func key(fromOpenCodeAuth url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let provider = object["opencode-go"] as? [String: Any] else { return nil }
        return usable(provider["key"] as? String)
    }

    static func usable(_ value: String?) -> String? {
        guard let value else { return nil }
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { return nil }
        return key
    }

    public static func keychainKey() -> String? {
        guard let data = Keychain.read(service: service, account: account) else { return nil }
        return usable(String(data: data, encoding: .utf8))
    }

    public static func saveToKeychain(_ value: String) throws {
        guard let key = usable(value) else { throw OpenCodeGoKeychainError(status: 22) }
        let status = Keychain.add(service: service, account: account, password: key)
        guard status == 0 else { throw OpenCodeGoKeychainError(status: status) }
    }

    public static func removeFromKeychain() {
        _ = Keychain.run(["delete-generic-password", "-s", service, "-a", account])
    }
}

public enum OpenCodeGoRead: Sendable, Equatable {
    case available(LimitSnapshot)
    case unauthorized
    case failed
}

/// Reads OpenCode Go's account-wide usage windows from the endpoint behind the inference API.
/// The endpoint is used by the Claude Code and Codex harnesses and is not a documented public API.
public enum OpenCodeGoAccount {
    static func limits(fromResponse data: Data, now: Date) -> LimitSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = object["usage"] as? [String: Any] else { return nil }
        let windows = [("rolling", "primary", "5時間"), ("weekly", "secondary", "週間"), ("monthly", "monthly", "月間")]
            .compactMap { key, id, title -> LimitWindow? in
                guard let value = usage[key] as? [String: Any],
                      let percent = (value["percent"] as? NSNumber)?.doubleValue,
                      percent.isFinite else { return nil }
                let reset = (value["resetsAt"] as? String).flatMap(ParsedLog.date)
                return LimitWindow(id: id, title: title, usedPercent: max(0, percent), resetsAt: reset, observedAt: now)
            }
        guard !windows.isEmpty else { return nil }
        return LimitSnapshot(windows: windows, observedAt: now)
    }

    public static func readLimits(key: String, timeout: TimeInterval = 20,
                                  now: Date = Date()) async -> OpenCodeGoRead {
        await readLimits(key: key, timeout: timeout, now: now, configuration: AccountSession.configuration())
    }

    static func readLimits(key: String, timeout: TimeInterval, now: Date,
                           configuration: URLSessionConfiguration) async -> OpenCodeGoRead {
        guard let key = OpenCodeGoCredentials.usable(key) else { return .unauthorized }
        let url = URL(string: "https://opencode.ai/inference/go/v1/usage")!
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let session = AccountSession.make(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await AccountSession.data(for: request, session: session),
              let http = response as? HTTPURLResponse else { return .failed }
        return readResult(statusCode: http.statusCode, data: data, now: now)
    }

    static func readResult(statusCode: Int, data: Data, now: Date) -> OpenCodeGoRead {
        switch statusCode {
        case 200:
            guard let limits = limits(fromResponse: data, now: now) else { return .failed }
            return .available(limits)
        case 401, 403:
            return .unauthorized
        default:
            return .failed
        }
    }
}
