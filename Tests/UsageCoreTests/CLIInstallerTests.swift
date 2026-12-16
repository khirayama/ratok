import Foundation
import Testing
@testable import UsageCore

private func makeExecutable(at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

@Test func cliInstallerInstallsUpdatesAndUninstallsSymlink() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin")
    let link = bin.appendingPathComponent("ratok")
    let execA = root.appendingPathComponent("app-a/Contents/Helpers/RatokCLI")
    let execB = root.appendingPathComponent("app-b/Contents/Helpers/RatokCLI")
    try makeExecutable(at: execA)
    try makeExecutable(at: execB)

    let installer = CLIInstaller(linkURL: link)
    #expect(installer.status(for: execA) == .notInstalled)

    try installer.install(executable: execA)
    #expect(installer.status(for: execA) == .installed)
    #expect(installer.status(for: execB) == .pointsElsewhere(target: execA.resolvingSymlinksInPath().standardizedFileURL.path))

    try installer.install(executable: execB)
    #expect(installer.status(for: execB) == .installed)

    try installer.uninstall()
    #expect(installer.status(for: execB) == .notInstalled)
    // Calling uninstall again when already absent is a no-op.
    try installer.uninstall()
}

@Test func cliInstallerPreservesExistingBinPermissions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let bin = root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    let exec = root.appendingPathComponent("RatokCLI")
    try makeExecutable(at: exec)

    let installer = CLIInstaller(linkURL: bin.appendingPathComponent("ratok"))
    try installer.install(executable: exec)
    let perms = try #require(FileManager.default.attributesOfItem(atPath: bin.path)[.posixPermissions] as? Int)
    #expect(perms == 0o755)
}

@Test func cliInstallerRefusesNonRatokFilesAndSymlinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let exec = root.appendingPathComponent("RatokCLI")
    try makeExecutable(at: exec)
    let link = root.appendingPathComponent("bin/ratok")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)

    // Regular file conflict
    try Data("custom".utf8).write(to: link)
    let installer = CLIInstaller(linkURL: link)
    #expect(installer.status(for: exec) == .conflict)
    #expect(throws: CLIInstallerError.existingFileConflict(path: link.path)) {
        try installer.install(executable: exec)
    }
    #expect(throws: CLIInstallerError.existingFileConflict(path: link.path)) {
        try installer.uninstall()
    }
    #expect(try Data(contentsOf: link) == Data("custom".utf8))

    // Unrelated symlink conflict
    try FileManager.default.removeItem(at: link)
    let other = root.appendingPathComponent("other-tool")
    try makeExecutable(at: other)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    #expect(installer.status(for: exec) == .conflict)
    #expect(throws: CLIInstallerError.existingFileConflict(path: link.path)) {
        try installer.install(executable: exec)
    }
}

@Test func cliInstallerRejectsMissingExecutable() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("RatokCLI")
    let installer = CLIInstaller(linkURL: root.appendingPathComponent("bin/ratok"))
    #expect(throws: CLIInstallerError.missingExecutable(path: missing.path)) {
        try installer.install(executable: missing)
    }
}
