import Foundation
import Testing
@testable import UsageCore

@Test func extremeLogCountsDoNotOverflowDuringParsingAggregationOrPricing() throws {
    let usage: [String: Any] = ["input_tokens": Int.max, "output_tokens": Int.max,
                                "cache_read_input_tokens": Int.max, "cache_creation_input_tokens": Int.max]
    var parsed = ParsedLog(sessionID: "extreme")
    for id in ["one", "two"] {
        let object: [String: Any] = ["type": "assistant", "timestamp": "2026-10-01T03:00:00Z",
                                     "message": ["id": id, "model": "gpt-5", "usage": usage]]
        parsed.consume(try JSONSerialization.data(withJSONObject: object), provider: .claude)
    }
    #expect(parsed.events.count == 2)
    let total = parsed.events.values.reduce(TokenUsage()) { $0 + $1.tokens }
    #expect(total.input == Int.max)
    #expect(total.output == Int.max)
    #expect(total.total == Int.max)
    #expect(total.uncachedInput == 0)
    #expect(total.uncachedTotal == Int.max)
    let priced = APIPricing.estimate(model: "gpt-5", tokens: total)
    #expect((priced + priced).pricedTokens == Int.max)
    #expect(priced.amountUSD?.isFinite == true)
    let unpriced = APIPricing.estimate(model: nil, tokens: total)
    #expect((unpriced + unpriced).unpricedTokens == Int.max)
}

@Test func negativeStoredTokenCountsAreNormalizedBeforeArithmetic() throws {
    let data = Data(#"{"input":-9223372036854775808,"output":10,"cacheRead":-1,"cacheWrite":-1}"#.utf8)
    let tokens = try JSONDecoder().decode(TokenUsage.self, from: data)
    #expect(tokens == TokenUsage(output: 10))
    #expect(TokenUsage.delta(TokenUsage(), tokens) == TokenUsage())
}

private func permissions(_ url: URL) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
}

@Test func bridgeFilesRestrictAccessInAnExistingSharedDirectory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    let settings = directory.appendingPathComponent("settings.json")
    try Data(#"{"statusLine":{"command":"echo previous"}}"#.utf8).write(to: settings)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: settings.path)
    let helper = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: helper)
    let support = directory.appendingPathComponent("support")
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])

    try BridgeInstaller(settingsURL: settings, directory: support, home: directory).install(executable: helper)
    try ClaudeBridge.capture(Data(#"{"rate_limits":{"five_hour":{"used_percentage":20}}}"#.utf8), directory: support)

    #expect(try permissions(support) == 0o700)
    #expect(try permissions(settings) == 0o600)
    for name in ["previous-statusline.json", "claude-limits.json"] {
        #expect(try permissions(support.appendingPathComponent(name)) == 0o600)
    }
    for name in ["RatokCLI", "claude-statusline.sh"] {
        #expect(try permissions(support.appendingPathComponent(name)) == 0o700)
    }
}

@Test func privateWritesReplaceSymlinksWithoutModifyingTheirTargets() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = directory.appendingPathComponent("original")
    let destination = directory.appendingPathComponent("settings.json")
    try Data("unchanged".utf8).write(to: original)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original.path)
    try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: original)
    try PrivateFile.write(Data("private".utf8), to: destination)
    #expect(try Data(contentsOf: original) == Data("unchanged".utf8))
    #expect(try permissions(original) == 0o644)
    #expect(try Data(contentsOf: destination) == Data("private".utf8))
    #expect(try permissions(destination) == 0o600)
    #expect(try FileManager.default.attributesOfItem(atPath: destination.path)[.type] as? FileAttributeType == .typeRegular)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["original", "settings.json"])
}

@Test func failedPrivateWriteRemovesTheTemporaryFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // A file cannot replace a directory; the failed rename must leave no sensitive temporary file.
    let child = directory.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    #expect(throws: (any Error).self) { try PrivateFile.write(Data("secret".utf8), to: child) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["child"])
}

@Test func accountSessionDoesNotUseCachesCookiesOrStoredCredentials() {
    let configuration = AccountSession.configuration()
    #expect(configuration.urlCache == nil)
    #expect(configuration.httpCookieStorage == nil)
    #expect(!configuration.httpShouldSetCookies)
    #expect(configuration.urlCredentialStorage == nil)
    #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
}

