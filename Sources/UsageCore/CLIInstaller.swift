import Darwin
import Foundation

/// State of the `~/.local/bin/ratok` symbolic link.
public enum CLIInstallStatus: Equatable, Sendable {
    case notInstalled
    case installed
    case pointsElsewhere(target: String)
    case conflict
}

/// Errors thrown when installing or removing the `ratok` CLI symlink.
public enum CLIInstallerError: Error, Equatable, Sendable {
    case missingExecutable(path: String)
    case existingFileConflict(path: String)
}

/// Safely installs and removes the `~/.local/bin/ratok` symbolic link pointing to `RatokCLI`.
public struct CLIInstaller: Sendable {
    public let linkURL: URL

    public init(linkURL: URL = UsagePaths.cliLink) {
        self.linkURL = linkURL
    }

    public func status(for executable: URL?) -> CLIInstallStatus {
        var info = stat()
        guard lstat(linkURL.path, &info) == 0 else {
            return errno == ENOENT ? .notInstalled : .conflict
        }
        guard info.st_mode & S_IFMT == S_IFLNK,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else {
            return .conflict
        }
        let resolvedTarget = URL(fileURLWithPath: destination, relativeTo: linkURL.deletingLastPathComponent())
            .resolvingSymlinksInPath().standardizedFileURL
        if let executable {
            let resolvedExec = executable.resolvingSymlinksInPath().standardizedFileURL
            if resolvedTarget == resolvedExec && FileManager.default.isExecutableFile(atPath: resolvedExec.path) {
                return .installed
            }
        }
        return Self.isRatokTarget(destination) ? .pointsElsewhere(target: destination) : .conflict
    }

    public func install(executable: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw CLIInstallerError.missingExecutable(path: executable.path)
        }
        let target = executable.resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        let exists = lstat(linkURL.path, &info) == 0
        if exists {
            guard info.st_mode & S_IFMT == S_IFLNK,
                  let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else {
                throw CLIInstallerError.existingFileConflict(path: linkURL.path)
            }
            let resolvedExisting = URL(fileURLWithPath: destination, relativeTo: linkURL.deletingLastPathComponent())
                .resolvingSymlinksInPath().standardizedFileURL
            guard resolvedExisting == target || Self.isRatokTarget(destination) else {
                throw CLIInstallerError.existingFileConflict(path: linkURL.path)
            }
        } else if errno != ENOENT {
            throw CLIInstallerError.existingFileConflict(path: linkURL.path)
        }

        let parent = linkURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        if !exists {
            guard Darwin.symlink(target.path, linkURL.path) == 0 else {
                if errno == EEXIST {
                    throw CLIInstallerError.existingFileConflict(path: linkURL.path)
                }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return
        }

        let temporary = parent.appendingPathComponent(".ratok-\(UUID().uuidString)")
        guard Darwin.symlink(target.path, temporary.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard Darwin.rename(temporary.path, linkURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func uninstall() throws {
        var info = stat()
        guard lstat(linkURL.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw CLIInstallerError.existingFileConflict(path: linkURL.path)
        }
        guard info.st_mode & S_IFMT == S_IFLNK,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path),
              Self.isRatokTarget(destination) else {
            throw CLIInstallerError.existingFileConflict(path: linkURL.path)
        }
        guard Darwin.unlink(linkURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func isRatokTarget(_ destination: String) -> Bool {
        URL(fileURLWithPath: destination).lastPathComponent == "RatokCLI"
    }
}
