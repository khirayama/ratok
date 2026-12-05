import Foundation

struct UsageEvent: Sendable, Equatable {
    var id: String
    var date: Date
    var tokens: TokenUsage
    var group: UsageGroup = .init()
    var endpoint: Provider

    /// A record that names a real model classifies its endpoint more reliably than one that does not.
    var namesModel: Bool { group.model.map { $0 != "<synthetic>" } ?? false }

    /// Two records of one message, such as streaming repeats or a copy in a resumed session. The
    /// record with the larger usage is kept whole, so the token fields stay a combination some record
    /// actually reported; only what it lacks is filled in from the other one. On a tie the receiver wins.
    func combined(with other: UsageEvent) -> UsageEvent {
        let useOther = other.tokens.total > tokens.total
        var result = useOther ? other : self
        let rest = useOther ? self : other
        result.date = min(date, other.date)
        result.group.model = result.group.model ?? rest.group.model
        result.group.effort = result.group.effort ?? rest.group.effort
        result.group.tool = result.group.tool ?? rest.group.tool
        // A streaming repeat often omits the model; the endpoint stays with the record that named one.
        if !(useOther ? other : self).namesModel, rest.namesModel { result.endpoint = rest.endpoint }
        // A record without the cache breakdown may describe the same cache write as one with it.
        if result.tokens.cacheWrite1h == 0, rest.tokens.cacheWrite == result.tokens.cacheWrite {
            result.tokens.cacheWrite1h = min(result.tokens.cacheWrite, rest.tokens.cacheWrite1h)
        }
        return result
    }
}

struct ParsedLog: Sendable {
    var events: [String: UsageEvent] = [:]
    var previousCodex: TokenUsage?
    var codexProvider: String?
    var codexGroup = UsageGroup(tool: .codex)
    var limits: LimitSnapshot?
    var sessionID: String
    var malformedLines = 0
    /// Bumped whenever `events` gains or changes a record, so callers can tell a file whose usage changed.
    var revision = 0
    /// Events before this date were dropped to bound memory; the file must be read again to see them.
    var prunedBefore = Date.distantPast
    /// Hashes of the Claude message keys dropped by `prune`. A later record of the same message
    /// would merge into a date before `prunedBefore`, so it is dropped as well, as a full read would.
    private var prunedKeys: Set<Int> = []

    init(sessionID: String) { self.sessionID = sessionID }

    /// Drops events dated before `horizon`. Usage of any period starting at or after `horizon`
    /// is unchanged; a period starting earlier needs a fresh read of the file.
    mutating func prune(before horizon: Date) {
        guard horizon > prunedBefore else { return }
        prunedBefore = horizon
        for (key, event) in events where event.date < horizon {
            events.removeValue(forKey: key)
            if event.group.tool == .claudeCode || event.group.tool == .antigravity {
                prunedKeys.insert(key.hashValue)
            }
        }
    }

    private static let claudeMarker = Data("\"usage\"".utf8)
    private static let codexMarker = Data("\"token_count\"".utf8)
    private static let sessionMetaMarker = Data("\"session_meta\"".utf8)
    private static let turnContextMarker = Data("\"turn_context\"".utf8)
    private static let antigravityMarker = Data("\"PLANNER_RESPONSE\"".utf8)

    /// Checked on the raw bytes before a line is copied out of the read buffer: Codex rollouts hold
    /// gigabytes of conversation content, and only a few lines in each file carry usage.
    static func isRelevant(_ base: UnsafeRawPointer, _ count: Int, provider: Provider) -> Bool {
        switch provider {
        case .claude:
            return contains(base, count, "\"usage\"")
        case .codex:
            return contains(base, count, "\"token_count\"") || contains(base, count, "\"session_meta\"")
                || contains(base, count, "\"turn_context\"")
        case .antigravity:
            return contains(base, count, "\"PLANNER_RESPONSE\"")
        case .openCodeGo:
            return false
        }
    }

