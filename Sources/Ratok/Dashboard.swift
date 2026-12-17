import AppKit
import SwiftUI
import UsageCore

struct Dashboard: View {
    @Bindable var store: UsageStore
    @ObservedObject var updates: AppUpdater
    /// The menu bar popover closes once Settings opens; the preview window stays.
    var dismissesOnSettings = true
    @Environment(\.dismiss) private var dismiss
    @State private var editingOpenCodeGoKey = false
    /// One card's share of the width; it grows with the text size so figures and labels still fit.
    @ScaledMetric(relativeTo: .body) private var columnWidth: CGFloat = 330
    /// Up to three providers stay in one row; four or more wrap into a two-column grid.
    private var dashboardWidth: CGFloat { columnWidth * (store.visibleProviders.count == 3 ? 3 : 2) }
    private var providerRows: [[Provider]] {
        let providers = store.visibleProviders
        guard providers.count >= 4 else { return providers.isEmpty ? [] : [providers] }
        return stride(from: 0, to: providers.count, by: 2).map {
            Array(providers[$0..<min($0 + 2, providers.count)])
        }
    }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ratok").scaledFont(18, relativeTo: .title2, weight: .semibold, design: .rounded)
                    Text(localized("ChatGPT・Claude・OpenCode Go・Geminiの使用状況", "ChatGPT, Claude, OpenCode Go, and Gemini usage", language: store.language)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { Task { await store.refresh(manual: true) } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
                }.buttonStyle(.borderless).disabled(store.refreshing)
                    .accessibilityLabel(localized("使用状況を更新", "Refresh usage", language: store.language))
                    .help(localized("使用状況を更新", "Refresh usage", language: store.language))
            }
            if !store.visibleProviders.isEmpty {
                Picker(localized("集計期間", "Period", language: store.language), selection: $store.period) {
                    ForEach(UsagePeriod.allCases) { Text(periodTitle($0, language: store.language)).tag($0) }
                }.pickerStyle(.segmented)
                    .onChange(of: store.period) { Task { await store.refresh() } }
                Picker(localized("トークン内訳", "Token breakdown", language: store.language), selection: $store.grouping) {
                    ForEach(UsageGrouping.allCases) { Text(groupingTitle($0, language: store.language)).tag($0) }
                }.pickerStyle(.segmented)
            }
            if !store.visibleProviders.isEmpty {
                VStack(spacing: 10) {
                    ForEach(Array(providerRows.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(row) { provider in
                                if provider == .openCodeGo {
                                    OpenCodeGoCard(store: store, editing: $editingOpenCodeGoKey,
                                                   period: store.period, grouping: store.grouping)
                                } else {
                                    ProviderCard(provider: provider, snapshot: store.snapshots[provider],
                                                 awaitingUsage: store.awaitingProviders.contains(provider),
                                                 liveUsage: store.countingUsage,
                                                 period: store.period, grouping: store.grouping, language: store.language, bridgeInstalled: store.bridgeInstalled,
                                                 claudeTokenExpired: provider == .claude && store.showsClaudeTokenExpiredNotice,
                                                 claudeTokenRenewing: provider == .claude && store.claudeTokenRenewing,
                                                 claudeTokenRenewError: provider == .claude ? store.claudeTokenRenewError : nil,
                                                 resetCredits: provider == .codex ? store.codexResetCredits : nil,
                                                 connect: store.toggleBridge,
                                                 renewClaudeToken: store.renewClaudeTokenManually)
                                }
                            }
                        }
                    }
                }
            }
            if store.visibleProviders.isEmpty {
                VStack(spacing: 8) {
                    Text(localized("表示するプロバイダーを選んでください。", "Choose at least one provider to show.", language: store.language))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(localized("設定を開く…", "Open Settings…", language: store.language), action: openSettings)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
            }
            if let error = store.error { Text(error).font(.caption).foregroundStyle(.red) }
            Text(store.enabledRemoteHosts.isEmpty
                 ? localized("トークンはこのMacのログから集計（入力はキャッシュ込み）。Claude・ChatGPT・Geminiの制限はアカウント全体の最終取得値、OpenCode GoはAPIから取得します。", "Tokens are counted from logs on this Mac (input includes cache). Claude, ChatGPT, and Gemini limits show the latest account-wide values; OpenCode Go reads account-wide usage from its API.", language: store.language)
                 : localized("トークンはこのMacと有効なリモートMacのログを合算（入力はキャッシュ込み）。Claude・ChatGPT・Geminiの制限は最新の取得値、OpenCode GoはAPIから取得します。", "Tokens combine logs from this Mac and enabled remote Macs (input includes cache). Claude, ChatGPT, and Gemini limits show the latest values; OpenCode Go reads account-wide usage from its API.", language: store.language))
                .scaledFont(10).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            if !store.enabledRemoteHosts.isEmpty {
                RemoteSyncFooterRow(hosts: store.enabledRemoteHosts, statuses: store.remoteStatuses, language: store.language)
            }
            if !store.visibleProviders.isEmpty {
                Text(localized("推定コストはAPI標準単価での換算額（USD）。サブスクの請求額とは異なります。", "Estimated cost uses standard API rates (USD); it is not your subscription bill.", language: store.language))
                    .scaledFont(10).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .help(pricingAssumptions(language: store.language))
            }
            HStack {
                if store.refreshing {
                    ProgressView().controlSize(.mini)
                    Text(localized("集計中…", "Loading usage…", language: store.language)).font(.caption).foregroundStyle(.secondary)
                } else if let updated = store.updatedAt {
                    Text(localized("更新 \(updated.formatted(.dateTime.hour().minute().locale(store.language.locale))) · 30秒ごと", "Updated \(updated.formatted(.dateTime.hour().minute().locale(store.language.locale))) · every 30 sec", language: store.language))
                        .scaledFont(10).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button(localized("設定…", "Settings…", language: store.language), action: openSettings)
                        .keyboardShortcut(",")
                    Button(localized("アップデートを確認…", "Check for Updates…", language: store.language), action: updates.checkForUpdates)
                        .disabled(!updates.canCheckForUpdates)
                    Divider()
                    Button(localized("Ratokを終了", "Quit Ratok", language: store.language)) { NSApplication.shared.terminate(nil) }
                        .keyboardShortcut("q")
                } label: {
                    Image(systemName: "gearshape")
                        .accessibilityLabel(localized("メニュー", "Menu", language: store.language))
                }.menuStyle(.borderlessButton).fixedSize()
                    // The menu keeps the item titles it was built with; a new identity rebuilds it in the new language.
                    .id(store.language)
            }
        }
        .padding(14).frame(width: dashboardWidth)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.locale, store.language.locale)
    }

    private func openSettings() {
        SettingsWindowController.shared.show(store: store, updates: updates)
        if dismissesOnSettings { dismiss() }
    }
}

