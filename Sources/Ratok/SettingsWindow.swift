import AppKit
import SwiftUI
import UsageCore

/// A regular window so settings stay open while several of them are changed. The app has no Dock icon,
/// so the window is managed here and the app is brought forward when it opens.
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show(store: UsageStore, updates: AppUpdater) {
        if window == nil {
            let controller = NSHostingController(rootView: SettingsView(store: store, updates: updates))
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        updateTitle(language: store.language)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func updateTitle(language: AppLanguage) {
        window?.title = localized("Ratokの設定", "Ratok Settings", language: language)
    }
}

private enum SettingsTab: Hashable {
    case general
    case provider(Provider)
    case remote
}

struct SettingsView: View {
    @Bindable var store: UsageStore
    @ObservedObject var updates: AppUpdater
    @State private var tab = SettingsTab.general

    var body: some View {
        VStack(spacing: 0) {
            MenuBarPreview(store: store)
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
            TabView(selection: $tab) {
                GeneralSettings(store: store, updates: updates)
                    .tabItem { Text(localized("一般", "General", language: store.language)) }
                    .tag(SettingsTab.general)
                ForEach(Provider.menuBarOrder) { provider in
                    ProviderSettingsView(store: store, provider: provider)
                        .tabItem { Text(provider.name) }
                        .tag(SettingsTab.provider(provider))
                }
                RemoteSettingsView(store: store)
                    .tabItem { Text(localized("リモート", "Remote", language: store.language)) }
                    .tag(SettingsTab.remote)
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .frame(minWidth: 560, idealWidth: 560, minHeight: 560, idealHeight: 560)
        .environment(\.locale, store.language.locale)
        .onChange(of: store.language) { SettingsWindowController.shared.updateTitle(language: store.language) }
    }
}

/// The menu bar item as it looks now, so each change can be seen without looking up.
private struct MenuBarPreview: View {
    let store: UsageStore
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(localized("メニューバーのプレビュー", "Menu bar preview", language: store.language))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                // The template image takes the window's text color here, as it takes the menu bar's there.
                Image(nsImage: MenuBarLabel(store: store).image)
                    .renderingMode(.template).foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var store: UsageStore
    @ObservedObject var updates: AppUpdater
    private var language: AppLanguage { store.language }

    var body: some View {
        Form {
            Picker(localized("表示言語", "Language", language: language), selection: $store.language) {
                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
            }
            Section {
                Picker(localized("制限の割合", "Limit percentage", language: language), selection: $store.menuBarPercentageMode) {
                    Text(localized("残量", "Remaining", language: language)).tag(MenuBarPercentageMode.remaining)
                    Text(localized("使用量", "Used", language: language)).tag(MenuBarPercentageMode.used)
                }.pickerStyle(.segmented)
                Toggle(localized("割合に%記号を付ける", "Show % sign", language: language),
                       isOn: $store.showsMenuBarPercentSign)
                Picker(localized("コスト・トークンの期間", "Cost and token period", language: language), selection: $store.menuBarPeriod) {
                    ForEach(UsagePeriod.allCases) { Text(periodTitle($0, language: language)).tag($0) }
                }
                Toggle(localized("トークン量にキャッシュを含める", "Include cache in token count", language: language),
                       isOn: $store.includeCacheInMenuBarTokens)
            } header: {
                Text(localized("メニューバー（全プロバイダー共通）", "Menu bar (all providers)", language: language))
            } footer: {
                Text(localized("何を表示するかは各プロバイダーのタブで選びます。", "Choose what each provider shows in its own tab.", language: language))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(localized("コマンドラインツール", "Command-line tool", language: language)) {
                LabeledContent(localized("状態", "Status", language: language)) {
                    Text(cliStatusTitle)
                }
                HStack {
                    Text(cliFootnote)
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    switch store.cliStatus {
                    case .notInstalled:
                        Button(localized("インストール", "Install", language: language), action: store.installCLI)
                    case .installed:
                        Button(localized("削除", "Remove", language: language), role: .destructive, action: store.uninstallCLI)
                    case .pointsElsewhere:
                        Button(localized("削除", "Remove", language: language), role: .destructive, action: store.uninstallCLI)
                        Button(localized("更新", "Update", language: language), action: store.installCLI)
                    case .conflict:
                        EmptyView()
                    }
                }
                if let cliError = store.cliError {
                    Text(cliError).font(.caption).foregroundStyle(.red)
                }
            }
            Section(localized("アップデート", "Updates", language: language)) {
                Toggle(localized("アップデートを自動確認", "Automatically check for updates", language: language),
                       isOn: $updates.automaticallyChecksForUpdates)
                    .disabled(!updates.isConfigured)
                Toggle(localized("アップデートを自動インストール", "Automatically install updates", language: language),
                       isOn: $updates.automaticallyDownloadsUpdates)
                    .disabled(!updates.isConfigured)
                HStack {
                    if let message = updates.configurationMessage(for: language) {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(localized("今すぐ確認…", "Check now…", language: language), action: updates.checkForUpdates)
                        .disabled(!updates.canCheckForUpdates)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { store.refreshCLIStatus() }
    }

    private var cliStatusTitle: String {
        switch store.cliStatus {
        case .installed:
            localized("インストール済み", "Installed", language: language)
        case .pointsElsewhere:
            localized("別の場所を参照中", "Points elsewhere", language: language)
        case .notInstalled:
            localized("未インストール", "Not installed", language: language)
        case .conflict:
            localized("競合あり", "Conflict", language: language)
        }
    }

    private var cliFootnote: String {
        switch store.cliStatus {
        case .pointsElsewhere(let target):
            localized("~/.local/bin/ratok は現在 \(target) を指しています。PATH に ~/.local/bin を含めると ratok で起動できます。",
                      "~/.local/bin/ratok currently points to \(target). Add ~/.local/bin to PATH to run ratok.",
                      language: language)
        case .conflict:
            localized("~/.local/bin/ratok に Ratok 以外のファイルまたはリンクが存在するため変更しません。手動で確認してください。",
                      "~/.local/bin/ratok is another file or link, so Ratok will not modify it.",
                      language: language)
        case .installed, .notInstalled:
            localized("~/.local/bin/ratok にシンボリックリンクを作成します。PATH に ~/.local/bin を含めると ratok で起動できます。",
                      "Creates a symlink at ~/.local/bin/ratok. Add ~/.local/bin to PATH to run ratok.",
                      language: language)
        }
    }
}

private struct ProviderSettingsView: View {
    @Bindable var store: UsageStore
    let provider: Provider
    private var language: AppLanguage { store.language }
    private var settings: ProviderSettings { store.settings(for: provider) }

    private func binding<Value>(_ keyPath: WritableKeyPath<ProviderSettings, Value>) -> Binding<Value> {
        Binding(get: { store.settings(for: provider)[keyPath: keyPath] },
                set: { value in store.updateSettings(for: provider) { $0[keyPath: keyPath] = value } })
    }

    private func limitBinding(_ kind: LimitWindowKind) -> Binding<Bool> {
        Binding(get: { store.settings(for: provider).shows(kind) },
                set: { shown in store.updateSettings(for: provider) { $0.set(kind, shown: shown) } })
    }

    var body: some View {
        Form {
            Section {
                Toggle(localized("ダッシュボードとメニューバーに表示", "Show in dashboard and menu bar", language: language),
                       isOn: binding(\.visible))
            }
            Section {
                Toggle(localized("名称「\(provider.menuBarName)」", "Name “\(provider.menuBarName)”", language: language),
                       isOn: binding(\.showsName))
                LabeledContent(localized("制限の割合", "Limit percentage", language: language)) {
                    HStack(spacing: 12) {
                        ForEach(provider.menuBarLimitKinds) { kind in
                            Toggle(limitKindTitle(kind, language: language), isOn: limitBinding(kind))
                                .toggleStyle(.checkbox)
                        }
                    }
                }
                Toggle(localized("推定コスト（API換算）", "Estimated cost (API rates)", language: language),
                       isOn: binding(\.showsCost))
                Toggle(localized("トークン量", "Token count", language: language), isOn: binding(\.showsTokens))
            } header: {
                Text(localized("メニューバーに表示する項目", "Shown in the menu bar", language: language))
            } footer: {
                Text(menuBarFootnote).font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!settings.visible)
            connection
        }
        .formStyle(.grouped)
    }

    private var menuBarFootnote: String {
        let multiple = localized("複数の枠を選ぶと「5時間/週間」の順に並べて表示します。",
                                 "Several windows are shown in order, such as 5-hour/weekly.", language: language)
        switch provider {
        case .codex:
            return multiple + localized("選んだ枠をプランが提供しない場合は、提供されている枠を表示します。",
                                        " If your plan has none of the chosen windows, the one it has is shown.", language: language)
        case .claude:
            return multiple
        case .openCodeGo:
            return multiple + localized("APIキーが見つかるまでメニューバーには表示されません。",
                                        " OpenCode Go stays out of the menu bar until an API key is found.", language: language)
        case .antigravity:
            return multiple + localized("メニューバーにはGemini枠を表示します。",
                                        " The menu bar shows the Gemini pool.", language: language)
        }
    }

    @ViewBuilder private var connection: some View {
        switch provider {
        case .codex:
            Section(localized("データ", "Data", language: language)) {
                Text(localized("トークンは~/.codex/sessionsのログから、制限とリセット権はCodex CLIから取得します。設定は不要です。",
                               "Tokens come from logs in ~/.codex/sessions; limits and banked resets come from the Codex CLI. No setup needed.",
                               language: language))
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .claude:
            Section(localized("Claude Code連携", "Claude Code integration", language: language)) {
                LabeledContent(localized("状態", "Status", language: language)) {
                    Text(store.bridgeInstalled
                         ? localized("接続済み", "Connected", language: language)
                         : localized("未接続", "Not connected", language: language))
                }
                HStack {
                    Text(localized("status lineから制限を受け取ります。既存のstatus lineはそのまま動作します。",
                                   "Limits arrive through the status line; your existing status line keeps working.",
                                   language: language))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(store.bridgeInstalled
                           ? localized("解除", "Disconnect", language: language)
                           : localized("接続", "Connect", language: language), action: store.toggleBridge)
                }
                if store.bridgeInstalled {
                    Text(localized("解除すると元のstatus lineに戻し、Ratokのラッパーとヘルパーも削除します。起動中のClaude Codeは、再起動するまでstatus lineを表示しません。",
                                   "Disconnecting restores your previous status line and removes Ratok's wrapper and helper. Claude Code sessions already running show no status line until they restart.",
                                   language: language))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = store.error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section {
                Toggle(localized("期限切れ時にClaude CLIで自動更新", "Auto-renew expired token via Claude CLI", language: language),
                       isOn: $store.autoRenewClaudeToken)
            } header: {
                Text(localized("トークン自動更新", "Automatic token renewal", language: language))
            } footer: {
                Text(localized(
                    "OAuthトークンが期限切れで、status lineやSSHリモートからも最新の制限が取れない場合のみ、最小構成の `claude -p`（haiku・ツール無効・履歴非保存）を1回実行して更新します（少量のトークンを消費します）。",
                    "Only when the OAuth token is expired and no fresh limits arrive from the status line or SSH remotes, runs a minimal `claude -p` (haiku, tools disabled, no saved session) to renew it (consumes a tiny amount of tokens).",
                    language: language))
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .openCodeGo:
            Section(localized("APIキー", "API key", language: language)) {
                OpenCodeGoKeySettings(store: store)
            }
        case .antigravity:
            Section(localized("データ", "Data", language: language)) {
                Text(localized("トークンは~/.gemini/antigravity-cli/brainのログから、制限はagy CLIから取得します。設定は不要です。",
                               "Tokens come from logs in ~/.gemini/antigravity-cli/brain; limits come from the agy CLI. No setup needed.",
                               language: language))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

private struct OpenCodeGoKeySettings: View {
    let store: UsageStore
    @State private var editing = false
    private var language: AppLanguage { store.language }

    var body: some View {
        if editing {
            OpenCodeGoKeyEditor(store: store) { editing = false }
        } else {
            LabeledContent(localized("状態", "Status", language: language)) {
                Text(store.openCodeGoCheckingCredential
                     ? localized("確認中…", "Checking…", language: language)
                     : openCodeGoSourceTitle(store.openCodeGoKeySource, language: language))
            }
            HStack {
                Text(localized("キーはKeychainに保存し、使用率の取得にのみ使います。",
                               "The key is stored in Keychain and only used to read usage.", language: language))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if store.openCodeGoUsesSavedKey {
                    Button(localized("削除", "Remove", language: language), role: .destructive) { store.removeOpenCodeGoKey() }
                }
                Button(store.openCodeGoKeyConfigured
                       ? localized("変更…", "Change…", language: language)
                       : localized("設定…", "Set…", language: language)) { editing = true }
            }
        }
    }
}

private struct RemoteSettingsView: View {
    @Bindable var store: UsageStore
    @State private var hostInput = ""
    @State private var commandPathInput = ""
    @State private var addError: String?
    private var language: AppLanguage { store.language }

    var body: some View {
        Form {
            Section {
                Text(localized(
                    "他のMacにSSHで接続し、`ratok --json` の結果を取り込んでトークン数と制限を統合します（既定はオフ）。接続先のMacに `ratok` CLIがインストールされ、鍵認証などでパスワードなしSSH接続できる必要があります。",
                    "Connects to other Macs over non-interactive SSH (`ratok --json`) to merge token usage and limits (off by default). The remote Mac needs `ratok` CLI installed and passwordless SSH (e.g. key auth) configured.",
                    language: language))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                if store.remoteHosts.isEmpty {
                    Text(localized("登録されたリモートMacはありません。", "No remote Macs registered.", language: language))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(store.remoteHosts) { remote in
                        HStack(alignment: .center, spacing: 10) {
                            Toggle(isOn: Binding(
                                get: { remote.enabled },
                                set: { store.setRemoteHostEnabled(remote.id, enabled: $0) }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(remote.host).font(.body)
                                    if !remote.commandPath.isEmpty {
                                        Text(remote.commandPath).font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Text(statusText(for: remote))
                                        .font(.caption)
                                        .foregroundStyle(statusColor(for: remote))
                                }
                            }
                            Spacer()
                            Button(localized("削除", "Remove", language: language), role: .destructive) {
                                store.removeRemoteHost(remote.id)
                            }
                            .controlSize(.small)
                        }
                    }
                    HStack {
                        Spacer()
                        Button(localized("今すぐ同期", "Sync now", language: language)) {
                            store.syncRemotesNow()
                        }
                        .disabled(store.enabledRemoteHosts.isEmpty)
                    }
                }
            } header: {
                Text(localized("登録済みホスト", "Registered hosts", language: language))
            }
            Section {
                TextField(localized("SSHホスト名（例: mac1 または user@host）", "SSH host (e.g. mac1 or user@host)", language: language),
                          text: $hostInput)
                    .textFieldStyle(.roundedBorder)
                TextField(localized("ratok コマンドパス（省略可）", "ratok command path (optional)", language: language),
                          text: $commandPathInput)
                    .textFieldStyle(.roundedBorder)
                if let addError {
                    Text(addError).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button(localized("追加", "Add", language: language)) {
                        if let error = store.addRemoteHost(host: hostInput, commandPath: commandPathInput) {
                            addError = error
                        } else {
                            addError = nil
                            hostInput = ""
                            commandPathInput = ""
                        }
                    }
                    .disabled(hostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text(localized("ホストを追加", "Add host", language: language))
            }
        }
        .formStyle(.grouped)
    }

    private func statusText(for remote: RemoteHost) -> String {
        guard remote.enabled else { return localized("オフ", "Off", language: language) }
        switch store.remoteStatuses[remote.id] ?? .idle {
        case .idle:
            return localized("待機中", "Waiting", language: language)
        case .syncing:
            return localized("同期中…", "Syncing…", language: language)
        case .connected(let date):
            let time = date.formatted(.dateTime.hour().minute().locale(language.locale))
            return localized("接続済み (\(time))", "Connected (\(time))", language: language)
        case .failed(let failure):
            switch failure {
            case .invalidHost: return localized("ホスト名が無効", "Invalid host", language: language)
            case .commandNotFound: return localized("ratok未検出", "ratok not found", language: language)
            case .connectionFailed: return localized("接続失敗", "Connection failed", language: language)
            case .timedOut: return localized("タイムアウト", "Timed out", language: language)
            case .invalidResponse: return localized("応答エラー", "Invalid response", language: language)
            }
        }
    }

    private func statusColor(for remote: RemoteHost) -> Color {
        guard remote.enabled else { return .secondary }
        if case .failed = store.remoteStatuses[remote.id] { return .orange }
        return .secondary
    }
}
