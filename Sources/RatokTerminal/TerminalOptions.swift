import Foundation
import UsageCore

/// The terminal dashboard's arguments: `--tui`, `--once` or `--json`, with the period, breakdown
/// and providers to show, as well as `--help` and `--version`.
public struct TerminalOptions: Equatable, Sendable {
    public enum Output: Equatable, Sendable { case interactive, text, json }
    public enum Action: Equatable, Sendable {
        case run(TerminalOptions)
        case help
        case version
    }

    public var output: Output
    public var period: UsagePeriod = .today
    public var grouping: UsageGrouping = .model
    public var providers: [Provider] = Provider.menuBarOrder

    public init(output: Output, period: UsagePeriod = .today, grouping: UsageGrouping = .model,
                providers: [Provider] = Provider.menuBarOrder) {
        self.output = output
        self.period = period
        self.grouping = grouping
        self.providers = providers
    }

    public static let usage = usage()

    public static func programName(from arguments: [String]) -> String {
        guard let first = arguments.first, !first.isEmpty else { return "ratok" }
        let name = URL(fileURLWithPath: first).lastPathComponent
        return name.isEmpty ? "ratok" : name
    }

    public static func usage(program: String = "ratok") -> String {
        """
        usage: \(program) [--tui | --once | --json] [--period <period>] [--group <grouping>] [--providers <list>]
               \(program) --diagnose | --help | --version
        """ + "\n"
    }

    public static func helpText(program: String = "ratok") -> String {
        usage(program: program) + """
          引数なし（または出力形式の省略時）: 端末では --tui、パイプやリダイレクト時は --once
          --tui      対話型のダッシュボード（30秒ごとに更新、q で終了）
          --once     ダッシュボードを一度だけテキストで出力
          --json     集計結果をJSONで出力
          --diagnose 今日の集計値とアカウント制限を診断出力
          --capture-claude [--support-directory <dir>]
                     Claude Code status line 用のJSONを標準入力から記録
          -h, --help ヘルプを表示
          -v, --version バージョンを表示
          <period>   today | 7d | 30d | month           （既定: today）
          <grouping> model | effort | model-effort | tool | tool-model （既定: model）
          <list>     chatgpt,claude,opencode-go,gemini のカンマ区切り（既定: すべて）

        """
    }

    public static func versionText(executableURL: URL? = Bundle.main.executableURL) -> String {
        guard let executableURL else { return "Ratok dev" }
        let resolved = executableURL.resolvingSymlinksInPath()
        let plistURL = resolved.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == "dev.ratok.mac",
              let version = plist["CFBundleShortVersionString"] as? String,
              !version.isEmpty else {
            return "Ratok dev"
        }
        return "Ratok \(version)"
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case conflictingOutputs
        case missingValue(String)
        case invalidValue(option: String, value: String)
        case unknownArgument(String)
        public var description: String {
            switch self {
            case .conflictingOutputs: "--tui, --once, --json はどれか一つを指定してください。"
            case .missingValue(let option): "\(option) に値を指定してください。"
            case .invalidValue(let option, let value): "\(option) の値 \(value) は使えません。"
            case .unknownArgument(let argument): "不明な引数です: \(argument)"
            }
        }
    }

    /// Returns `nil` when the arguments ask for `--diagnose` or `--capture-claude` without
    /// terminal flags, so `RatokCommandLine` can handle them.
    public static func parse(_ arguments: [String], isInteractive: Bool? = nil) -> Result<Action, ParseError>? {
        let args = Array(arguments.dropFirst())
        let interactive = isInteractive ?? TerminalSession.isInteractive
        let terminalFlags: Set<String> = [
            "--tui", "--once", "--json", "--period", "--group", "--providers", "-h", "--help", "-v", "--version"
        ]
        let hasTerminalFlag = args.contains { arg in
            terminalFlags.contains(arg)
                || arg.hasPrefix("--period=")
                || arg.hasPrefix("--group=")
                || arg.hasPrefix("--providers=")
        }
        if RatokCommandLine.mode(for: arguments) != nil && !hasTerminalFlag {
            return nil
        }

        if args == ["help"] { return .success(.help) }
        if args == ["-v"] || args == ["--version"] { return .success(.version) }

        var requestedOutput: Output?
        var period: UsagePeriod = .today
        var grouping: UsageGrouping = .model
        var providers: [Provider] = Provider.menuBarOrder

        var index = 0
        while index < args.count {
            let argument = args[index]
            index += 1
            switch argument {
            case "-h", "--help":
                return .success(.help)
            case "--tui", "--once", "--json":
                let output: Output = argument == "--tui" ? .interactive : (argument == "--once" ? .text : .json)
                if let existing = requestedOutput, existing != output {
                    return .failure(.conflictingOutputs)
                }
                requestedOutput = output
            default:
                let option: String
                let value: String
                if let eqIndex = argument.firstIndex(of: "=") {
                    option = String(argument[..<eqIndex])
                    value = String(argument[argument.index(after: eqIndex)...])
                    guard ["--period", "--group", "--providers"].contains(option) else {
                        return .failure(.unknownArgument(argument))
                    }
                } else if ["--period", "--group", "--providers"].contains(argument) {
                    option = argument
                    guard index < args.count else { return .failure(.missingValue(option)) }
                    value = args[index]
                    index += 1
                } else {
                    return .failure(.unknownArgument(argument))
                }

                switch option {
                case "--period":
                    guard let parsed = Self.period(value) else {
                        return .failure(.invalidValue(option: option, value: value))
                    }
                    period = parsed
                case "--group":
                    guard let parsed = Self.grouping(value) else {
                        return .failure(.invalidValue(option: option, value: value))
                    }
                    grouping = parsed
                default:
                    let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let parsed = names.compactMap(provider)
                    guard !names.isEmpty, parsed.count == names.count else {
                        return .failure(.invalidValue(option: option, value: value))
                    }
                    providers = Provider.menuBarOrder.filter(parsed.contains)
                }
            }
        }

        let resolvedOutput = requestedOutput ?? (interactive ? .interactive : .text)
        return .success(.run(TerminalOptions(output: resolvedOutput, period: period, grouping: grouping, providers: providers)))
    }

    static func period(_ value: String) -> UsagePeriod? {
        switch value.lowercased() {
        case "today", "1d": .today
        case "7d", "week": .week
        case "30d": .month
        case "month", "this-month", "thismonth": .thisMonth
        default: nil
        }
    }

    static func grouping(_ value: String) -> UsageGrouping? {
        switch value.lowercased() {
        case "model": .model
        case "effort": .effort
        case "model-effort", "modelandeffort": .modelAndEffort
        case "tool": .tool
        case "tool-model", "toolandmodel": .toolAndModel
        default: nil
        }
    }

    static func provider(_ value: String) -> Provider? {
        switch value.lowercased() {
        case "chatgpt", "codex", "openai": .codex
        case "claude", "anthropic": .claude
        case "opencode-go", "opencode", "go": .openCodeGo
        case "gemini", "antigravity", "agy": .antigravity
        default: nil
        }
    }
}