@Test(arguments: ["https://other.example/usage", "https://api.anthropic.com/other", "http://api.anthropic.com/usage"])
func accountSessionRejectsRedirects(destination: String) async throws {
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let source = try #require(URL(string: "https://api.anthropic.com/api/oauth/usage"))
    let redirect = URLRequest(url: try #require(URL(string: destination)))
    let response = try #require(HTTPURLResponse(url: source, statusCode: 302, httpVersion: nil,
                                              headerFields: ["Location": destination]))
    let forwarded: URLRequest? = await withCheckedContinuation { continuation in
        AccountSessionDelegate().urlSession(session, task: session.dataTask(with: source),
                                           willPerformHTTPRedirection: response, newRequest: redirect) {
            continuation.resume(returning: $0)
        }
    }
    #expect(forwarded == nil)
}

private final class AccountProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // Every request is intercepted; these tests never access the keychain or network.
        let valid = request.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage"
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token"
            && request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20"
        let response = HTTPURLResponse(url: request.url!, statusCode: valid ? 200 : 401,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"five_hour":{"utilization":42}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func accountRequestUsesOnlyTheExpectedEndpointAndRejectsHTTPFailures() async {
    let configuration = AccountSession.configuration()
    configuration.protocolClasses = [AccountProtocol.self]
    let limits = await ClaudeAccount.readLimits(token: "test-token", configuration: configuration)
    #expect(limits?.windows.first?.usedPercent == 42)
    let failed = await ClaudeAccount.readLimits(token: "invalid-token", configuration: configuration)
    #expect(failed == nil)
}

private final class OpenCodeProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // Every request is intercepted; these tests never access the keychain or network.
        let valid = request.url?.absoluteString == "https://opencode.ai/inference/go/v1/usage"
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer oc_sk_test"
            && request.value(forHTTPHeaderField: "Accept") == "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: valid ? 200 : 401,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"usage":{"rolling":{"percent":28,"resetsAt":"2026-11-04T07:38:32.000Z"}}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func openCodeRequestUsesOnlyTheExpectedEndpointAndHeaders() async {
    let configuration = AccountSession.configuration()
    configuration.protocolClasses = [OpenCodeProtocol.self]
    let now = Date()
    let result = await OpenCodeGoAccount.readLimits(key: "oc_sk_test", timeout: 20, now: now,
                                                    configuration: configuration)
    guard case .available(let limits) = result else {
        Issue.record("The request must reach the OpenCode usage endpoint")
        return
    }
    #expect(limits.windows.first?.usedPercent == 28)
    let rejected = await OpenCodeGoAccount.readLimits(key: "wrong", timeout: 20, now: now,
                                                      configuration: configuration)
    #expect(rejected == .unauthorized)
}

@Test func keychainAddStoresThePasswordWithoutUsingArguments() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-keychain-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let keychain = directory.appendingPathComponent("test.keychain-db").path
    defer {
        _ = Keychain.run(["delete-keychain", keychain])
        try? FileManager.default.removeItem(at: directory)
    }
    #expect(Keychain.run(["create-keychain", "-p", "testpass", keychain]).status == 0)
    _ = Keychain.run(["unlock-keychain", "-p", "testpass", keychain])
    let key = "oc_sk_test_!@#"
    #expect(Keychain.add(service: "dev.ratok.test", account: "api-key", password: key,
                         keychain: keychain) == 0)
    let read = Keychain.run(["find-generic-password", "-s", "dev.ratok.test", "-a", "api-key",
                             "-w", keychain])
    #expect(read.status == 0)
    #expect(String(decoding: read.data, as: UTF8.self).trimmingCharacters(in: .newlines) == key)
}

private final class OversizedProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // A valid answer followed by more than the limit, sent without a length up front.
        client?.urlProtocol(self, didLoad: Data(#"{"five_hour":{"utilization":42}}"#.utf8))
        for _ in 0..<5 { client?.urlProtocol(self, didLoad: Data(repeating: 32, count: 256 * 1024)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func accountResponsesLargerThanTheLimitAreRefused() async {
    let configuration = AccountSession.configuration()
    configuration.protocolClasses = [OversizedProtocol.self]
    #expect(await ClaudeAccount.readLimits(token: "test-token", configuration: configuration) == nil)
    #expect(await OpenCodeGoAccount.readLimits(key: "oc_sk_test", timeout: 20, now: Date(),
                                               configuration: configuration) == .failed)
}

private func bridgeScratch() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ratok-bridge-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func symlinkedSettingsAreUpdatedThroughTheLink() throws {
    let directory = try bridgeScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let dotfiles = directory.appendingPathComponent("dotfiles")
    try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
    let target = dotfiles.appendingPathComponent("claude-settings.json")
    try Data(#"{"theme":"dark"}"#.utf8).write(to: target)
    let settings = directory.appendingPathComponent("settings.json")
    try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: target)
    let helper = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: helper)
    let installer = BridgeInstaller(settingsURL: settings, directory: directory.appendingPathComponent("support"), home: directory)
    try installer.install(executable: helper)
    #expect(installer.installed)
    // The link stays a link, and the file it points to holds the change.
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.path) == target.path)
    let written = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any]
    #expect(written?["theme"] as? String == "dark")
    #expect(written?["statusLine"] != nil)
    try installer.uninstall()
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.path) == target.path)
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? [String: Any]
    #expect(restored?["statusLine"] == nil)
}

