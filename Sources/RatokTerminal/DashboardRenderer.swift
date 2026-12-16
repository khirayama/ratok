import Foundation
import UsageCore

/// Everything the terminal dashboard shows at one moment.
public struct DashboardState: Sendable {
    public var providers: [Provider]
    public var period: UsagePeriod
    public var grouping: UsageGrouping
    public var showsBreakdown = true
    /// Figures per provider: log totals for the period with account limits merged in.
    public var snapshots: [Provider: UsageSnapshot] = [:]
    /// True while the token figures for `period` have not been counted yet; limits still show.
    public var countingUsage = true
    public var codexResetCredits: ResetCreditSnapshot?
    /// nil while the key lookup runs.
    public var openCodeGoKeyFound: Bool?
    public var refreshing = false
    public var updatedAt: Date?
    public var now: Date

    public init(providers: [Provider], period: UsagePeriod, grouping: UsageGrouping, now: Date) {
        self.providers = providers; self.period = period; self.grouping = grouping; self.now = now
    }
}

/// Turns a dashboard state into terminal lines. Pure, so the layout can be checked in tests.
public struct DashboardRenderer {
    public var width: Int
    /// Rows per breakdown; nil shows them all.
    public var breakdownLimit: Int?
    public var calendar: Calendar
    public var timeZone: TimeZone

    public init(width: Int, breakdownLimit: Int? = nil, calendar: Calendar = .current, timeZone: TimeZone = .current) {
        self.width = max(width, 40); self.breakdownLimit = breakdownLimit
        self.calendar = calendar; self.timeZone = timeZone
    }

    /// The title row: app name, the periods with the selected one marked, and the time of the figures.
    public func header(_ state: DashboardState) -> StyledLine {
        var line = StyledLine([Span(" Ratok ", .bold)])
        for period in UsagePeriod.allCases {
            line = line + Span(" ")
            line = line + (period == state.period ? Span(" \(periodTitle(period)) ", .reverse + .bold)
                                                  : Span(" \(periodTitle(period)) ", .dim))
        }
        var parts: [String] = []
        if let updatedAt = state.updatedAt { parts.append("更新 \(format(updatedAt, "HH:mm:ss"))") }
        if state.refreshing || state.updatedAt == nil { parts.append("取得中…") }
        let status = "  " + parts.joined(separator: " · ") + " "
        let gap = width - line.width - displayWidth(status)
        if gap > 0 { line = line + Span(String(repeating: " ", count: gap)) }
        return (line + Span(status, .dim)).truncated(to: width)
    }

    /// Every provider's section, separated by blank lines.
    public func body(_ state: DashboardState) -> [StyledLine] {
        var lines: [StyledLine] = []
        for provider in state.providers {
            if !lines.isEmpty { lines.append("") }
            lines += section(provider, state: state)
        }
        return lines.map { $0.truncated(to: width) }
    }

    func section(_ provider: Provider, state: DashboardState) -> [StyledLine] {
        let snapshot = state.snapshots[provider]
        let accent = accentStyle(provider)
        var title = StyledLine([Span("● ", accent), Span(provider.name, .bold + accent), Span("  \(provider.endpointName)", .dim)])
        if !state.countingUsage, let snapshot {
            let cost = Span("推定 \(snapshot.estimatedCost.displayText) ", .bold)
            let gap = width - title.width - displayWidth(cost.text)
            if gap > 0 { title = title + Span(String(repeating: " ", count: gap)) + cost }
        }
        var lines = [title]
        lines += limitLines(provider, snapshot: snapshot, state: state)
        if provider == .codex, let credits = state.codexResetCredits {
            lines.append(resetCreditLine(credits, now: state.now))
        }
        lines.append(tokenLine(snapshot, counting: state.countingUsage))
        if state.showsBreakdown, !state.countingUsage, let snapshot {
            lines += breakdownLines(snapshot, grouping: state.grouping)
        }
        for issue in snapshot?.issues ?? [] {
            lines.append(StyledLine([Span("  ! ", .yellow), Span(issueText(issue), .dim)]))
        }
        return lines
    }

    // MARK: Limits

