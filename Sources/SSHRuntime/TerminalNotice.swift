import Foundation

/// What a program in a terminal wants to tell. It may come from a server, so it is never shown as it arrived.
public struct TerminalNotice: Equatable, Sendable {
    public let title: String
    public let text: String

    /// `nil` if nothing readable is left.
    public init?(title: String, text: String) {
        let title = Self.cleaned(title, limit: 60), text = Self.cleaned(text, limit: 240)
        if title.isEmpty, text.isEmpty { return nil }
        // Many programs send only one of the two.
        (self.title, self.text) = text.isEmpty ? ("", title) : (title, text)
    }

    /// One line, without characters that hide or reorder others.
    private static func cleaned(_ text: String, limit: Int) -> String {
        let scalars = text.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            // Joins emoji such as 👩‍💻.
            case .format where scalar.value != 0x200D: " "
            default: scalar
            }
        }
        let line = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? line.prefix(limit - 1) + "…" : line
    }
}

/// Keeps a program from filling the screen with notifications.
public struct NoticeLimit: Sendable {
    public static let count = 5
    public static let period = Duration.seconds(60)
    private var shown: [ContinuousClock.Instant] = []

    public init() {}

    /// Whether one more may be shown now. If so, it counts.
    public mutating func allows(at now: ContinuousClock.Instant = .now) -> Bool {
        shown.removeAll { $0.duration(to: now) >= Self.period }
        guard shown.count < Self.count else { return false }
        shown.append(now)
        return true
    }
}
