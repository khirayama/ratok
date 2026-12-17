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
        struct Credit: Encodable {
            var id: String
            var title: String?
            var expiresAt: Date?
        }
        var remaining: Int
        var nextExpiry: Date?
        var observedAt: Date
        var credits: [Credit]
    }
    struct ProviderReport: Encodable {
        var id, name, endpoint: String
        var tokens: Tokens
        var estimatedCost: Cost
        var limits: [Limit]
        var limitPlan: String?
        var breakdown: [Row]
        var groups: [Row]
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
            let groups = snapshot.usageByGroup.map { group, tokens in
                Row(model: group.model, effort: group.effort, tool: group.tool?.rawValue,
                    tokens: Tokens(tokens),
                    cost: Cost(APIPricing.estimate(model: group.model, tokens: tokens, endpoint: provider)))
            }.sorted {
                if $0.tokens.total != $1.tokens.total { return $0.tokens.total > $1.tokens.total }
                if $0.tool != $1.tool { return ($0.tool ?? "") < ($1.tool ?? "") }
                if $0.model != $1.model { return ($0.model ?? "") < ($1.model ?? "") }
                return ($0.effort ?? "") < ($1.effort ?? "")
            }
            return ProviderReport(
                id: provider.rawValue, name: provider.name, endpoint: provider.endpointName,
                tokens: Tokens(snapshot.tokens), estimatedCost: Cost(snapshot.estimatedCost),
                limits: (snapshot.limits?.timedWindows ?? []).map {
                    Limit(id: $0.id, title: $0.title, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt,
                          observedAt: $0.observedAt, expired: $0.expired(at: state.now))
                },
                limitPlan: snapshot.limits?.plan,
                breakdown: snapshot.breakdown(by: state.grouping).map {
                    Row(model: $0.id.model, effort: $0.id.effort, tool: $0.id.tool?.rawValue,
                        tokens: Tokens($0.tokens), cost: Cost($0.cost))
                },
                groups: groups,
                resetCredits: credits.map {
                    ResetCredits(
                        remaining: $0.remainingCount(at: state.now),
                        nextExpiry: $0.nextExpiry(at: state.now),
                        observedAt: $0.observedAt,
                        credits: $0.credits.map {
                            ResetCredits.Credit(id: $0.id, title: $0.title, expiresAt: $0.expiresAt)
                        }
                    )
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
