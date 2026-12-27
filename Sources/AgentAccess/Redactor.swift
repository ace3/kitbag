import Foundation
import SSHVault

/// Hides secret values in a program's output, also in the forms that programs commonly turn them into.
/// It catches accidents. A command that wants to get a value out can always disguise it in another way.
public struct Redactor: Sendable {
    public static let mark = "‹hidden›"
    /// Shorter values, such as a port or `yes`, are everywhere in normal output.
    static let shortest = 4

    private let forms: [String]
    private let looseForms: [String]

    public init(_ values: [JSONValue]) {
        var forms: Set<String> = [], loose: Set<String> = []
        func add(_ text: String) {
            guard text.utf8.count >= Self.shortest else { return }
            forms.insert(text)
            forms.insert(text.trimmingCharacters(in: .whitespacesAndNewlines))
            // Inside JSON.
            forms.insert(String(JSONValue.string(text).compact.dropFirst().dropLast()))
            forms.insert(String(JSONValue.string(text).compact.dropFirst().dropLast()).replacing("/", with: "\\/"))
            // In a shell's single quotes, as `set` and `set -x` print it.
            forms.insert(text.replacing("'", with: "'\\''"))
            // In an address.
            for allowed in [CharacterSet.alphanumerics.intersection(.init(charactersIn: "\0"..."\u{7F}")).union(.init(charactersIn: "-._~")), .urlUserAllowed, .urlPasswordAllowed, .urlQueryAllowed] {
                if let escaped = text.addingPercentEncoding(withAllowedCharacters: allowed) {
                    loose.insert(escaped)
                    loose.insert(escaped.replacing("%20", with: "+"))
                }
            }
            let bytes = Data(text.utf8)
            loose.insert(bytes.map { String(format: "%02x", $0) }.joined())
            for encoded in Self.base64(bytes) {
                forms.insert(encoded)
                forms.insert(encoded.replacing("+", with: "-").replacing("/", with: "_"))
            }
            // A key's lines, when a program prints them one by one or indented.
            let lines = text.split(whereSeparator: \.isNewline)
            if lines.count > 1 { for line in lines where line.utf8.count >= 12 { forms.insert(line.trimmingCharacters(in: .whitespaces)) } }
        }
        func walk(_ value: JSONValue) {
            switch value {
            case .string(let text): add(text)
            case .number(let digits): add(digits)
            case .object(let fields): add(value.compact); fields.forEach { walk($0.value) }
            case .array(let list): add(value.compact); list.forEach(walk)
            case .bool, .null: break
            }
        }
        values.forEach(walk)
        // Longest first, so that no rest of a longer form is left.
        func sorted(_ forms: Set<String>) -> [String] { forms.filter { $0.utf8.count >= Self.shortest }.sorted { ($0.utf8.count, $0) > ($1.utf8.count, $1) } }
        self.forms = sorted(forms)
        looseForms = sorted(loose)
    }

    /// The value alone, and the part of it that stays the same inside a longer text, such as `user:password`.
    private static func base64(_ bytes: Data) -> [String] {
        [bytes.base64EncodedString().replacing("=", with: "")] + (0..<3).compactMap { offset in
            let encoded = (Data(repeating: 0, count: offset) + bytes).base64EncodedString().replacing("=", with: "")
            let inside = encoded.dropFirst([0, 2, 3][offset]).dropLast((offset + bytes.count) % 3 == 0 ? 0 : 1)
            return inside.count >= 6 ? String(inside) : nil
        }
    }

    public func hide(in text: String) -> String {
        var text = text
        for form in forms { text = text.replacingOccurrences(of: form, with: Self.mark, options: .literal) }
        for form in looseForms { text = text.replacingOccurrences(of: form, with: Self.mark, options: [.literal, .caseInsensitive]) }
        return text
    }
}