private struct ProviderCard: View {
    let provider: Provider
    let snapshot: UsageSnapshot?
    /// No figures for the selected period yet; limits may still be shown.
    let awaitingUsage: Bool
    /// The scan is still refining the figures shown.
    let liveUsage: Bool
    let period: UsagePeriod
    let grouping: UsageGrouping
    let language: AppLanguage
    let bridgeInstalled: Bool
    let claudeTokenExpired: Bool
    let claudeTokenRenewing: Bool
    let claudeTokenRenewError: String?
    let resetCredits: ResetCreditSnapshot?
    let connect: () -> Void
    let renewClaudeToken: () -> Void
    private var accent: Color {
        switch provider {
        case .claude: Color(red: 0.78, green: 0.43, blue: 0.29)
        case .codex: Color(red: 0.20, green: 0.58, blue: 0.47)
        case .antigravity: Color(red: 0.20, green: 0.48, blue: 0.96)
        case .openCodeGo: Color(red: 0.45, green: 0.42, blue: 0.68)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProviderHeader(provider: provider, accent: accent, period: period, language: language,
                           counting: liveUsage, plan: snapshot?.limits?.plan)
            if let snapshot {
                if awaitingUsage {
                    // Limits below stay visible; only the figures for the selected period are unknown.
                    PendingUsageSection(period: period, language: language)
                } else {
                    TokenUsageSection(snapshot: snapshot, grouping: grouping, language: language, accent: accent,
                                      pricingSource: URL(string: APIPricing.source(for: provider)),
                                      pricingDate: APIPricing.verifiedOn(for: provider))
                }
                Divider()
                LimitsHeader(observedAt: snapshot.limits?.observedAt, language: language)
                if let limits = snapshot.limits, !limits.windows.isEmpty {
                    ForEach(limits.windows) { window in
                        LimitRow(window: window, accent: accent, language: language, newestFetch: limits.observedAt)
                    }
                    if claudeTokenExpired {
                        ClaudeTokenExpiredNotice(language: language, renewing: claudeTokenRenewing,
                                                 error: claudeTokenRenewError, renew: renewClaudeToken)
                    } else if Date().timeIntervalSince(limits.observedAt) > 600 {
                        Text(localized("過去の取得値です。\(provider.name)の利用時に更新されます。", "This value is from an earlier fetch. It updates when you use \(provider.name).", language: language))
                            .scaledFont(10).foregroundStyle(.secondary)
                    }
                } else if provider == .claude {
                    VStack(alignment: .leading, spacing: 6) {
                        if claudeTokenExpired {
                            ClaudeTokenExpiredNotice(language: language, renewing: claudeTokenRenewing,
                                                     error: claudeTokenRenewError, renew: renewClaudeToken)
                        }
                        Text(bridgeInstalled
                             ? localized("接続済み。Claude Codeで次の応答が返ると制限を表示します。プランによっては提供されません。", "Connected. Limits appear after Claude Code's next response; availability depends on your plan.", language: language)
                             : localized("Claude Codeのstatus lineと接続すると、5時間・週間の制限を表示できます。既存の表示は引き継ぎます。", "Connect to the Claude Code status line to show 5-hour and weekly limits. Your existing status line is preserved.", language: language))
                            .font(.caption).foregroundStyle(.secondary)
                        if !bridgeInstalled {
                            Button(localized("Claude Codeと接続", "Connect Claude Code", language: language), action: connect).controlSize(.small)
                        }
                    }
                } else if provider == .antigravity {
                    Text(localized("Antigravity CLI（agy）から取得した制限を表示します。Gemini枠とClaude & GPT枠を分けて表示します。", "Shows limits from the Antigravity CLI (agy). Gemini and Claude & GPT pools appear separately.", language: language))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(localized("ChatGPT（Codex CLI）のログとapp serverから取得した制限を表示します。追加枠やLuna Reserveは別枠で表示します。", "Shows limits from ChatGPT (Codex CLI) logs and the Codex app server. Extra usage and Luna Reserve appear separately.", language: language))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let resetCredits { ResetCreditRow(credits: resetCredits, language: language) }
                if provider == .claude, let usage = URL(string: "https://claude.ai/settings/usage") {
                    // Claude Code offers no way to read banked resets yet; point to where they can be checked.
                    HStack {
                        Text(localized("リセット権", "Banked resets", language: language)).font(.caption)
                        Spacer()
                        Link(localized("claude.aiで確認", "Check on claude.ai", language: language), destination: usage)
                            .scaledFont(11, relativeTo: .subheadline)
                    }
                }
                ForEach(snapshot.issues, id: \.self) { Text(localizedIssue($0, language: language)).font(.caption).foregroundStyle(.orange) }
                if !awaitingUsage, !liveUsage, snapshot.files == 0, snapshot.issues.isEmpty {
                    Text(localized("この期間の利用ログはありません。", "No usage logs for this period.", language: language)).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(localized("ローカルログを集計中…", "Reading local logs…", language: language)).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.055)))
    }
}

/// The provider's icon, name, plan, and the period the figures cover.
private struct ClaudeTokenExpiredNotice: View {
    let language: AppLanguage
    let renewing: Bool
    let error: String?
    let renew: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(localized("Claude Codeの認証トークンが期限切れです。Claude Codeを起動すると制限の自動取得が再開します。", "Claude Code's auth token has expired. Launch Claude Code to resume automatic limit refreshes.", language: language))
                .font(.caption).foregroundStyle(.orange)
            if renewing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(localized("トークンを更新中…", "Renewing token…", language: language))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button(localized("Claude CLIで更新", "Renew via Claude CLI", language: language), action: renew)
                    .controlSize(.small)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }
}

