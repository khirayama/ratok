import Foundation
import RatokTerminal
import UsageCore

// Run by the Claude Code status line wrapper (`--capture-claude`), by hand for `--diagnose`, and in
// a terminal for the dashboard (`--tui`, `--once`, `--json`, or no arguments).
let program = TerminalOptions.programName(from: CommandLine.arguments)
switch TerminalOptions.parse(CommandLine.arguments) {
case .success(.run(let options)):
    TerminalDashboard.run(options)
case .success(.help):
    FileHandle.standardOutput.write(Data(TerminalOptions.helpText(program: program).utf8))
    exit(0)
case .success(.version):
    FileHandle.standardOutput.write(Data((TerminalOptions.versionText() + "\n").utf8))
    exit(0)
case .failure(let error):
    FileHandle.standardError.write(Data("\(error)\n\(TerminalOptions.usage(program: program))".utf8))
    exit(2)
case nil:
    break
}
guard let mode = RatokCommandLine.mode(for: CommandLine.arguments) else {
    FileHandle.standardError.write(Data(TerminalOptions.usage(program: program).utf8))
    exit(2)
}
RatokCommandLine.runAndExit(mode)
