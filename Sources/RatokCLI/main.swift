import Foundation
import RatokTerminal
import UsageCore

// Run by the Claude Code status line wrapper (`--capture-claude`), by hand for `--diagnose`, and in
// a terminal for the dashboard (`--tui`, `--once`, `--json`). The status line modes live in UsageCore
// so the app binary accepts the same arguments.
switch TerminalOptions.parse(CommandLine.arguments) {
case .success(let options):
    TerminalDashboard.run(options)
case .failure(let error):
    FileHandle.standardError.write(Data("\(error)\n\(TerminalOptions.usage)".utf8))
    exit(2)
case nil:
    break
}
guard let mode = RatokCommandLine.mode(for: CommandLine.arguments) else {
    FileHandle.standardError.write(Data((RatokCommandLine.usage + TerminalOptions.usage).utf8))
    exit(2)
}
RatokCommandLine.runAndExit(mode)