    func limitLines(_ provider: Provider, snapshot: UsageSnapshot?, state: DashboardState) -> [StyledLine] {
        let windows = snapshot?.limits?.timedWindows ?? []
        guard !windows.isEmpty else {
            let text: String
            if provider == .openCodeGo, state.openCodeGoKeyFound == false {
                text = "APIキーが見つかりません（Ratokの設定で登録できます）"
            } else if state.refreshing || state.updatedAt == nil {
                text = "制限を取得中…"
            } else {
                text = provider == .claude ? "制限は未取得です（Ratokの設定でClaude Codeと接続できます）" : "制限は未取得です"
            }
            return [StyledLine([Span("  " + text, .dim)])]
        }
        let titleWidth = min(windows.map { displayWidth($0.title) }.max() ?? 0, 24)
        return windows.flatMap { limitLines($0, titleWidth: titleWidth, accent: accentStyle(provider), now: state.now) }
    }

    func limitLines(_ window: LimitWindow, titleWidth: Int, accent: TextStyle, now: Date) -> [StyledLine] {
        let expired = window.expired(at: now)
        let used = min(max(window.usedPercent.isFinite ? window.usedPercent : 0, 0), 100)
        let style: TextStyle = expired ? .dim : window.usedPercent >= 90 ? .red : window.usedPercent >= 75 ? .yellow : accent
        // Room for the percentages and the reset time on the same line, at least at 100 columns.
        let barWidth = max(8, min(30, width - titleWidth - 66))
        let filled = expired ? 0 : Int((Double(barWidth) * used / 100).rounded())
        var line = StyledLine([Span("  ")]) + StyledLine([Span(window.title)]).padded(to: titleWidth) + Span("  ")
        line = line + Span(String(repeating: "█", count: filled), style)
            + Span(String(repeating: "░", count: barWidth - filled), .dim) + Span("  ")
        if expired {
            line = line + Span("再取得待ち", .dim)
        } else {
            let remaining = window.lastKnownRemainingPercent.map(percent) ?? "—"
            line = line + Span("\(percent(window.usedPercent).leftPadded(to: 5)) 使用", style) + Span(" · 残\(remaining)", .dim)
        }
        var details: [String] = []
        if let reset = window.resetsAt {
            let shown = reset.roundedToNearestMinute
            details.append(expired ? "リセット時刻を過ぎています"
                                   : "リセット \(format(shown, "M/d HH:mm"))（\(relative(shown, now: now))）")
        }
        // A window not read for a while says so, since the time in the header does not describe it.
        if let observed = window.observedAt, now.timeIntervalSince(observed) > 600 {
            details.append("取得 \(elapsed(since: observed, now: now))")
        }
        guard !details.isEmpty else { return [line] }
        let detail = Span(details.joined(separator: " · "), .dim)
        if line.width + 3 + displayWidth(detail.text) <= width { return [line + Span("   ") + detail] }
        return [line, StyledLine([Span(String(repeating: " ", count: titleWidth + 4)), detail])]
    }

    func resetCreditLine(_ credits: ResetCreditSnapshot, now: Date) -> StyledLine {
        let count = credits.remainingCount(at: now)
        let expiry = credits.nextExpiry(at: now)
        // Unused resets are lost at expiry, so the last three days stand out.
        let soon = expiry.map { $0.timeIntervalSince(now) < 3 * 86_400 } ?? false
        var line = StyledLine([Span("  リセット権 "), Span("残り\(count)回", count == 0 ? .dim : soon ? .yellow : .bold)])
        if count > 0, let expiry {
            line = line + Span(" · 最短の期限 \(format(expiry, "M/d HH:mm"))（\(relative(expiry, now: now))）", soon ? .yellow : .dim)
        }
        return line
    }

    // MARK: Tokens

    func tokenLine(_ snapshot: UsageSnapshot?, counting: Bool) -> StyledLine {
        guard !counting, let tokens = snapshot?.tokens else { return StyledLine([Span("  トークン 集計中…", .dim)]) }
        return StyledLine([
            Span("  入力 "), Span(compact(tokens.input), .bold),
            Span("  出力 "), Span(compact(tokens.output), .bold),
            Span("  キャッシュ読込 \(compact(tokens.cacheRead)) · 書込 \(compact(tokens.cacheWrite))", .dim),
        ])
    }

