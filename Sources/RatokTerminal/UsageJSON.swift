import Foundation
import UsageCore

/// The machine-readable report printed by `--json`. Field names are part of the command's
/// interface: add fields rather than renaming them.
struct UsageJSON: Encodable {
    struct Tokens: Encodable {
        var input, output, cacheRead, cacheWrite, cacheWrite1h, uncachedInput, total: Int
        init(_ tokens: TokenUsage) {
            input = tokens.input; output = tokens.output; cacheRead = tokens.cacheRead
            cacheWrite = tokens.cacheWrite; cacheWrite1h = tokens.cacheWrite1h
            uncachedInput = tokens.uncachedInput; total = tokens.total
        }
    }
    struct Cost: Encodable {
        /// nil when no token of the period has a known price.
        var usd: Double?
        var unpricedTokens: Int
        init(_ cost: CostEstimate) { usd = cost.amountUSD; unpricedTokens = cost.unpricedTokens }
    }
    struct Limit: Encodable {
        var id, title: String
        var usedPercent: Double
        var resetsAt, observedAt: Date?
        /// Past its reset time: the figure is the last one read, not the current one.
        var expired: Bool
    }
    struct Row: Encodable {
        var model, effort, tool: String?
        var tokens: Tokens
        var cost: Cost
    }
    struct ResetCredits: Encodable {
        var remaining: Int
        var nextExpiry: Date?
    }
    struct ProviderReport: Encodable {
        var id, name, endpoint: String
        var tokens: Tokens
        var estimatedCost: Cost
        var limits: [Limit]
        var breakdown: [Row]
        var resetCredits: ResetCredits?
        var lastActivity: Date?
        var files: Int
        var issues: [String]
    }
    var period: String
    var periodStart: Date
    var grouping: String
    var generatedAt: Date
    var providers: [ProviderReport]

    init(state: DashboardState) {
        period = state.period.rawValue
        periodStart = state.period.start(now: state.now)
        grouping = state.grouping.rawValue
        generatedAt = state.now
        providers = state.providers.map { provider in
            let snapshot = state.snapshots[provider] ?? UsageSnapshot()
            let credits = provider == .codex ? state.codexResetCredits : nil
            return ProviderReport(
                id: provider.rawValue, name: provider.name, endpoint: provider.endpointName,
                tokens: Tokens(snapshot.tokens), estimatedCost: Cost(snapshot.estimatedCost),
                limits: (snapshot.limits?.timedWindows ?? []).map {
                    Limit(id: $0.id, title: $0.title, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt,
                          observedAt: $0.observedAt, expired: $0.expired(at: state.now))
                },
                breakdown: snapshot.breakdown(by: state.grouping).map {
                    Row(model: $0.id.model, effort: $0.id.effort, tool: $0.id.tool?.rawValue,
                        tokens: Tokens($0.tokens), cost: Cost($0.cost))
                },
                resetCredits: credits.map {
                    ResetCredits(remaining: $0.remainingCount(at: state.now), nextExpiry: $0.nextExpiry(at: state.now))
                },
                lastActivity: snapshot.lastActivity, files: snapshot.files, issues: snapshot.issues.map(issueText))
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}