@Test func aSettingsLinkToSomethingOtherThanAFileIsRefused() throws {
    let directory = try bridgeScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: directory.appendingPathComponent("missing.json"))
    let helper = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: helper)
    let installer = BridgeInstaller(settingsURL: settings, directory: directory.appendingPathComponent("support"), home: directory)
    #expect(throws: BridgeInstallerError.settingsLinkUnusable(path: settings.path)) { try installer.install(executable: helper) }
    // The dangling link is left as it was.
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: settings.path) == directory.appendingPathComponent("missing.json").path)
}

@Test func theSupportFolderMustBeAPrivateFolderInsideHome() throws {
    let directory = try bridgeScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let home = directory.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let settings = home.appendingPathComponent("settings.json")
    let helper = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: helper)
    func install(_ support: URL) throws {
        try BridgeInstaller(settingsURL: settings, directory: support, home: home).install(executable: helper)
    }
    let outside = directory.appendingPathComponent("outside")
    #expect(throws: BridgeInstallerError.unsafeSupportDirectory(path: outside.path)) { try install(outside) }
    // A folder others can write to could have the helper swapped underneath it.
    let shared = home.appendingPathComponent("shared")
    try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: shared.path)
    let inShared = shared.appendingPathComponent("Ratok")
    #expect(throws: BridgeInstallerError.unsafeSupportDirectory(path: inShared.path)) { try install(inShared) }
    // A link inside home could point anywhere.
    let elsewhere = directory.appendingPathComponent("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let link = home.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
    let throughLink = link.appendingPathComponent("Ratok")
    #expect(throws: BridgeInstallerError.unsafeSupportDirectory(path: throughLink.path)) { try install(throughLink) }
    let synced = home.appendingPathComponent("Library/Mobile Documents/Ratok")
    #expect(throws: BridgeInstallerError.unsafeSupportDirectory(path: synced.path)) { try install(synced) }
    // A refused connection leaves the settings alone.
    #expect(!FileManager.default.fileExists(atPath: settings.path))
    // A private folder inside home is accepted.
    try install(home.appendingPathComponent("Library/Application Support/Ratok"))
}

@Test func disconnectingRemovesEveryFileTheConnectionCreated() throws {
    let directory = try bridgeScratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = directory.appendingPathComponent("settings.json")
    let support = directory.appendingPathComponent("support")
    let helper = directory.appendingPathComponent("helper")
    try Data("#!/bin/sh\n".utf8).write(to: helper)
    try Data(#"{"statusLine":{"type":"command","command":"echo mine"}}"#.utf8).write(to: settings)
    let installer = BridgeInstaller(settingsURL: settings, directory: support, home: directory)
    try installer.install(executable: helper)
    try ClaudeBridge.capture(Data(#"{"rate_limits":{"five_hour":{"used_percentage":20}}}"#.utf8), directory: support)
    #expect(try FileManager.default.contentsOfDirectory(atPath: support.path).sorted()
        == ["RatokCLI", "claude-limits.json", "claude-statusline.sh", "previous-statusline.json"])
    try installer.uninstall()
    #expect(try FileManager.default.contentsOfDirectory(atPath: support.path).isEmpty)
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? [String: Any]
    #expect((restored?["statusLine"] as? [String: Any])?["command"] as? String == "echo mine")
}

@Test func bothBinariesReadTheSameCommandLineModes() {
    #expect(RatokCommandLine.mode(for: ["RatokCLI", "--capture-claude", "--support-directory", "/tmp/x"])
        == .captureClaude(directory: URL(fileURLWithPath: "/tmp/x")))
    #expect(RatokCommandLine.mode(for: ["Ratok", "--capture-claude"]) == .captureClaude(directory: UsagePaths.support))
    #expect(RatokCommandLine.mode(for: ["Ratok", "--diagnose"]) == .diagnose)
    #expect(RatokCommandLine.mode(for: ["Ratok", "--preview"]) == nil)
    #expect(RatokCommandLine.captureClaude(Data("not json".utf8), directory: FileManager.default.temporaryDirectory) == 1)
}
