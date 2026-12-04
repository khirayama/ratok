import Foundation

public enum ClaudeBridge {
    public static func capture(_ data: Data, directory: URL = UsagePaths.support, now: Date = Date()) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let rate = object["rate_limits"] as? [String: Any] ?? [:]
        let target = directory.appendingPathComponent("claude-limits.json")
        let previous = (try? Data(contentsOf: target)).flatMap { try? JSONDecoder().decode(LimitSnapshot.self, from: $0) }
        var captured = false
        let windows = [("five_hour", "5時間"), ("seven_day", "週間"), ("spend_limit", "追加利用")].compactMap { key, title -> LimitWindow? in
            guard let value = rate[key] as? [String: Any],
                  let percent = value["used_percentage"] as? Double, percent.isFinite else {
                guard var carried = previous?.windows.first(where: { $0.id == key }) else { return nil }
                // Old files have no per-window time; the snapshot's time is the best bound.
                if carried.observedAt == nil { carried.observedAt = previous?.observedAt }
                return carried
            }
            captured = true
            return LimitWindow(id: key, title: title, usedPercent: max(0, percent),
                               resetsAt: (value["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:)),
                               observedAt: now)
        }
        // Status lines rendered before a session's first response carry no rate_limits; keep the last known values.
        guard captured else { return }
        // A window carried through other windows' updates keeps its original time. Age it out
        // instead of showing a figure the status line has stopped providing.
        let current = windows.filter { window in
            guard let observedAt = window.observedAt else { return true }
            return now.timeIntervalSince(observedAt) <= 15 * 60
        }
        try PrivateFile.prepareDirectory(directory)
        let snapshot = LimitSnapshot(windows: current, observedAt: now)
        try PrivateFile.write(JSONEncoder().encode(snapshot), to: target)
    }
}

/// Why the status line connection was refused. The app words these in the user's language.
public enum BridgeInstallerError: Error, Equatable, Sendable {
    /// `settings.json` is a symbolic link whose target is missing, not a regular file, or not the user's own.
    case settingsLinkUnusable(path: String)
    /// The folder for the wrapper and helper could be changed by someone else, or is synced elsewhere.
    case unsafeSupportDirectory(path: String)
}

public struct BridgeInstaller: Sendable {
    public let settingsURL: URL
    public let directory: URL
    /// Where older releases kept the wrapper and its backup.
    public let legacyDirectory: URL
    /// The support folder must lie inside this folder; Claude Code runs the files it holds.
    public let home: URL
    public init(settingsURL: URL = UsagePaths.claude.appendingPathComponent("settings.json"),
                directory: URL = UsagePaths.support,
                legacyDirectory: URL = UsagePaths.legacySupport,
                home: URL = UsagePaths.home) {
        self.settingsURL = settingsURL; self.directory = directory; self.legacyDirectory = legacyDirectory
        self.home = home
    }
    private var wrapper: URL { directory.appendingPathComponent("claude-statusline.sh") }
    private var backup: URL { directory.appendingPathComponent("previous-statusline.json") }
    private var command: String { "/bin/sh " + Self.quote(wrapper.path) }
    private var legacyWrapper: URL { legacyDirectory.appendingPathComponent("claude-statusline.sh") }
    private var legacyBackup: URL { legacyDirectory.appendingPathComponent("previous-statusline.json") }
    private var legacyCommand: String { "/bin/sh " + Self.quote(legacyWrapper.path) }

    public var installed: Bool {
        guard let settings = try? readSettings(), let status = settings["statusLine"] as? [String: Any],
              let installedCommand = status["command"] as? String,
              installedCommand == command || installedCommand == legacyCommand else { return false }
        // A deleted or non-executable copy means Claude Code cannot run the status line, so the
        // settings command alone is not proof that the integration works.
        let target = installedCommand == legacyCommand ? legacyDirectory : directory
        return FileManager.default.isExecutableFile(atPath: target.appendingPathComponent("RatokCLI").path)
            && FileManager.default.isExecutableFile(atPath: target.appendingPathComponent("claude-statusline.sh").path)
    }

    public func install(executable: URL) throws {
        var settings = try readSettings()
        let previous = settings["statusLine"] as? [String: Any]
        let installedCommand = previous?["command"] as? String
        if installedCommand == command {
            // Already connected: repair files a cleanup tool may have removed. The original
            // status line backup and the user's settings stay untouched.
            try writeFiles(executable: executable, originalCommand: backedUpStatusLine()?["command"] as? String)
            return
        }
        // A legacy installation's settings command is Ratok's own wrapper, so its backup holds
        // the user's original status line.
        let original = installedCommand == legacyCommand ? backedUpStatusLine() : previous
        try writeFiles(executable: executable, originalCommand: original?["command"] as? String)
        let saved: [String: Any] = ["statusLine": original ?? NSNull()]
        try PrivateFile.write(JSONSerialization.data(withJSONObject: saved, options: [.prettyPrinted, .sortedKeys]), to: backup)
        var status = previous ?? [:]
        status["type"] = "command"; status["command"] = command
        settings["statusLine"] = status
        try writeSettings(settings)
    }