private struct RemoteSyncFooterRow: View {
    let hosts: [RemoteHost]
    let statuses: [UUID: RemoteSyncStatus]
    let language: AppLanguage

    var body: some View {
        HStack(spacing: 8) {
            Text(localized("リモート:", "Remote:", language: language))
                .scaledFont(10, weight: .medium).foregroundStyle(.secondary)
            ForEach(hosts) { host in
                let status = statuses[host.id] ?? .idle
                Text("\(host.host) (\(label(for: status)))")
                    .scaledFont(10)
                    .foregroundStyle(isFailure(status) ? Color.orange : Color.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func isFailure(_ status: RemoteSyncStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func label(for status: RemoteSyncStatus) -> String {
        switch status {
        case .idle: localized("待機中", "Waiting", language: language)
        case .syncing: localized("同期中", "Syncing", language: language)
        case .connected(let date): date.formatted(.dateTime.hour().minute().locale(language.locale))
        case .failed(let failure):
            switch failure {
            case .invalidHost: localized("ホスト無効", "Invalid host", language: language)
            case .commandNotFound: localized("ratok未検出", "ratok missing", language: language)
            case .connectionFailed: localized("接続失敗", "Failed", language: language)
            case .timedOut: localized("タイムアウト", "Timed out", language: language)
            case .invalidResponse: localized("応答エラー", "Bad response", language: language)
            }
        }
    }
}

private struct ProviderHeader: View {
    let provider: Provider
    let accent: Color
    let period: UsagePeriod
    let language: AppLanguage
    let counting: Bool
    var plan: String?

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: provider.markImage).renderingMode(.template)
                .resizable().scaledToFit().foregroundStyle(accent)
                .frame(width: 29, height: 29).background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(provider.name).scaledFont(14, relativeTo: .headline, weight: .semibold)
                Text(provider.endpointName).scaledFont(9).foregroundStyle(.secondary)
            }
            Spacer()
            if let plan { Text(plan.capitalized).font(.caption).foregroundStyle(.secondary) }
            if counting {
                ProgressView().controlSize(.mini)
                    .help(localized("集計中…", "Counting…", language: language))
            }
            Text(periodTitle(period, language: language)).scaledFont(10).foregroundStyle(.secondary)
        }
    }
}

private struct LimitsHeader: View {
    let observedAt: Date?
    let language: AppLanguage
    var body: some View {
        HStack {
            Text(localized("サブスクリプション制限", "Subscription limits", language: language))
                .scaledFont(10, weight: .medium).foregroundStyle(.secondary)
            Spacer()
            if let observedAt {
                HStack(spacing: 3) {
                    Text(localized("取得", "Fetched", language: language))
                    Text(observedAt, style: .relative)
                }.scaledFont(10).foregroundStyle(.secondary)
                    .help(localized("取得: \(observedAt.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))", "Fetched: \(observedAt.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))", language: language))
            }
        }
    }
}

private struct TokenUsageSection: View {
    let snapshot: UsageSnapshot
    let grouping: UsageGrouping
    let language: AppLanguage
    let accent: Color
    let pricingSource: URL?
    let pricingDate: String
    var body: some View {
        let cost = snapshot.estimatedCost
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                TokenMetric(title: localized("入力トークン", "Input tokens", language: language), value: snapshot.tokens.input, color: accent)
                Spacer()
                TokenMetric(title: localized("出力トークン", "Output tokens", language: language), value: snapshot.tokens.output, color: .primary)
            }
            HStack {
                Text(localized("キャッシュ読込 \(compact(snapshot.tokens.cacheRead))", "Cache read \(compact(snapshot.tokens.cacheRead))", language: language))
                Spacer()
                Text(localized("書込 \(compact(snapshot.tokens.cacheWrite))", "write \(compact(snapshot.tokens.cacheWrite))", language: language))
            }.scaledFont(10).foregroundStyle(.secondary)
            HStack {
                Text(localized("API換算 推定コスト", "Estimated API cost", language: language)).scaledFont(10).foregroundStyle(.secondary)
                Spacer()
                Text(costText(cost, language: language)).scaledFont(16, relativeTo: .title3, weight: .semibold, design: .rounded).monospacedDigit()
            }.help(pricingAssumptions(language: language))
            Text("\(cost.amountUSD == nil ? localized("未計算", "Not priced", language: language) : localized("* 一部のみ", "* Partial", language: language)) · \(compact(cost.unpricedTokens)) \(localized("tokensは単価未対応", "tokens not priced", language: language))")
                .scaledFont(9).foregroundStyle(.secondary)
                .opacity(cost.isPartial ? 1 : 0)
            UsageBreakdownTable(rows: snapshot.breakdown(by: grouping), grouping: grouping, language: language)
            if let pricingSource {
                Link(localized("料金表 · \(pricingDate)確認", "Rates · verified \(pricingDate)", language: language), destination: pricingSource)
                    .scaledFont(9)
            }
        }
    }
}

