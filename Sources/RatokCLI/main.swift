import Foundation
import UsageCore

// Run by the Claude Code status line wrapper (`--capture-claude`), and by hand for `--diagnose`.
// The modes live in UsageCore so the app binary accepts the same arguments.
guard let mode = RatokCommandLine.mode(for: CommandLine.arguments) else {
    FileHandle.standardError.write(Data(RatokCommandLine.usage.utf8))
    exit(2)
}
RatokCommandLine.runAndExit(mode)