    /// Writes the helper and the wrapper. Called on install and to repair a deleted copy.
    private func writeFiles(executable: URL, originalCommand: String?) throws {
        try prepareSupportDirectory(directory)
        let helper = directory.appendingPathComponent("RatokCLI")
        if executable.standardizedFileURL != helper.standardizedFileURL {
            let executableData = try Data(contentsOf: executable)
            if (try? Data(contentsOf: helper)) != executableData {
                try PrivateFile.write(executableData, to: helper, permissions: 0o700)
            }
        }
        let output = originalCommand.map { "/bin/sh -c \(Self.quote($0)) < \"$ratok_input\"" }
            ?? "printf 'Claude · Ratok\\n'"
        let script = """
        #!/bin/sh
        # Ratok captures only rate-limit fields, then preserves the original status line.
        umask 077
        ratok_input=$(/usr/bin/mktemp -t ratok-statusline) || exit 1
        trap '/bin/rm -f "$ratok_input"' EXIT HUP INT TERM
        /bin/cat > "$ratok_input"
        \(Self.quote(helper.path)) --capture-claude --support-directory \(Self.quote(directory.path)) < "$ratok_input" 2>/dev/null
        \(output)
        """
        try PrivateFile.write(Data(script.utf8), to: wrapper, permissions: 0o700)
    }

    /// The status line the user had before connecting, from this directory or a legacy one.
    private func backedUpStatusLine() -> [String: Any]? {
        for url in [backup, legacyBackup] {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let status = object["statusLine"] as? [String: Any] else { continue }
            return status
        }
        return nil
    }

    /// Replaces the helper binary the status line runs. `install` skips an installation whose
    /// command already matches, so without this the helper copied at install time would keep
    /// running the old app after an update.
    public func refreshHelper(executable: URL) throws {
        guard let settings = try? readSettings(),
              let installedCommand = (settings["statusLine"] as? [String: Any])?["command"] as? String,
              installedCommand == command || installedCommand == legacyCommand else { return }
        let target = installedCommand == legacyCommand ? legacyDirectory : directory
        let helper = target.appendingPathComponent("RatokCLI")
        guard executable.standardizedFileURL != helper.standardizedFileURL else { return }
        let executableData = try Data(contentsOf: executable)
        guard (try? Data(contentsOf: helper)) != executableData else { return }
        try prepareSupportDirectory(target)
        try PrivateFile.write(executableData, to: helper, permissions: 0o700)
    }

    /// Claude Code runs the wrapper and helper in this folder on every status line, so nobody else
    /// may be able to replace them: the folder must sit inside the home folder on a local volume,
    /// outside synced folders, with no symbolic link on the way and every folder below the home
    /// folder owned by the user and closed to writes by others.
    func prepareSupportDirectory(_ directory: URL) throws {
        let unsafe = BridgeInstallerError.unsafeSupportDirectory(path: directory.path)
        let homePath = home.standardizedFileURL.path
        let path = directory.standardizedFileURL.path
        guard path.hasPrefix(homePath + "/") else { throw unsafe }
        for synced in ["/Library/Mobile Documents/", "/Library/CloudStorage/"] where (path + "/").contains(synced) {
            throw unsafe
        }
        let components = path.dropFirst(homePath.count + 1).split(separator: "/")
        var current = URL(fileURLWithPath: homePath, isDirectory: true)
        for (index, component) in components.enumerated() {
            current.appendPathComponent(String(component), isDirectory: true)
            var info = stat()
            guard lstat(current.path, &info) == 0 else {
                // A folder that does not exist yet is created by the user's own process below.
                if errno == ENOENT { break }
                throw unsafe
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { throw unsafe }
            // The support folder itself is closed to others below; the folders above it must be already.
            if index < components.count - 1, info.st_mode & (S_IWGRP | S_IWOTH) != 0 { throw unsafe }
        }
        try PrivateFile.prepareDirectory(directory)
        let local = try? directory.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
        guard local != false else { throw unsafe }
    }

    public func uninstall() throws {
        var settings = try readSettings()
        guard let status = settings["statusLine"] as? [String: Any],
              let installedCommand = status["command"] as? String,
              installedCommand == command || installedCommand == legacyCommand else { return }
        let backupURL = installedCommand == legacyCommand ? legacyBackup : backup
        // The backup may have been removed or damaged; restoring a safe state still beats
        // leaving Ratok's command installed and failing on every status line.
        let saved = (try? Data(contentsOf: backupURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if let previous = saved?["statusLine"], !(previous is NSNull) { settings["statusLine"] = previous }
        else { settings.removeValue(forKey: "statusLine") }
        try writeSettings(settings)
        // Nothing of Ratok's stays behind: the wrapper and helper would otherwise keep capturing
        // limits for Claude Code sessions started before the disconnect. Those sessions show no
        // status line until they restart, because their command no longer exists. Files can live
        // in either directory after an upgrade.
        for directory in [directory, legacyDirectory] {
            for name in Self.ownedFiles {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }

    /// Every file the connection creates in a support directory.
    static let ownedFiles = ["claude-statusline.sh", "RatokCLI", "previous-statusline.json", "claude-limits.json"]

    private func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        guard let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return settings
    }
    private func writeSettings(_ settings: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        // Settings may contain secrets. Never retain group/world access from older files.
        try PrivateFile.write(data, to: try settingsWriteTarget())
    }

    /// Where the settings are written. A dotfiles manager may link `settings.json` to a file in a
    /// repository: the link stays, and the file it points to is replaced, provided that file is a
    /// regular file the user owns. Any other link is refused rather than followed or overwritten.
    func settingsWriteTarget() throws -> URL {
        let attributes = try? FileManager.default.attributesOfItem(atPath: settingsURL.path)
        guard attributes?[.type] as? FileAttributeType == .typeSymbolicLink else {
            try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            return settingsURL
        }
        let target = settingsURL.resolvingSymlinksInPath()
        guard let resolved = try? FileManager.default.attributesOfItem(atPath: target.path),
              resolved[.type] as? FileAttributeType == .typeRegular,
              (resolved[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
            throw BridgeInstallerError.settingsLinkUnusable(path: settingsURL.path)
        }
        return target
    }
    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
