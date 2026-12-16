import Darwin
import Foundation
import UsageCore

/// Runs the terminal outputs of `RatokCLI`: the interactive dashboard, and the one-shot text and JSON reports.
public enum TerminalDashboard {
    @MainActor
    public static func run(_ options: TerminalOptions) -> Never {
        switch options.output {
        case .interactive:
            guard TerminalSession.isInteractive else {
                FileHandle.standardError.write(Data("--tui は端末から実行してください。パイプやリダイレクトには --once か --json を使えます。\n".utf8))
                exit(2)
            }
            let dashboard = InteractiveDashboard(options: options)
            dashboard.start()
        case .text, .json:
            Task {
                let state = await report(options)
                if options.output == .json {
                    do {
                        FileHandle.standardOutput.write(try UsageJSON(state: state).encoded())
                        FileHandle.standardOutput.write(Data("\n".utf8))
                    } catch {
                        FileHandle.standardError.write(Data("JSONを作成できませんでした: \(error)\n".utf8))
                        exit(1)
                    }
                } else {
                    let color = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
                    let width = isatty(STDOUT_FILENO) == 1 ? TerminalSession.size.columns : 100
                    print(textReport(state, width: width).map { $0.rendered(color: color) }.joined(separator: "\n"))
                }
                exit(0)
            }
        }
        dispatchMain()
    }

    /// The dashboard as plain lines: the title row, a rule, and every provider's section.
    static func textReport(_ state: DashboardState, width: Int) -> [StyledLine] {
        let renderer = DashboardRenderer(width: width)
        return [renderer.header(state), StyledLine([Span(String(repeating: "─", count: renderer.width), .dim)])]
            + renderer.body(state)
    }

    /// Reads logs and accounts once, all at the same time.
    static func report(_ options: TerminalOptions) async -> DashboardState {
        let collector = UsageCollector()
        let key: String? = options.providers.contains(.openCodeGo)
            ? await Task.detached { OpenCodeGoCredentials.detect()?.key }.value : nil
        async let logs = collector.scanLogs(period: options.period, providers: options.providers)
        async let accounts = UsageCollector.readAccounts(options.providers, openCodeGoKey: key)
        var snapshots = await logs
        let limits = await accounts
        snapshots.apply(limits)
        let now = Date()
        var state = DashboardState(providers: options.providers, period: options.period, grouping: options.grouping, now: now)
        state.snapshots = snapshots
        state.countingUsage = false
        state.codexResetCredits = limits.codexResetCredits
        state.openCodeGoKeyFound = key != nil
        state.updatedAt = now
        return state
    }
}

/// The full-screen dashboard. Logs are read every 30 seconds and accounts every 5 minutes, as the
/// app does; each account updates the screen as soon as it answers.
@MainActor
final class InteractiveDashboard {
    private let options: TerminalOptions
    private let collector = UsageCollector()
    private let session = TerminalSession()
    private var state: DashboardState
    private var logs: [Provider: UsageSnapshot] = [:]
    private var accounts = AccountLimits()
    private var openCodeGoKey: String?
    private var scanning = false
    private var scanQueued = false
    private var scanGeneration = 0
    private var accountRequestedAt: [Provider: Date] = [:]
    private var accountsInFlight: Set<Provider> = []
    private var scroll = 0
    private var sources: [any DispatchSourceProtocol] = []

    init(options: TerminalOptions) {
        self.options = options
        state = DashboardState(providers: options.providers, period: options.period, grouping: options.grouping, now: Date())
        if !options.providers.contains(.openCodeGo) { state.openCodeGoKeyFound = false }
    }