    func breakdownLines(_ snapshot: UsageSnapshot, grouping: UsageGrouping) -> [StyledLine] {
        let rows = snapshot.breakdown(by: grouping).filter { $0.tokens.total > 0 }
        guard !rows.isEmpty else { return [] }
        let shown = breakdownLimit.map { Array(rows.prefix($0)) } ?? rows
        let numberWidth = 8, costWidth = 11
        let nameWidth = max(12, min(40, width - 4 - numberWidth * 2 - costWidth - 6))
        func row(_ name: StyledLine, _ input: String, _ output: String, _ cost: String, _ style: TextStyle) -> StyledLine {
            StyledLine([Span("    ")]) + name.padded(to: nameWidth)
                + Span("  " + input.leftPadded(to: numberWidth) + "  " + output.leftPadded(to: numberWidth)
                       + "  " + cost.leftPadded(to: costWidth), style)
        }
        var lines = [row(StyledLine([Span(groupingTitle(grouping), .dim)]), "入力", "出力", "推定コスト", .dim)]
        for item in shown {
            lines.append(row(StyledLine([Span(groupTitle(item.id, grouping: grouping))]),
                             compact(item.tokens.input), compact(item.tokens.output), item.cost.displayText, .plain))
        }
        if shown.count < rows.count {
            lines.append(StyledLine([Span("    … 他\(rows.count - shown.count)件", .dim)]))
        }
        return lines
    }

    // MARK: Text

    func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

func periodTitle(_ period: UsagePeriod) -> String {
    switch period {
    case .today: "今日"
    case .week: "7日間"
    case .month: "30日間"
    case .thisMonth: "今月"
    }
}

func groupingTitle(_ grouping: UsageGrouping) -> String {
    switch grouping {
    case .model: "モデル別"
    case .effort: "effort別"
    case .modelAndEffort: "モデル×effort"
    case .tool: "ツール別"
    case .toolAndModel: "ツール×モデル"
    }
}

func groupTitle(_ group: UsageGroup, grouping: UsageGrouping) -> String {
    let unknown = "不明"
    return switch grouping {
    case .model: group.model ?? unknown
    case .effort: group.effort ?? unknown
    case .modelAndEffort: "\(group.model ?? unknown) · \(group.effort ?? unknown)"
    case .tool: group.tool?.name ?? unknown
    case .toolAndModel: "\(group.tool?.name ?? unknown) · \(group.model ?? unknown)"
    }
}

func issueText(_ issue: UsageIssue) -> String {
    switch issue {
    case .noUsageLogs(let providerName): "利用ログがありません。\(providerName)を利用すると表示されます。"
    case .unreadableLogFolder: "利用ログのフォルダを読み取れません。"
    case .unreadableLogs: "一部のログにアクセスできません。"
    case .unreadableFolders: "一部のフォルダにアクセスできません。"
    case .malformedLogLines: "一部の利用ログを読み取れませんでした。"
    case .openCodeGoInvalidKey: "OpenCode GoのAPIキーが無効です。"
    case .openCodeGoUnavailable: "OpenCode Goの利用状況を取得できませんでした。"
    }
}

func accentStyle(_ provider: Provider) -> TextStyle {
    switch provider {
    case .codex: TextStyle(["32"])
    case .claude: TextStyle(["38;5;173"])
    case .openCodeGo: TextStyle(["36"])
    case .antigravity: TextStyle(["34"])
    }
}

func compact(_ value: Int) -> String {
    value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
}

func percent(_ value: Double) -> String {
    guard value.isFinite else { return "—" }
    return value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + "%"
}

/// Time until `date`, to the minute: "あと2日3時間", "あと45分".
func relative(_ date: Date, now: Date) -> String {
    let minutes = max(0, Int((date.timeIntervalSince(now) / 60).rounded()))
    if minutes < 60 { return "あと\(minutes)分" }
    let hours = minutes / 60
    if hours < 24 { return minutes % 60 == 0 ? "あと\(hours)時間" : "あと\(hours)時間\(minutes % 60)分" }
    return hours % 24 == 0 ? "あと\(hours / 24)日" : "あと\(hours / 24)日\(hours % 24)時間"
}

/// Time since `date`: "15分前", "3時間前", "2日前".
func elapsed(since date: Date, now: Date) -> String {
    let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
    if minutes < 60 { return "\(minutes)分前" }
    if minutes < 24 * 60 { return "\(minutes / 60)時間前" }
    return "\(minutes / (24 * 60))日前"
}

extension String {
    func leftPadded(to columns: Int) -> String {
        let current = displayWidth(self)
        return current >= columns ? self : String(repeating: " ", count: columns - current) + self
    }
}