private struct PendingUsageSection: View {
    let period: UsagePeriod
    let language: AppLanguage
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 250
    var body: some View {
        VStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(localized("\(periodTitle(period, language: language))の利用を集計中…",
                           "Counting usage for \(periodTitle(period, language: language))…",
                           language: language))
                .font(.caption).foregroundStyle(.secondary)
        }
        // Hold the token section's height so switching periods does not resize the window.
        .frame(maxWidth: .infinity, minHeight: height, alignment: .center)
    }
}

private struct OpenCodeGoCard: View {
    @Bindable var store: UsageStore
    @Binding var editing: Bool
    let period: UsagePeriod
    let grouping: UsageGrouping
    private var accent: Color { Color(red: 0.45, green: 0.42, blue: 0.68) }
    private var snapshot: UsageSnapshot? { store.snapshots[.openCodeGo] }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProviderHeader(provider: .openCodeGo, accent: accent, period: period,
                           language: store.language, counting: store.countingUsage)
            if let snapshot {
                if store.awaitingProviders.contains(.openCodeGo) {
                    PendingUsageSection(period: period, language: store.language)
                } else {
                    TokenUsageSection(snapshot: snapshot, grouping: grouping, language: store.language, accent: accent,
                                      pricingSource: URL(string: APIPricing.source(for: .openCodeGo)),
                                      pricingDate: APIPricing.goVerifiedOn)
                    if !store.countingUsage, snapshot.files == 0, snapshot.tokens.total == 0, snapshot.issues.isEmpty {
                        Text(localized("この期間のOpenCode Go経由の利用ログはありません。", "No OpenCode Go usage logs for this period.", language: store.language))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(localized("ローカルログを集計中…", "Reading local logs…", language: store.language)).font(.caption).foregroundStyle(.secondary) }
            }
            Divider()
            LimitsHeader(observedAt: snapshot?.limits?.observedAt, language: store.language)
            if editing {
                OpenCodeGoKeyEditor(store: store) { editing = false }
            } else if !store.openCodeGoKeyConfigured {
                if store.openCodeGoCheckingCredential {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(localized("APIキーを確認中…", "Checking for an API key…", language: store.language))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(localized("OpenCode GoのAPIキーを設定すると、5時間・週間・月間の利用状況を表示します。", "Set an OpenCode Go API key to show 5-hour, weekly, and monthly usage.", language: store.language))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(localized("APIキーを設定…", "Set API key…", language: store.language)) { editing = true }
                        .controlSize(.small)
                }
            } else if let snapshot = snapshot {
                if let limits = snapshot.limits, !limits.windows.isEmpty {
                    ForEach(limits.windows) { window in
                        LimitRow(window: window, accent: accent, language: store.language, newestFetch: limits.observedAt)
                    }
                } else if store.openCodeGoRefreshing {
                    HStack { ProgressView().controlSize(.small); Text(localized("制限を取得中…", "Loading limits…", language: store.language)).font(.caption).foregroundStyle(.secondary) }
                } else if snapshot.issues.isEmpty {
                    Text(localized("制限はまだ取得できていません。", "Limits have not been loaded yet.", language: store.language))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(snapshot.issues, id: \.self) { issue in
                    Text(localizedIssue(issue, language: store.language)).font(.caption).foregroundStyle(.orange)
                }
                if store.openCodeGoStatus == .unauthorized {
                    Button(localized("APIキーを変更…", "Change API key…", language: store.language)) { editing = true }
                        .controlSize(.small)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(localized("制限を取得中…", "Loading limits…", language: store.language)).font(.caption).foregroundStyle(.secondary) }
            }
            if !editing {
                VStack(alignment: .leading, spacing: 4) {
                    Text(localized("トークンはこのMacのClaude Code・Codexログから、制限はOpenCode Goのアカウント全体から取得します。", "Tokens come from Claude Code and Codex logs on this Mac; limits are account-wide OpenCode Go values.", language: store.language))
                        .scaledFont(9).foregroundStyle(.secondary)
                    if let console = URL(string: "https://opencode.ai/console/go") {
                        Link(localized("Consoleで確認", "Open Console", language: store.language), destination: console)
                            .scaledFont(9)
                    }
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.055)))
    }
}