    func start() {
        do { try session.enter() } catch {
            FileHandle.standardError.write(Data("端末を全画面表示に切り替えられませんでした。\n".utf8))
            exit(1)
        }
        listen()
        render()
        if options.providers.contains(.openCodeGo) {
            Task {
                // `security` can wait on a locked keychain or an access prompt, so this runs off the main actor.
                openCodeGoKey = await Task.detached { OpenCodeGoCredentials.detect()?.key }.value
                state.openCodeGoKeyFound = openCodeGoKey != nil
                refreshAccount(.openCodeGo, force: true)
                render()
            }
        }
        Task {
            while !Task.isCancelled {
                refresh(force: false)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// Keys and signals arrive on a queue of their own and are handed to the main actor. After
    /// `dispatchMain` the main queue is drained on worker threads, so a handler on `.main` cannot
    /// assume it is on the main actor.
    private func listen() {
        let queue = DispatchQueue(label: "dev.ratok.terminal.input")
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: queue)
        input.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 64)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            // End of input means the terminal went away.
            if count == 0 { Task { @MainActor in self?.quit() } }
            guard count > 0 else { return }
            let keys = decodeKeys(Array(buffer[..<count]))
            Task { @MainActor in
                for key in keys { self?.handle(key) }
            }
        }
        input.resume()
        sources.append(input)
        for (number, quits) in [(SIGWINCH, false), (SIGINT, true), (SIGTERM, true), (SIGHUP, true)] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in
                Task { @MainActor in
                    if quits { self?.quit() } else { self?.render() }
                }
            }
            source.resume()
            sources.append(source)
        }
    }

    func handle(_ key: Key) {
        switch key {
        case .character("q"), .character("Q"), .escape, .interrupt:
            quit()
        case .character("1"): select(.today)
        case .character("2"): select(.week)
        case .character("3"): select(.month)
        case .character("4"): select(.thisMonth)
        case .character("\t"), .character("p"):
            let all = UsagePeriod.allCases
            select(all[((all.firstIndex(of: state.period) ?? 0) + 1) % all.count])
        case .character("g"):
            let all = UsageGrouping.allCases
            state.grouping = all[((all.firstIndex(of: state.grouping) ?? 0) + 1) % all.count]
            render()
        case .character("b"):
            state.showsBreakdown.toggle()
            render()
        case .character("r"):
            refresh(force: true)
        case .up, .character("k"): scrollBy(-1)
        case .down, .character("j"): scrollBy(1)
        case .pageUp: scrollBy(-pageHeight)
        case .pageDown, .character(" "): scrollBy(pageHeight)
        case .home: scroll = 0; render()
        case .end: scroll = .max; render()
        default: break
        }
    }

    private func select(_ period: UsagePeriod) {
        guard period != state.period else { return }
        state.period = period
        // Limits do not depend on the period, so they stay on screen while the new period is counted.
        logs = logs.mapValues { $0.keepingLimits() }
        state.countingUsage = true
        scanGeneration += 1
        scroll = 0
        render()
        scanLogs()
    }

    private func refresh(force: Bool) {
        for provider in options.providers { refreshAccount(provider, force: force) }
        scanLogs()
    }

    private func scanLogs() {
        guard !scanning else {
            scanQueued = true
            return
        }
        scanning = true
        render()
        let generation = scanGeneration, period = state.period, providers = options.providers
        Task {
            let result = await collector.scanLogs(period: period, providers: providers)
            scanning = false
            if generation == scanGeneration {
                logs = result
                state.countingUsage = false
                state.updatedAt = Date()
            } else {
                // The period changed while reading; count the new one.
                scanQueued = true
            }
            if scanQueued {
                scanQueued = false
                scanLogs()
            }
            render()
        }
    }

    private func refreshAccount(_ provider: Provider, force: Bool) {
        guard !accountsInFlight.contains(provider) else { return }
        if provider == .openCodeGo, openCodeGoKey == nil { return }
        let now = Date()
        if let last = accountRequestedAt[provider], now.timeIntervalSince(last) < (force ? 10 : 300) { return }
        accountRequestedAt[provider] = now
        accountsInFlight.insert(provider)
        let key = openCodeGoKey
        Task {
            let read = await UsageCollector.readAccount(provider, openCodeGoKey: key)
            accountsInFlight.remove(provider)
            if let read { accounts.apply(read) }
            render()
        }
    }

    private var pageHeight: Int { max(1, TerminalSession.size.rows - 3) }

    private func scrollBy(_ delta: Int) {
        scroll = max(0, scroll + delta)
        render()
    }

    func render() {
        let (columns, rows) = TerminalSession.size
        var snapshots = logs
        for provider in options.providers where snapshots[provider] == nil {
            var snapshot = UsageSnapshot()
            snapshot.endpoint = provider
            snapshots[provider] = snapshot
        }
        snapshots.apply(accounts)
        state.snapshots = snapshots
        state.codexResetCredits = accounts.codexResetCredits
        state.refreshing = scanning || !accountsInFlight.isEmpty
        state.now = Date()

        let renderer = DashboardRenderer(width: columns, breakdownLimit: 8)
        let body = renderer.body(state)
        let height = max(1, rows - 3)
        scroll = min(scroll, max(0, body.count - height))
        var lines = [renderer.header(state), StyledLine([Span(String(repeating: "─", count: columns), .dim)])]
        lines += body.dropFirst(scroll).prefix(height)
        lines += Array(repeating: StyledLine(), count: max(0, height - (lines.count - 2)))
        var footer = StyledLine([Span(" 1-4", .bold), Span(" 期間  "), Span("g", .bold), Span(" \(groupingTitle(state.grouping))  "),
                                 Span("b", .bold), Span(state.showsBreakdown ? " 内訳を隠す  " : " 内訳を表示  "),
                                 Span("r", .bold), Span(" 更新  "), Span("↑↓", .bold), Span(" スクロール  "),
                                 Span("q", .bold), Span(" 終了")])
        if body.count > height {
            let position = " \(scroll + 1)-\(min(scroll + height, body.count))/\(body.count) "
            let gap = columns - footer.width - displayWidth(position)
            if gap > 0 { footer = footer + Span(String(repeating: " ", count: gap)) + Span(position, .dim) }
        }
        lines.append(StyledLine(footer.spans.map { Span($0.text, $0.style + .dim) }).truncated(to: columns))
        let color = ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        session.draw(lines.map { $0.truncated(to: columns).rendered(color: color) })
    }

    private func quit() -> Never {
        session.restore()
        exit(0)
    }
}
