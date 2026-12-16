import Darwin
import Foundation

/// A key the dashboard reacts to.
enum Key: Equatable {
    case character(Character)
    case up, down, pageUp, pageDown, home, end, escape, interrupt
}

/// Splits bytes read from a raw-mode terminal into keys. Unknown escape sequences are dropped.
func decodeKeys(_ bytes: [UInt8]) -> [Key] {
    var keys: [Key] = []
    var index = 0
    while index < bytes.count {
        let byte = bytes[index]
        if byte == 0x1B {
            let rest = Array(bytes[(index + 1)...])
            let sequences: [([UInt8], Key)] = [
                (Array("[A".utf8), .up), (Array("[B".utf8), .down), (Array("OA".utf8), .up), (Array("OB".utf8), .down),
                (Array("[5~".utf8), .pageUp), (Array("[6~".utf8), .pageDown),
                (Array("[H".utf8), .home), (Array("[F".utf8), .end), (Array("OH".utf8), .home), (Array("OF".utf8), .end),
            ]
            if let (sequence, key) = sequences.first(where: { rest.starts(with: $0.0) }) {
                keys.append(key)
                index += 1 + sequence.count
            } else if rest.first == UInt8(ascii: "[") || rest.first == UInt8(ascii: "O") {
                // An unrecognized CSI sequence: skip to its final byte.
                var end = index + 2
                while end < bytes.count, !(0x40...0x7E).contains(bytes[end]) { end += 1 }
                index = end + 1
            } else {
                keys.append(.escape)
                index += 1
            }
        } else if byte == 0x03 {
            keys.append(.interrupt)
            index += 1
        } else {
            // Multi-byte UTF-8 characters are not used as keys; take ASCII only.
            if byte < 0x80 { keys.append(.character(Character(UnicodeScalar(byte)))) }
            index += 1
        }
    }
    return keys
}

/// The terminal in full-screen raw mode: the alternate screen, no echo, no line buffering, a hidden
/// cursor. `restore` puts everything back, and runs on exit and on SIGTERM/SIGHUP too.
final class TerminalSession: @unchecked Sendable {
    private var original = termios()
    private var active = false
    private let lock = NSLock()

    static var isInteractive: Bool { isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 }

    static var size: (columns: Int, rows: Int) {
        var size = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0, size.ws_row > 0 else { return (100, 40) }
        return (Int(size.ws_col), Int(size.ws_row))
    }

    func enter() throws {
        guard tcgetattr(STDIN_FILENO, &original) == 0 else { throw POSIXError(.ENOTTY) }
        var raw = original
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw) == 0 else { throw POSIXError(.ENOTTY) }
        lock.withLock { active = true }
        write("\u{1B}[?1049h\u{1B}[?25l\u{1B}[H\u{1B}[2J")
    }

    func restore() {
        let wasActive = lock.withLock { () -> Bool in
            defer { active = false }
            return active
        }
        guard wasActive else { return }
        write("\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l")
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
    }

    /// Draws a whole frame in one write, so the screen does not flicker.
    func draw(_ lines: [String]) {
        var frame = "\u{1B}[H"
        for (index, line) in lines.enumerated() {
            frame += line + "\u{1B}[0m\u{1B}[K"
            if index < lines.count - 1 { frame += "\r\n" }
        }
        frame += "\u{1B}[J"
        write(frame)
    }

    func write(_ text: String) {
        var data = Array(text.utf8)
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeMutableBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress! + offset, $0.count - offset) }
            if written < 0 {
                if errno == EINTR { continue }
                return
            }
            offset += written
        }
    }
}