/// Pasting a key for OpenCode Go, shared by the dashboard card and settings.
struct OpenCodeGoKeyEditor: View {
    let store: UsageStore
    let onFinish: () -> Void
    @State private var draft = ""
    @State private var saveError: String?
    @FocusState private var keyFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(localized("claude-go / codex-go の oc_sk_… キーを貼り付け（Keychainに保存）", "Paste the oc_sk_… key used by claude-go / codex-go (stored in Keychain).", language: store.language))
                .font(.caption).foregroundStyle(.secondary)
            Text(localized("現在: \(openCodeGoSourceTitle(store.openCodeGoKeySource, language: store.language))",
                           "Current: \(openCodeGoSourceTitle(store.openCodeGoKeySource, language: store.language))",
                           language: store.language))
                .scaledFont(10).foregroundStyle(.secondary)
            SecureField("oc_sk_…", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($keyFieldFocused)
                .accessibilityLabel(localized("OpenCode GoのAPIキー", "OpenCode Go API key", language: store.language))
                .onAppear { keyFieldFocused = true }
            if let saveError {
                Text(saveError).font(.caption).foregroundStyle(.red)
            }
            HStack {
                if store.openCodeGoUsesSavedKey {
                    Button(localized("削除", "Remove", language: store.language), role: .destructive) {
                        store.removeOpenCodeGoKey()
                        onFinish()
                    }
                }
                Spacer()
                Button(localized("キャンセル", "Cancel", language: store.language), action: onFinish)
                    .keyboardShortcut(.cancelAction)
                Button(localized("保存", "Save", language: store.language)) {
                    do {
                        try store.saveOpenCodeGoKey(draft)
                        onFinish()
                    } catch {
                        saveError = store.language == .japanese ? error.localizedDescription : "Could not save the API key."
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

func openCodeGoSourceTitle(_ source: OpenCodeGoKeySource?, language: AppLanguage) -> String {
    switch source {
    case .keychain: localized("Keychainに保存済み", "Saved in Keychain", language: language)
    case .environment: localized("環境変数から検出", "Detected in the environment", language: language)
    case .claudeSettings: localized("Claude設定から検出", "Detected in Claude settings", language: language)
    case .opencodeAuth: localized("OpenCodeの認証情報から検出", "Detected in OpenCode credentials", language: language)
    case nil: localized("未設定", "Not set", language: language)
    }
}

private struct UsageBreakdownTable: View {
    let rows: [UsageBreakdown]
    let grouping: UsageGrouping
    let language: AppLanguage
    // Columns and rows grow with the text size, so larger figures are not cut off.
    @ScaledMetric(relativeTo: .caption2) private var tokenColumn: CGFloat = 40
    @ScaledMetric(relativeTo: .caption2) private var costColumn: CGFloat = 64
    @ScaledMetric(relativeTo: .caption2) private var rowHeight: CGFloat = 20
    @ScaledMetric(relativeTo: .caption2) private var twoLineRowHeight: CGFloat = 30
    private let rowSpacing: CGFloat = 4
    /// Four one-line rows are visible; more scroll.
    private var listHeight: CGFloat { 4 * rowHeight + 3 * rowSpacing }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(groupingTitle(grouping, language: language)).frame(maxWidth: .infinity, alignment: .leading)
                Text(localized("入力", "Input", language: language)).frame(width: tokenColumn, alignment: .trailing)
                Text(localized("出力", "Output", language: language)).frame(width: tokenColumn, alignment: .trailing)
                Text(localized("推定USD", "Est. USD", language: language)).frame(width: costColumn, alignment: .trailing)
            }.scaledFont(10).foregroundStyle(.secondary)
            if rows.isEmpty {
                Text(localized("この期間の利用はありません。", "No usage for this period.", language: language))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(height: listHeight, alignment: .topLeading)
            } else {
                ScrollView {
                    // Only the rows in view are built: a long period can list hundreds of models.
                    LazyVStack(spacing: rowSpacing) {
                        ForEach(rows) { row in
                            HStack(spacing: 6) {
                                Text(title(row.id)).lineLimit(grouping == .toolAndModel ? 2 : 1)
                                    .truncationMode(.middle)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(compact(row.tokens.input)).frame(width: tokenColumn, alignment: .trailing)
                                Text(compact(row.tokens.output)).frame(width: tokenColumn, alignment: .trailing)
                                Text(costText(row.cost, language: language)).frame(width: costColumn, alignment: .trailing)
                            }
                            .scaledFont(10).monospacedDigit()
                            .frame(height: grouping == .toolAndModel ? twoLineRowHeight : rowHeight)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(accessibilityLabel(for: row))
                            .help(localized("\(title(row.id))\n入力: \(row.tokens.input.formatted()) · 出力: \(row.tokens.output.formatted())\nキャッシュ読込: \(row.tokens.cacheRead.formatted()) · 書込: \(row.tokens.cacheWrite.formatted())（うち1時間: \(row.tokens.cacheWrite1h.formatted())）\nAPI換算 推定コスト: \(costText(row.cost, language: language))\n単価未対応: \(row.cost.unpricedTokens.formatted()) tokens\n\(pricingAssumptions(language: language))", "\(title(row.id))\nInput: \(row.tokens.input.formatted()) · Output: \(row.tokens.output.formatted())\nCache read: \(row.tokens.cacheRead.formatted()) · write: \(row.tokens.cacheWrite.formatted()) (including one-hour: \(row.tokens.cacheWrite1h.formatted()))\nEstimated API cost: \(costText(row.cost, language: language))\nUnpriced: \(row.cost.unpricedTokens.formatted()) tokens\n\(pricingAssumptions(language: language))", language: language))
                        }
                    }
                }.frame(height: listHeight)
            }
            Text(localized("ログに記録がない項目は「不明」です。", "Items missing from logs are marked Unknown.", language: language))
                .scaledFont(9).foregroundStyle(.secondary)
                .opacity(rows.contains(where: { row in
                    let needsModel = grouping == .model || grouping == .modelAndEffort || grouping == .toolAndModel
                    let needsEffort = grouping == .effort || grouping == .modelAndEffort
                    let needsTool = grouping == .tool || grouping == .toolAndModel
                    return (needsModel && row.id.model == nil)
                        || (needsEffort && row.id.effort == nil)
                        || (needsTool && row.id.tool == nil)
                }) ? 1 : 0)
        }
    }

    private func title(_ group: UsageGroup) -> String {
        switch grouping {
        case .model: group.model ?? localized("不明", "Unknown", language: language)
        case .effort: group.effort ?? localized("不明", "Unknown", language: language)
        case .modelAndEffort: "\(group.model ?? localized("不明", "Unknown", language: language)) · \(group.effort ?? localized("不明", "Unknown", language: language))"
        case .tool: group.tool?.name ?? localized("不明", "Unknown", language: language)
        case .toolAndModel: "\(group.tool?.name ?? localized("不明", "Unknown", language: language))\n\(group.model ?? localized("不明", "Unknown", language: language))"
        }
    }

    /// The mouse tooltip carries the full figures; VoiceOver needs them in the element's label.
    private func accessibilityLabel(for row: UsageBreakdown) -> String {
        localized("\(title(row.id))、入力 \(row.tokens.input.formatted()) トークン、出力 \(row.tokens.output.formatted()) トークン、推定コスト \(costText(row.cost, language: language))",
                  "\(title(row.id)), input \(row.tokens.input.formatted()) tokens, output \(row.tokens.output.formatted()) tokens, estimated cost \(costText(row.cost, language: language))",
                  language: language)
    }
}

private struct TokenMetric: View {
    let title: String
    let value: Int
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).scaledFont(10).foregroundStyle(.secondary)
            Text(compact(value)).scaledFont(22, relativeTo: .title, weight: .semibold, design: .rounded)
                .monospacedDigit().foregroundStyle(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value.formatted())
        .help(value.formatted() + " tokens")
    }
}