    private static func contains(_ base: UnsafeRawPointer, _ count: Int, _ needle: StaticString) -> Bool {
        let found = needle.withUTF8Buffer { memmem(base, count, $0.baseAddress, $0.count) != nil }
        return found
    }

    mutating func consume(_ line: Data, provider: Provider) {
        // Skip conversation content before deserializing large JSON messages.
        let relevant: Bool
        switch provider {
        case .claude:
            relevant = line.range(of: Self.claudeMarker) != nil
        case .codex:
            relevant = line.range(of: Self.codexMarker) != nil
                || line.range(of: Self.sessionMetaMarker) != nil
                || line.range(of: Self.turnContextMarker) != nil
        case .antigravity:
            relevant = line.range(of: Self.antigravityMarker) != nil
        case .openCodeGo:
            return
        }
        guard relevant else { return }
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            malformedLines += 1; return
        }
        if provider == .codex, let payload = object["payload"] as? [String: Any] {
            if object["type"] as? String == "session_meta" {
                if let id = payload["id"] as? String { sessionID = id }
                codexProvider = payload["model_provider"] as? String
                return
            }
            if object["type"] as? String == "turn_context" {
                // Each turn replaces the settings, including missing/unspecified effort.
                codexGroup = UsageGroup(model: Self.metadata(payload, "model"),
                                        effort: Self.metadata(payload, "effort"), tool: .codex)
                return
            }
        }
        if provider == .antigravity {
            consumeAntigravity(object)
            return
        }
        guard let timestamp = object["timestamp"] as? String, let date = Self.date(timestamp) else { return }
        switch provider {
        case .openCodeGo, .antigravity:
            return
        case .claude:
            guard object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { return }
            let read = Self.integer(usage, "cache_read_input_tokens")
            let write = Self.integer(usage, "cache_creation_input_tokens")
            let creation = usage["cache_creation"] as? [String: Any] ?? [:]
            let tokens = TokenUsage(input: TokenUsage.sum(TokenUsage.sum(Self.integer(usage, "input_tokens"), read), write),
                                    output: Self.integer(usage, "output_tokens"), cacheRead: read, cacheWrite: write,
                                    cacheWrite1h: min(write, Self.integer(creation, "ephemeral_1h_input_tokens")))
            let messageID = message["id"] as? String
            guard let id = messageID ?? object["uuid"] as? String else { return }
            // Streaming records repeat a message ID; keep one record per message, don't add it twice.
            let key = "\(id):\(object["requestId"] as? String ?? "")"
            let model = Self.metadata(message, "model")
            let endpoint: Provider = messageID.map { Self.isOpenCodeGoMessage($0, model: model) } == true
                ? .openCodeGo : .claude
            let group = UsageGroup(model: model,
                                   effort: Self.metadata(object, "perTurnEffort") ?? Self.metadata(object, "effort"),
                                   tool: .claudeCode)
            // A record of a message already dropped by `prune` belongs to a date before the horizon.
            guard !prunedKeys.contains(key.hashValue) else { return }
            let event = UsageEvent(id: key, date: date, tokens: tokens, group: group, endpoint: endpoint)
            events[key] = events[key].map { $0.combined(with: event) } ?? event
            revision += 1
        case .codex:
            guard object["type"] as? String == "event_msg", let payload = object["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count" else { return }
            let windows = Self.codexLimitWindows(payload, observedAt: date)
            if !windows.isEmpty,
               limits == nil || date >= limits!.observedAt {
                let rate = payload["rate_limits"] as? [String: Any]
                limits = LimitSnapshot(windows: windows, observedAt: date, plan: rate?["plan_type"] as? String)
            }
            guard let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any] else { return }
            let next = Self.codexTokens(total)
            let delta: TokenUsage
            if let previous = previousCodex, next.input >= previous.input, next.output >= previous.output {
                delta = .delta(next, previous)
            } else if let last = info["last_token_usage"] as? [String: Any] {
                delta = Self.codexTokens(last)
            } else { delta = next }
            previousCodex = next
            guard delta.total > 0 else { return }
            let key = "\(sessionID):\(timestamp):\(next.input):\(next.output)"
            let endpoint: Provider = codexProvider == "opencode-go" ? .openCodeGo : .codex
            events[key] = UsageEvent(id: key, date: date, tokens: delta, group: codexGroup, endpoint: endpoint)
            revision += 1
        }
    }

    static func codexTokens(_ value: [String: Any]) -> TokenUsage {
        TokenUsage(input: integer(value, "input_tokens"), output: integer(value, "output_tokens"),
                   cacheRead: integer(value, "cached_input_tokens"), cacheWrite: integer(value, "cache_write_input_tokens"))
    }

    private mutating func consumeAntigravity(_ object: [String: Any]) {
        guard object["type"] as? String == "PLANNER_RESPONSE",
              let createdAt = object["created_at"] as? String,
              let date = Self.date(createdAt) else { return }
        let uncachedInput = Self.integer(object, "input_tokens")
        let cacheRead = Self.integer(object, "cache_read_tokens")
        let cacheWrite = Self.integer(object, "cache_write_tokens")
        let output = Self.integer(object, "output_tokens")
        let tokens = TokenUsage(input: TokenUsage.sum(TokenUsage.sum(uncachedInput, cacheRead), cacheWrite),
                                output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
        guard tokens.total > 0 else { return }
        let step = (object["step_index"] as? NSNumber)?.intValue
        let key = "agy:\(sessionID):\(step.map(String.init) ?? createdAt)"
        guard !prunedKeys.contains(key.hashValue) else { return }
        let (model, effort) = Self.parseAntigravityModel(Self.metadata(object, "model"),
                                                         explicitEffort: Self.metadata(object, "effort"))
        let group = UsageGroup(model: model, effort: effort, tool: .antigravity)
        let event = UsageEvent(id: key, date: date, tokens: tokens, group: group, endpoint: .antigravity)
        events[key] = events[key].map { $0.combined(with: event) } ?? event
        revision += 1
    }

    /// Antigravity encodes the effort level on the model ID, such as `gemini-4-neon-high` or
    /// `claude-opus-5-5-medium`. Splitting it keeps the model and effort breakdowns accurate
    /// and matches the base model against published API rates.
    static func parseAntigravityModel(_ model: String?, explicitEffort: String? = nil) -> (model: String?, effort: String?) {
        guard let model else { return (nil, explicitEffort) }
        for suffix in ["xhigh", "medium", "high", "low", "max"] {
            let tag = "-\(suffix)"
            if model.hasSuffix(tag), model.count > tag.count {
                return (String(model.dropLast(tag.count)), explicitEffort ?? suffix)
            }
        }
        return (model, explicitEffort)
    }

    /// Anthropic returns message IDs such as `msg_01XFDUDYJgAACzvnptvVoYEL`: `msg_` followed by
    /// 24 base62 characters. OpenCode Go's Anthropic-compatible endpoint has returned bare hex
    /// IDs and, since November 2026, `msg_` followed by 32 lowercase hex characters. The model
    /// is the second signal: the Anthropic API only serves Claude models, so a record naming any
    /// other model came from another endpoint even if OpenCode Go changes its ID format again.
    /// Unknown IDs and synthetic records without a model stay with the Claude endpoint so they
    /// are not misclassified.
    static func isOpenCodeGoMessage(_ id: String, model: String?) -> Bool {
        if let model, model != "<synthetic>", !model.lowercased().contains("claude") { return true }
        if !id.hasPrefix("msg_") { return id.count >= 48 && id.allSatisfy(\.isHexDigit) }
        let body = id.dropFirst(4)
        return body.count == 32 && body.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Codex rollouts traditionally contain one `rate_limits` bucket. Newer
    /// usage responses can also include additional named buckets, including
    /// the Luna Reserve pool. Keep each bucket separate so percentages from
    /// different quotas are never combined.
    private static func codexLimitWindows(_ payload: [String: Any], observedAt: Date) -> [LimitWindow] {
        var windows: [LimitWindow] = []
        if let rate = payload["rate_limits"] as? [String: Any] {
            let bucket = rate["limit_id"] as? String ?? "codex"
            let name = rate["limit_name"] as? String
            windows += codexWindows(in: rate, bucket: bucket, name: name, observedAt: observedAt)
        }

        for value in payload["additional_rate_limits"] as? [[String: Any]] ?? [] {
            let nested = value["rate_limit"] as? [String: Any] ?? value
            let bucket = (value["metered_feature"] as? String)
                ?? (value["limit_id"] as? String)
                ?? (value["limit_name"] as? String)
                ?? "additional"
            let name = (value["limit_name"] as? String) ?? (value["name"] as? String)
            windows += codexWindows(in: nested, bucket: bucket, name: name, observedAt: observedAt)
        }
        return windows
    }

    static func codexWindows(in bucket: [String: Any], bucket id: String, name: String?, observedAt: Date) -> [LimitWindow] {
        let displayName: String
        if id == "gpt-reserve" || id == "gpt_reserve" || id == "luna_reserve"
            || id == "base_model_inference" {
            displayName = "Luna Reserve"
        } else if let name, !name.isEmpty {
            displayName = name
        } else if id == "codex" {
            displayName = ""
        } else {
            displayName = id.replacingOccurrences(of: "_", with: " ").capitalized
        }

        // Reserve-pool aliases are the same quota as `base_model_inference`, so log and
        // app-server snapshots must share one id or merging would show the pool twice.
        let canonicalID: String
        switch id {
        case "gpt-reserve", "gpt_reserve", "luna_reserve", "base_model_inference":
            canonicalID = "base_model_inference"
        default:
            canonicalID = id
        }

        return [("primary", "5時間"), ("secondary", "週間")].compactMap { key, fallbackTitle in
            let camelKey = key == "primary" ? "primaryWindow" : "secondaryWindow"
            let window = bucket[key] as? [String: Any]
                ?? (bucket["\(key)_window"] as? [String: Any])
                ?? (bucket[camelKey] as? [String: Any])
            guard let window,
                  let percent = ((window["used_percent"] ?? window["usedPercent"]) as? NSNumber)?.doubleValue,
                  percent.isFinite else { return nil }
            let minutes = (window["window_minutes"] as? NSNumber)?.intValue
                ?? (window["window_duration_mins"] as? NSNumber)?.intValue
                ?? (window["windowDurationMins"] as? NSNumber)?.intValue
            let periodTitle = minutes == 300 ? "5時間" : minutes == 10080 ? "週間" : minutes.map { "\($0)分" } ?? fallbackTitle
            let title = displayName.isEmpty ? periodTitle : "\(displayName) · \(periodTitle)"
            let reset = (window["resets_at"] as? NSNumber)?.doubleValue
                ?? (window["resetsAt"] as? NSNumber)?.doubleValue
                ?? (window["resets_in_seconds"] as? NSNumber).map { observedAt.addingTimeInterval($0.doubleValue).timeIntervalSince1970 }
            return LimitWindow(id: id == "codex" ? key : "\(canonicalID)_\(key)", title: title,
                               usedPercent: percent,
                               resetsAt: reset.map(Date.init(timeIntervalSince1970:)),
                               observedAt: observedAt)
        }
    }

    static func integer(_ value: [String: Any], _ key: String) -> Int { max(0, value[key] as? Int ?? 0) }
    private static func metadata(_ value: [String: Any], _ key: String) -> String? {
        guard let text = value[key] as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    // Format styles are values, so two shared instances avoid rebuilding a parser for every
    // timestamp line while staying free of the mutable state of DateFormatter.
    private static let fractionalDateStyle: Date.ISO8601FormatStyle = .iso8601
        .year().month().day().dateSeparator(.dash)
        .time(includingFractionalSeconds: true).timeZone(separator: .colon)
    private static let plainDateStyle: Date.ISO8601FormatStyle = .iso8601

    static func date(_ value: String) -> Date? {
        (try? Date(value, strategy: fractionalDateStyle))
        ?? (try? Date(value, strategy: plainDateStyle))
    }
}
