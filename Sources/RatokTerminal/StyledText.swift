import Foundation

/// SGR attributes for one run of text. Kept apart from the text so a line can be cut to the
/// terminal width without breaking an escape sequence, and printed without color when asked.
public struct TextStyle: Equatable, Sendable {
    public var codes: [String]
    public init(_ codes: [String] = []) { self.codes = codes }
    public static let plain = TextStyle()
    public static let bold = TextStyle(["1"])
    public static let dim = TextStyle(["2"])
    public static let reverse = TextStyle(["7"])
    public static let red = TextStyle(["31"])
    public static let yellow = TextStyle(["33"])
    public static func + (lhs: Self, rhs: Self) -> Self { TextStyle(lhs.codes + rhs.codes) }
}

public struct Span: Equatable, Sendable {
    public var text: String
    public var style: TextStyle
    public init(_ text: String, _ style: TextStyle = .plain) { self.text = text; self.style = style }
}

public struct StyledLine: Equatable, Sendable, ExpressibleByStringLiteral {
    public var spans: [Span]
    public init(_ spans: [Span] = []) { self.spans = spans }
    public init(stringLiteral value: String) { spans = [Span(value)] }

    public var plainText: String { spans.map(\.text).joined() }
    public var width: Int { spans.reduce(0) { $0 + displayWidth($1.text) } }

    public static func + (lhs: Self, rhs: Self) -> Self { StyledLine(lhs.spans + rhs.spans) }
    public static func + (lhs: Self, rhs: Span) -> Self { StyledLine(lhs.spans + [rhs]) }

    /// The line cut to `limit` columns, ending in "…" when something was cut.
    public func truncated(to limit: Int) -> StyledLine {
        guard width > limit else { return self }
        guard limit > 0 else { return StyledLine() }
        var remaining = limit - 1
        var result: [Span] = []
        var lastStyle = TextStyle.plain
        outer: for span in spans {
            var text = ""
            for character in span.text {
                let columns = displayWidth(character)
                if columns > remaining { result.append(Span(text, span.style)); lastStyle = span.style; break outer }
                text.append(character)
                remaining -= columns
            }
            result.append(Span(text, span.style))
            lastStyle = span.style
        }
        return StyledLine(result + [Span("…", lastStyle)])
    }

    /// The line padded with spaces to `columns`, or cut to fit.
    public func padded(to columns: Int) -> StyledLine {
        let current = width
        if current > columns { return truncated(to: columns) }
        return self + Span(String(repeating: " ", count: columns - current))
    }

    public func rendered(color: Bool) -> String {
        spans.map { span in
            guard color, !span.style.codes.isEmpty, !span.text.isEmpty else { return span.text }
            return "\u{1B}[\(span.style.codes.joined(separator: ";"))m\(span.text)\u{1B}[0m"
        }.joined()
    }
}

/// Columns a terminal gives the text: East Asian wide and fullwidth characters take two, combining
/// marks none. Ambiguous-width symbols such as "·", "…" and the block elements count as one, as
/// Terminal.app and iTerm2 draw them by default.
public func displayWidth(_ text: String) -> Int {
    text.reduce(0) { $0 + displayWidth($1) }
}

func displayWidth(_ character: Character) -> Int {
    guard let first = character.unicodeScalars.first else { return 0 }
    if first.properties.generalCategory == .nonspacingMark || first.properties.generalCategory == .enclosingMark { return 0 }
    if first.value < 0x20 || (0x7F..<0xA0).contains(first.value) { return 0 }
    // An emoji presentation selector makes a symbol two columns wide.
    if character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
    return isWide(first.value) ? 2 : 1
}

private func isWide(_ value: UInt32) -> Bool {
    switch value {
    case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
         0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
         0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
        true
    default:
        false
    }
}