private struct LimitRow: View {
    let window: LimitWindow
    let accent: Color
    let language: AppLanguage
    /// The time in the section header. A window read earlier than that says so on its own row,
    /// since the header's time does not describe it.
    let newestFetch: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let expired = window.expired(at: context.date)
            let color: Color = window.usedPercent >= 90 ? .red : window.usedPercent >= 75 ? .orange : accent
            let used = window.usedPercent.formatted(.number.precision(.fractionLength(0...1)))
            let remaining = window.lastKnownRemainingPercent?.formatted(.number.precision(.fractionLength(0...1))) ?? "—"
            VStack(spacing: 3) {
                HStack {
                    Text(localizedWindowTitle(window, language: language)).font(.caption)
                    Spacer()
                    Text(expired
                         ? localized("再取得待ち", "Waiting for refresh", language: language)
                         : localized("\(used)% 使用 · 残\(remaining)%", "\(used)% used · \(remaining)% left", language: language))
                        .scaledFont(11, relativeTo: .subheadline, weight: .medium).monospacedDigit().foregroundStyle(expired ? .secondary : color)
                }
                GeometryReader { geometry in
                    Capsule().fill(color.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule().fill(color)
                                .frame(width: geometry.size.width * (expired ? 0 : min(max(window.usedPercent, 0), 100) / 100))
                        }
                }
                .frame(height: 4)
                .opacity(expired ? 0.35 : 1)
                .accessibilityLabel(localized("\(window.title)の使用率", "\(localizedWindowTitle(window, language: language)) usage", language: language))
                .accessibilityValue(expired ? localized("再取得待ち", "Waiting for refresh", language: language) : "\(used)%")
                if let reset = window.resetsAt {
                    let resetText = reset.roundedToNearestMinute
                        .formatted(.dateTime.month().day().hour().minute().locale(language.locale))
                    HStack {
                        Text(expired
                             ? localized("リセット時刻を過ぎています", "Reset time has passed", language: language)
                             : localized("リセット \(resetText)", "Resets \(resetText)", language: language))
                        Spacer()
                        if !expired { Text(reset, style: .relative) }
                    }.scaledFont(9).foregroundStyle(.secondary)
                }
                if let observed = window.observedAt, newestFetch.timeIntervalSince(observed) > 60 {
                    HStack(spacing: 3) {
                        Text(localized("この枠の取得", "This window fetched", language: language))
                        Text(observed, style: .relative)
                        Spacer()
                    }
                    .scaledFont(9).foregroundStyle(.secondary)
                    .help(localized("取得: \(observed.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))",
                                    "Fetched: \(observed.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))",
                                    language: language))
                }
            }
        }
    }
}

