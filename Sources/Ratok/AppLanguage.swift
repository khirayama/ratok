import Foundation

import UsageCore

enum AppLanguage: String, CaseIterable, Identifiable {
    case japanese = "ja"
    case english = "en"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: self == .japanese ? "ja_JP" : "en_US") }
    var title: String { self == .japanese ? "日本語" : "English" }

    /// The language on a first launch: Japanese when macOS prefers Japanese, otherwise English.
    static func systemDefault(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard let first = preferredLanguages.first else { return .english }
        return Locale(identifier: first).language.languageCode == .japanese ? .japanese : .english
    }

    /// The language when none has been saved. Only a first launch follows macOS; an installation
    /// from before this choice existed was shown in Japanese and stays that way.
    static func initial(defaults: UserDefaults, system: AppLanguage) -> AppLanguage {
        hasLaunchedBefore(defaults) ? .japanese : system
    }

    /// Keys only an earlier launch writes: settings, settings from older versions, and Sparkle's own.
    private static let earlierLaunchKeys = [
        "period", "menuBarPeriod", "usageGrouping", "menuBarPercentageMode", "showsMenuBarPercentSign",
        "includeCacheInMenuBarTokens", "showChatGPT", "showClaude", "showOpenCodeGo", "showLimitsInMenuBar",
        "SUHasLaunchedBefore",
    ] + Provider.allCases.map { "providerSettings.\($0.rawValue)" }

    static func hasLaunchedBefore(_ defaults: UserDefaults) -> Bool {
        earlierLaunchKeys.contains { defaults.object(forKey: $0) != nil }
    }
}

func localized(_ japanese: String, _ english: String, language: AppLanguage) -> String {
    language == .japanese ? japanese : english
}

func localizedWindowTitle(_ window: LimitWindow, language: AppLanguage) -> String {
    guard language == .english else { return window.title }
    // The title is the reliable signal: a weekly-only Codex plan reports its weekly window as
    // `primary`, so an id-first mapping would label it "5-hour".
    switch window.title {
    case "5時間": return "5-hour"
    case "週間": return "Weekly"
    case "月間": return "Monthly"
    case "追加利用": return "Extra usage"
    default:
        if window.title.hasSuffix(" · 5時間") { return window.title.dropLast(3) + "5-hour" }
        if window.title.hasSuffix(" · 週間") { return window.title.dropLast(2) + "Weekly" }
        if window.title.hasSuffix(" · 月間") { return window.title.dropLast(2) + "Monthly" }
    }
    // An unfamiliar title is shown as it is rather than guessed from an id: a 35-minute window
    // also uses `primary`, and labelling it "5-hour" would be wrong.
    return window.title
}

func periodTitle(_ period: UsagePeriod, language: AppLanguage) -> String {
    switch period {
    case .today: localized("今日", "Today", language: language)
    case .week: localized("7日間", "7 days", language: language)
    case .month: localized("30日間", "30 days", language: language)
    case .thisMonth: localized("今月", "This month", language: language)
    }
}

func compact(_ value: Int) -> String {
    value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
}

func pricingAssumptions(language: AppLanguage) -> String {
    localized(
        APIPricing.assumptions,
        "Estimated USD at standard API rates, not subscription charges. Uses standard short-context rates; excludes Fast, long-context, and regional surcharges, Batch discounts, tool fees, and taxes. Claude usage through cloud providers is estimated at Anthropic rates. Claude cache writes are split by one-hour retention when logged; writes without a recorded retention time use the five-minute rate. Models that require dedicated image or audio usage details are excluded. Rates verified on \(APIPricing.verifiedOn); updated with app releases.",
        language: language
    )
}

func limitKindTitle(_ kind: LimitWindowKind, language: AppLanguage) -> String {
    switch kind {
    case .fiveHour: localized("5時間", "5-hour", language: language)
    case .weekly: localized("週間", "Weekly", language: language)
    case .monthly: localized("月間", "Monthly", language: language)
    }
}
