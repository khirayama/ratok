// Accessibility driver for one Ratok process. Built by ax.sh into dist/verify-ratok/ax.
// ax dump <pid> [--full]         print every element of every window: role "title" [desc] =value help=…
//                                (help is cut at 90 characters unless --full)
// ax press <pid> <label>         AXPress the first element whose title or description equals label
// ax wait <pid> <text> [secs]    exit 0 once any element's title/desc/value/help contains text
// ax windowid <pid> [title]      print the CGWindowID of the process's window (for screencapture -l)
import AppKit
import ApplicationServices

func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func text(_ e: AXUIElement, _ name: String) -> String {
    guard let v = attr(e, name) else { return "" }
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return ""
}
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func walk(_ e: AXUIElement, depth: Int = 0, _ visit: (AXUIElement, Int) -> Bool) -> Bool {
    if visit(e, depth) { return true }
    for c in children(e) where walk(c, depth: depth + 1, visit) { return true }
    return false
}
func windows(_ pid: pid_t) -> [AXUIElement] {
    (attr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? []
}
func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!); exit(code)
}

let args = CommandLine.arguments
guard args.count >= 3, let pid = pid_t(args[2]) else { fail("usage: ax dump|press|wait|windowid <pid> ...", 2) }
guard AXIsProcessTrusted() else { fail("this terminal lacks Accessibility permission (System Settings → Privacy & Security → Accessibility)", 3) }

switch args[1] {
case "dump":
    let full = args.contains("--full")
    for w in windows(pid) {
        _ = walk(w) { e, depth in
            let role = text(e, kAXRoleAttribute)
            var line = String(repeating: "  ", count: depth) + role
            let title = text(e, kAXTitleAttribute), desc = text(e, kAXDescriptionAttribute)
            let value = text(e, kAXValueAttribute), help = text(e, kAXHelpAttribute)
            if !title.isEmpty { line += " \"\(title)\"" }
            if !desc.isEmpty { line += " [\(desc)]" }
            if !value.isEmpty { line += " =\(value)" }
            if !help.isEmpty { line += " help=\(help.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(full ? .max : 90))" }
            print(line)
            return false
        }
    }
case "press":
    guard args.count >= 4 else { fail("usage: ax press <pid> <label>", 2) }
    // Windows first, then the whole app (open menus hang off the app element, not a window).
    var target: AXUIElement?
    for root in windows(pid) + [AXUIElementCreateApplication(pid)] where target == nil {
        _ = walk(root) { e, _ in
            guard text(e, kAXTitleAttribute) == args[3] || text(e, kAXDescriptionAttribute) == args[3] else { return false }
            target = e; return true
        }
    }
    guard let target else { fail("no element titled \"\(args[3])\"") }
    let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
    guard result == .success else { fail("AXPress failed: \(result.rawValue)") }
case "wait":
    guard args.count >= 4 else { fail("usage: ax wait <pid> <text> [secs]", 2) }
    let deadline = Date().addingTimeInterval(Double(args.count >= 5 ? args[4] : "20") ?? 20)
    while Date() < deadline {
        for w in windows(pid) {
            let found = walk(w) { e, _ in
                [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute]
                    .contains { text(e, $0).contains(args[3]) }
            }
            if found { exit(0) }
        }
        Thread.sleep(forTimeInterval: 0.5)
    }
    fail("timed out waiting for \"\(args[3])\"")
case "windowid":
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let match = list.first {
        ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
            && (args.count < 4 || ($0[kCGWindowName as String] as? String) == args[3])
    }
    guard let id = match?[kCGWindowNumber as String] as? Int else { fail("no window for pid \(pid)") }
    print(id)
default:
    fail("unknown command \(args[1])", 2)
}