private struct ResetCreditRow: View {
    let credits: ResetCreditSnapshot
    let language: AppLanguage
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let count = credits.remainingCount(at: context.date)
            let expiry = credits.nextExpiry(at: context.date)
            // Unused resets are lost at expiry, so the last three days stand out.
            let soon = expiry.map { $0.timeIntervalSince(context.date) < 3 * 86_400 } ?? false
            VStack(spacing: 3) {
                HStack {
                    Text(localized("リセット権", "Banked resets", language: language)).font(.caption)
                    Spacer()
                    Text(localized("残り\(count)回", "\(count) left", language: language))
                        .scaledFont(11, relativeTo: .subheadline, weight: .medium).monospacedDigit()
                        .foregroundStyle(count == 0 ? .secondary : soon ? Color.orange : .primary)
                }
                if count > 0, let expiry {
                    HStack {
                        Text(localized("最短の期限 \(format(expiry))", "Next expires \(format(expiry))", language: language))
                        Spacer()
                        Text(expiry, style: .relative)
                    }.scaledFont(9).foregroundStyle(soon ? Color.orange : .secondary)
                }
            }
            .help(help(at: context.date))
        }
    }

    private func format(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().hour().minute().locale(language.locale))
    }

    private func help(at now: Date) -> String {
        let rows = credits.credits.filter { $0.expiresAt.map { $0 > now } ?? true }.map { credit in
            let title = credit.title ?? localized("リセット権", "Reset", language: language)
            guard let expiry = credit.expiresAt else { return title }
            return localized("\(title) · 期限 \(format(expiry))", "\(title) · expires \(format(expiry))", language: language)
        }
        let fetched = localized("取得: \(credits.observedAt.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))。使用はChatGPT（Codex CLI）の/usageから行います。",
                                "Fetched: \(credits.observedAt.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale))). Redeem from /usage in the Codex CLI.", language: language)
        return (rows + [fetched]).joined(separator: "\n")
    }
}

