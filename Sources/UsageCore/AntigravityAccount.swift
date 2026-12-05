import Darwin
import Foundation

/// Reads Antigravity account quota windows through the `agy` CLI, so `agy` keeps handling
/// Google authentication.
public enum AntigravityAccount {
    /// Parses the JSON emitted by `agy usage --json`.
    static func limits(fromResponse data: Data, now: Date) -> LimitSnapshot? {
        guard let object = jsonObject(from: data),
              let command = object["command"] as? [String: Any],
              let payload = command["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else { return nil }

        var parsedGroups: [(isGemini: Bool, windows: [LimitWindow])] = []
        for group in groups {
            let groupName = (group["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            let isGemini = isGeminiGroup(name: groupName, buckets: buckets)
            let label = displayGroupName(groupName, isGemini: isGemini)
            let sortedBuckets = buckets.sorted { bucketOrder($0) < bucketOrder($1) }
            let windows = sortedBuckets.compactMap { bucket -> LimitWindow? in
                guard let id = bucket["id"] as? String, !id.isEmpty,
                      let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue,
                      remaining.isFinite else { return nil }
                let clamped = min(max(remaining, 0), 1)
                let usedPercent = (1 - clamped) * 100
                let windowKind = (bucket["window"] as? String ?? "").lowercased()
                let periodTitle = periodTitle(for: windowKind, fallback: bucket["name"] as? String ?? id)
                let title = label.isEmpty ? periodTitle : "\(label) · \(periodTitle)"
                let reset = (bucket["reset_time"] as? String)
                    .flatMap(ParsedLog.date)
                    .flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                return LimitWindow(id: id, title: title, usedPercent: usedPercent, resetsAt: reset, observedAt: now)
            }
            if !windows.isEmpty {
                parsedGroups.append((isGemini: isGemini, windows: windows))
            }
        }
        // Gemini is the primary pool shown in the menu bar; keep it ahead of third-party pools.
        let ordered = parsedGroups.filter(\.isGemini).flatMap(\.windows)
            + parsedGroups.filter { !$0.isGemini }.flatMap(\.windows)
        guard !ordered.isEmpty else { return nil }
        return LimitSnapshot(windows: ordered, observedAt: now)
    }

    private static func jsonObject(from data: Data) -> [String: Any]? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        // Login-shell fallbacks may print startup text before the JSON payload.
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let end = data.lastIndex(of: UInt8(ascii: "}")),
              start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: data[start...end]) as? [String: Any]
    }

    private static func isGeminiGroup(name: String, buckets: [[String: Any]]) -> Bool {
        if name.lowercased().contains("gemini") { return true }
        return buckets.contains { ($0["id"] as? String)?.hasPrefix("gemini-") == true }
    }

    private static func displayGroupName(_ name: String, isGemini: Bool) -> String {
        if isGemini { return "Gemini" }
        let lower = name.lowercased()
        if lower.contains("claude") && lower.contains("gpt") { return "Claude & GPT" }
        return name
    }

    private static func periodTitle(for window: String, fallback: String) -> String {
        switch window {
        case "5h", "five_hour": "5時間"
        case "weekly", "7d", "seven_day": "週間"
        case "monthly", "30d": "月間"
        default: fallback
        }
    }

    private static func bucketOrder(_ bucket: [String: Any]) -> Int {
        switch (bucket["window"] as? String ?? "").lowercased() {
        case "5h", "five_hour": 0
        case "weekly", "7d", "seven_day": 1
        case "monthly", "30d": 2
        default: 3
        }
    }

    /// A broken CLI process must not grow this buffer without bound.
    private static let maximumResponseBytes = 16 << 20

    /// Resolves the `agy` binary directly when installed in a standard path so Finder-launched
    /// apps avoid interactive shell startup output.
    static func resolveExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        manager: FileManager = .default
    ) -> URL? {
        var candidates: [URL] = []
        if let path = environment["PATH"] {
            for directory in path.split(separator: ":") where !directory.isEmpty {
                candidates.append(URL(fileURLWithPath: String(directory)).appendingPathComponent("agy"))
            }
        }
        candidates.append(contentsOf: [
            home.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
        ])
        return candidates.first { manager.isExecutableFile(atPath: $0.path) }
    }

    /// Blocks until `agy usage --json` exits or `timeout` passes.
    public static func readLimits(timeout: TimeInterval = 20, now: Date = Date()) -> LimitSnapshot? {
        let process = Process()
        if let executable = resolveExecutable() {
            process.executableURL = executable
            process.arguments = ["usage", "--json"]
        } else {
            process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            process.arguments = ["-lc", "exec agy usage --json"]
        }
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        defer {
            if process.isRunning { process.terminate() }
        }
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        var data = Data()
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > Self.maximumResponseBytes { return nil }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return limits(fromResponse: data, now: now)
    }
}
