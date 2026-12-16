import Foundation
import UsageCore

/// The terminal dashboard's arguments: `--tui`, `--once` or `--json`, with the period, breakdown
/// and providers to show.
public struct TerminalOptions: Equatable, Sendable {
    public enum Output: Equatable, Sendable { case interactive, text, json }
    public var output: Output
    public var period: UsagePeriod = .today
    public var grouping: UsageGrouping = .model
    public var providers: [Provider] = Provider.menuBarOrder

    public init(output: Output) { self.output = output }

    public static let usage = """
        usage: RatokCLI --tui  [--period <period>] [--group <grouping>] [--providers <list>]
               RatokCLI --once [--period <period>] [--group <grouping>] [--providers <list>]
               RatokCLI --json [--period <period>] [--group <grouping>] [--providers <list>]
          --tui      対話型のダッシュボード（30秒ごとに更新、q で終了）
          --once     ダッシュボードを一度だけテキストで出力
          --json     集計結果をJSONで出力
          <period>   today | 7d | 30d | month           （既定: today）
          <grouping> model | effort | model-effort | tool | tool-model （既定: model）
          <list>     chatgpt,claude,opencode-go,gemini のカンマ区切り（既定: すべて）

        """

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

    /// nil when the arguments ask for none of the terminal outputs, so other modes can handle them.
    /// `arguments` includes the program name.
    public static func parse(_ arguments: [String]) -> Result<TerminalOptions, ParseError>? {
        let outputs: [(String, Output)] = [("--tui", .interactive), ("--once", .text), ("--json", .json)]
        let requested = outputs.filter { arguments.contains($0.0) }
        guard let first = requested.first else { return nil }
        guard requested.count == 1 else { return .failure(.conflictingOutputs) }
        var options = TerminalOptions(output: first.1)
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if argument == first.0 { continue }
            guard ["--period", "--group", "--providers"].contains(argument) else {
                return .failure(.unknownArgument(argument))
            }
            guard index < arguments.count else { return .failure(.missingValue(argument)) }
            let value = arguments[index]
            index += 1
            switch argument {
            case "--period":
                guard let period = period(value) else { return .failure(.invalidValue(option: argument, value: value)) }
                options.period = period
            case "--group":
                guard let grouping = grouping(value) else { return .failure(.invalidValue(option: argument, value: value)) }
                options.grouping = grouping
            default:
                let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                let providers = names.compactMap(provider)
                guard !names.isEmpty, providers.count == names.count else {
                    return .failure(.invalidValue(option: argument, value: value))
                }
                options.providers = Provider.menuBarOrder.filter(providers.contains)
            }
        }
        return .success(options)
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
