import Foundation

/// Access to the login keychain through the `security` CLI. It is shared with the CLI, so ad-hoc
/// app updates do not change an item's access control.
enum Keychain {
    static func run(_ arguments: [String]) -> (status: Int32, data: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (1, Data()) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
    }

    /// Reads a generic password directly, without prompting the user for access.
    static func read(service: String, account: String? = nil) -> Data? {
        var arguments = ["find-generic-password", "-s", service]
        if let account { arguments += ["-a", account] }
        arguments.append("-w")
        let result = run(arguments)
        return result.status == 0 && !result.data.isEmpty ? result.data : nil
    }
}
