import Foundation
import UsageCore

enum MenuBarPercentageMode: String {
    case remaining, used
}

/// The menu bar's text and tooltip, worked out from settings and figures alone so it can be
/// checked without the app running.
struct MenuBarFormatter {
    var language: AppLanguage
    var percentageMode: MenuBarPercentageMode
    var showsPercentSign: Bool
    var includesCache: Bool
    /// The period the menu bar's cost and token figures cover.
    var period: UsagePeriod
    var now: Date
    var settings: [Provider: ProviderSettings]
    var limits: [Provider: LimitSnapshot]
    /// Figures for `period`; a missing provider is still being counted.
    var usage: [Provider: UsageSnapshot]

    private func settings(for provider: Provider) -> ProviderSettings { settings[provider] ?? ProviderSettings() }

    private func percentage(for window: LimitWindow?) -> Double? {
        window?.menuBarPercentage(remaining: percentageMode == .remaining, at: now)
    }

    func percentageText(for window: LimitWindow?) -> String {
        guard let percentage = percentage(for: window) else { return "—" }
        return String(format: "%.0f%%", percentage.rounded())
    }

    /// Windows chosen for the menu bar; nil marks one the provider has not reported yet.
    func windows(for provider: Provider) -> [LimitWindow?] {
        let kinds = settings(for: provider).limitWindows
        return limits[provider]?.menuBarWindows(for: kinds) ?? kinds.map { _ in nil }
    }

    func limitValue(for provider: Provider) -> String {
        let percentages = windows(for: provider).map { window in window.flatMap { percentage(for: $0) } }
        guard percentages.contains(where: { $0 != nil }) else { return "—" }
        // One trailing % covers every window: "42/80%" instead of "42%/80%".
        return percentages.map { $0.map { String(format: "%.0f", $0.rounded()) } ?? "—" }
            .joined(separator: "/") + (showsPercentSign ? "%" : "")
    }

    func values(for provider: Provider) -> [String] {
        let settings = settings(for: provider)
        var values: [String] = []
        if !settings.limitWindows.isEmpty { values.append(limitValue(for: provider)) }
        let usage = usage[provider]
        if settings.showsCost { values.append(usage.map { costText($0.estimatedCost) } ?? "—") }
        if settings.showsTokens { values.append(usage.map { compact(tokenCount($0.tokens)) } ?? "—") }
        return values
    }

    private func tokenCount(_ tokens: TokenUsage) -> Int {
        includesCache ? tokens.total : tokens.uncachedTotal
    }

    private func costText(_ cost: CostEstimate) -> String {
        guard let amount = cost.amountUSD else { return "—" }
        // Cents only add width once the amount reaches two digits.
        guard amount >= 10 else { return cost.displayText }
        let dollars = amount.formatted(.currency(code: "USD").precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))
        return dollars + (cost.isPartial ? "*" : "")
    }

    func help(for provider: Provider) -> String {
        let settings = settings(for: provider)
        var lines = settings.limitWindows.isEmpty ? [] : [limitHelp(for: provider)]
        if settings.showsUsage { lines.append(usageHelp(for: provider)) }
        return lines.isEmpty ? provider.name : lines.joined(separator: "\n")
    }

    private func usageHelp(for provider: Provider) -> String {
        let period = periodTitle(self.period, language: language)
        guard let usage = usage[provider] else {
            return localized("\(provider.name): \(period)の使用量を集計中", "\(provider.name): loading usage for \(period)", language: language)
        }
        let settings = settings(for: provider)
        var parts: [String] = []
        if settings.showsCost {
            let cost = usage.estimatedCost
            let text = cost.amountUSD == nil && language == .english ? "Unpriced" : cost.displayText
            parts.append(localized("API換算 推定コスト \(text)", "estimated API cost \(text)", language: language))
        }
        if settings.showsTokens {
            let tokens = usage.tokens
            let count = tokenCount(tokens).formatted()
            let input = (includesCache ? tokens.input : tokens.uncachedInput).formatted()
            let cache = includesCache
                ? localized("キャッシュ込み", "including cache", language: language)
                : localized("キャッシュ除く", "excluding cache", language: language)
            parts.append(localized("トークン \(count)（入力 \(input) · 出力 \(tokens.output.formatted())、\(cache)）",
                                   "\(count) tokens (input \(input) · output \(tokens.output.formatted()), \(cache))",
                                   language: language))
        }
        return localized("\(provider.name): \(period)の\(parts.joined(separator: "、"))",
                         "\(provider.name): \(period) \(parts.joined(separator: ", "))", language: language)
    }

    private func limitHelp(for provider: Provider) -> String {
        let windows = windows(for: provider)
        guard windows.contains(where: { $0 != nil }) else {
            return localized("\(provider.name): 制限未取得", "\(provider.name): limits unavailable", language: language)
        }
        let kinds = settings(for: provider).limitWindows
        // A plan that reports none of the selected windows falls back to its usual window. That
        // window is not one of the selected kinds, so it is described by its own title instead of
        // being paired with a kind it does not represent.
        guard windows.count == kinds.count else {
            return windows.compactMap { $0 }.map { windowHelp(for: provider, window: $0) }.joined(separator: "\n")
        }
        return zip(kinds, windows).map { kind, window in
            guard let window else {
                let title = limitKindTitle(kind, language: language)
                return localized("\(provider.name): \(title)枠は未取得", "\(provider.name): \(title) unavailable", language: language)
            }
            return windowHelp(for: provider, window: window)
        }.joined(separator: "\n")
    }

    private func windowHelp(for provider: Provider, window: LimitWindow) -> String {
        let title = localizedWindowTitle(window, language: language)
        // The dashboard marks a past reset as "waiting for refresh"; the tooltip must not claim
        // the last figure is current.
        if window.expired(at: now) {
            return localized("\(provider.name): \(title)枠は再取得待ち", "\(provider.name): \(title) waiting for refresh", language: language)
        }
        let value = percentageText(for: window)
        if percentageMode == .used {
            return localized("\(provider.name): \(title)枠の使用量（最終取得） \(value)",
                             "\(provider.name): \(title) used at last fetch \(value)", language: language)
        }
        if provider == .claude {
            return localized("\(provider.name): \(title)枠の最終取得残量 \(value)",
                             "\(provider.name): \(title) remaining at last fetch \(value)", language: language)
        }
        return localized("\(provider.name): \(title)枠の残量 \(value)", "\(provider.name): \(title) remaining \(value)", language: language)
    }
}
