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

    /// Adds or updates a generic password. `security -i` reads the command from stdin, and `-X`
    /// takes the password as hex, so the secret never appears in the process arguments where any
    /// local process could read it from the process table. `keychain` is for tests only.
    static func add(service: String, account: String, password: String, keychain: String? = nil) -> Int32 {
        let hex = password.utf8.map { String(format: "%02x", $0) }.joined()
        let destination = keychain.map { " \($0)" } ?? ""
        let command = "add-generic-password -U -s \(service) -a \(account) -X \(hex)\(destination)\n"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["-i"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return 1 }
        try? input.fileHandleForWriting.write(contentsOf: Data(command.utf8))
        try? input.fileHandleForWriting.close()
        _ = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus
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
