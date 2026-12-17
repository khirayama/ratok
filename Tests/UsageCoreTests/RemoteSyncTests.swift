import Foundation
import Testing
@testable import UsageCore

@Test func remoteHostValidationRejectsInjectionAndAllowsSafeTargets() {
    #expect(RemoteHost.validatedHost("mac1") == "mac1")
    #expect(RemoteHost.validatedHost("  alice@mac1.local  ") == "alice@mac1.local")
    #expect(RemoteHost.validatedHost("[::1]") == "[::1]")
    #expect(RemoteHost.validatedHost("-oProxyCommand=id") == nil)
    #expect(RemoteHost.validatedHost("mac1 -v") == nil)
    #expect(RemoteHost.validatedHost("mac1;rm -rf /") == nil)
    #expect(RemoteHost.validatedHost("mac1\nid") == nil)
    #expect(RemoteHost.validatedHost("   ") == nil)

    #expect(RemoteHost.validatedCommandPath("") == "")
    #expect(RemoteHost.validatedCommandPath("  /opt/homebrew/bin/ratok  ") == "/opt/homebrew/bin/ratok")
    #expect(RemoteHost.validatedCommandPath("/usr/local/bin/ratok\n") == "/usr/local/bin/ratok")
    #expect(RemoteHost.validatedCommandPath("/usr/local/bin/\nratok") == nil)
}

@Test func sshArgumentsUseNonInteractiveSafeFlagsAndQuoteCustomPath() {
    let args = SSHRemoteClient.sshArguments(
        host: "mac1",
        commandPath: "/Users/me/my dir/ratok",
        period: .week,
        providers: [.claude, .codex]
    )
    #expect(args != nil)
    #expect(args?.contains("BatchMode=yes") == true)
    #expect(args?.contains("ClearAllForwardings=yes") == true)
    #expect(args?.contains("-T") == true)
    #expect(args?.contains("--") == true)
    let remoteCommand = args?.last ?? ""
    #expect(remoteCommand.contains("'/Users/me/my dir/ratok'"))
    #expect(remoteCommand.contains("--json --period 7d --providers claude,chatgpt"))

    #expect(SSHRemoteClient.sshArguments(host: "-oProxyCommand=id", commandPath: "", period: .today, providers: [.claude]) == nil)
}

@Test func parseReportReconstructsGroupsLimitsPlanAndCredits() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let json = """
    Welcome to mac1!
    {
      "generatedAt": "2026-12-17T00:00:00Z",
      "providers": [
        {
          "id": "claude",
          "tokens": { "input": 1000, "output": 200, "cacheRead": 500, "cacheWrite": 100, "cacheWrite1h": 50 },
          "limits": [
            { "id": "five_hour", "title": "5時間", "usedPercent": 42.5, "observedAt": "2026-12-17T00:00:00Z" }
          ],
          "limitPlan": "max",
          "groups": [
            {
              "model": "claude-opus-4-6",
              "effort": "high",
              "tool": "claude-code",
              "tokens": { "input": -10, "output": 200, "cacheRead": 500, "cacheWrite": 100, "cacheWrite1h": 50 }
            }
          ],
          "files": 3,
          "issues": ["利用ログがありません。Claudeを利用すると表示されます。"]
        },
        {
          "id": "codex",
          "tokens": { "input": 50, "output": 10, "cacheRead": 0, "cacheWrite": 0, "cacheWrite1h": 0 },
          "limits": [],
          "resetCredits": {
            "remaining": 2,
            "nextExpiry": "2026-12-20T00:00:00Z",
            "observedAt": "2026-12-17T00:00:00Z",
            "credits": [
              { "id": "c1", "title": "Reset", "expiresAt": "2026-12-20T00:00:00Z" }
            ]
          },
          "files": 1
        }
      ]
    }
    """
    let host = RemoteHost(host: "mac1")
    let parsed = try #require(SSHRemoteClient.parseReport(Data(json.utf8), host: host, period: .today, now: now))

    let claude = try #require(parsed.snapshots[.claude])
    #expect(claude.tokens.input == 1000)
    #expect(claude.files == 3)
    #expect(claude.issues.isEmpty)
    #expect(claude.limits?.plan == "max")
    #expect(claude.limits?.windows.first?.usedPercent == 42.5)
    let group = UsageGroup(model: "claude-opus-4-6", effort: "high", tool: .claudeCode)
    #expect(claude.usageByGroup[group]?.input == 0)
    #expect(claude.usageByGroup[group]?.output == 200)

    #expect(parsed.codexResetCredits?.availableCount == 2)
    #expect(parsed.codexResetCredits?.credits.first?.id == "c1")
}