private func groupingTitle(_ grouping: UsageGrouping, language: AppLanguage) -> String {
    switch grouping {
    case .model: localized("モデル別", "By model", language: language)
    case .effort: localized("effort別", "By effort", language: language)
    case .modelAndEffort: localized("モデル×effort", "Model × effort", language: language)
    case .tool: localized("ツール別", "By tool", language: language)
    case .toolAndModel: localized("ツール×モデル", "Tool × model", language: language)
    }
}

private func costText(_ cost: CostEstimate, language: AppLanguage) -> String {
    if cost.amountUSD == nil && language == .english { return "Unpriced" }
    return cost.displayText
}

private func localizedIssue(_ issue: UsageIssue, language: AppLanguage) -> String {
    switch issue {
    case .noUsageLogs(let providerName):
        localized("利用ログがありません。\(providerName)を利用すると表示されます。",
                  "No usage logs yet. They appear once you use \(providerName).", language: language)
    case .unreadableLogFolder:
        localized("利用ログのフォルダを読み取れません。", "The usage log folder could not be read.", language: language)
    case .unreadableLogs:
        localized("一部のログにアクセスできません。", "Some logs could not be accessed.", language: language)
    case .unreadableFolders:
        localized("一部のフォルダにアクセスできません。", "Some folders could not be accessed.", language: language)
    case .malformedLogLines:
        localized("一部の利用ログを読み取れませんでした。", "Some usage logs could not be read.", language: language)
    case .openCodeGoInvalidKey:
        localized("OpenCode GoのAPIキーが無効です。", "The OpenCode Go API key is invalid.", language: language)
    case .openCodeGoUnavailable:
        localized("OpenCode Goの利用状況を取得できませんでした。", "OpenCode Go usage could not be retrieved.", language: language)
    }
}

/// A design size that grows and shrinks with the macOS text size, as the text styles do, while
/// keeping the dashboard's compact sizes at the default setting.
private struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    init(size: CGFloat, relativeTo style: Font.TextStyle, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.design = design
    }
    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

extension View {
    func scaledFont(_ size: CGFloat, relativeTo style: Font.TextStyle = .caption2,
                    weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, relativeTo: style, weight: weight, design: design))
    }
}
