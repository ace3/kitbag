import Foundation

public struct JSONError: Error, Equatable {
    public let line: Int
    public let reason: String

    public init(line: Int, reason: String) {
        self.line = line
        self.reason = reason
    }
}

/// JSON as it was written: fields keep their order and numbers every digit, which Foundation's reader loses.
public enum JSONValue: Hashable, Sendable {
    public struct Field: Hashable, Sendable {
        public var name: String
        public var value: JSONValue
        public init(_ name: String, _ value: JSONValue) {
            self.name = name
            self.value = value
        }
    }

    case object([Field])
    case array([JSONValue])
    case string(String)
    /// The digits as written.
    case number(String)
    case bool(Bool)
    case null

    public init(parsing text: String) throws {
        var reader = Reader(bytes: Array(text.utf8))
        self = try reader.document()
    }

    /// `nil` unless this is an object.
    public var fields: [Field]? { if case .object(let fields) = self { fields } else { nil } }

    public subscript(name: String) -> JSONValue? { fields?.first { $0.name == name }?.value }

    // MARK: Writing

    /// On one line.
    public var compact: String { write(indent: nil) }
    /// One field per line, for reading and editing.
    public var pretty: String { write(indent: 0) }

    private func write(indent: Int?) -> String {
        func list(_ parts: [String], _ open: String, _ close: String) -> String {
            guard !parts.isEmpty else { return open + close }
            guard let indent else { return open + parts.joined(separator: ",") + close }
            let space = String(repeating: "  ", count: indent + 1)
            return "\(open)\n\(space)\(parts.joined(separator: ",\n\(space)"))\n\(space.dropLast(2))\(close)"
        }
        let next = indent.map { $0 + 1 }
        return switch self {
        case .object(let fields): list(fields.map { Self.quoted($0.name) + (indent == nil ? ":" : ": ") + $0.value.write(indent: next) }, "{", "}")
        case .array(let values): list(values.map { $0.write(indent: next) }, "[", "]")
        case .string(let text): Self.quoted(text)
        case .number(let digits): digits
        case .bool(let isTrue): isTrue ? "true" : "false"
        case .null: "null"
        }
    }

    private static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case _ where scalar.value < 0x20: result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    // MARK: Reading

    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        var line = 1

        private var byte: UInt8? { index < bytes.count ? bytes[index] : nil }
        private func problem(_ reason: String) -> JSONError { JSONError(line: line, reason: reason) }

        private mutating func skipSpace() {
            while let byte, [0x20, 0x09, 0x0A, 0x0D].contains(byte) {
                if byte == 0x0A { line += 1 }
                index += 1
            }
        }

        private mutating func take(_ character: Character) -> Bool {
            guard byte == character.asciiValue else { return false }
            index += 1
            return true
        }

        mutating func document() throws -> JSONValue {
            let value = try value(depth: 0)
            skipSpace()
            guard byte == nil else { throw problem("There is more text after the end.") }
            return value
        }

        private mutating func value(depth: Int) throws -> JSONValue {
            guard depth < 64 else { throw problem("It is nested too deeply.") }
            skipSpace()
            switch byte {
            case nil: throw problem("The text ends too early.")
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            default: return try word()
            }
        }

        private mutating func object(depth: Int) throws -> JSONValue {
            index += 1
            var fields: [Field] = [], names: Set<String> = []
            skipSpace()
            if take("}") { return .object([]) }
            while true {
                skipSpace()
                guard byte == UInt8(ascii: "\"") else { throw problem("A field name in double quotes is missing.") }
                let name = try string()
                // Which of the two would count is anybody's guess.
                guard names.insert(name).inserted else { throw problem("“\(name)” is there twice.") }
                skipSpace()
                guard take(":") else { throw problem("A colon is missing after “\(name)”.") }
                fields.append(Field(name, try value(depth: depth + 1)))
                skipSpace()
                if take("}") { return .object(fields) }
                guard take(",") else { throw problem("A comma or } is missing.") }
            }
        }

        private mutating func array(depth: Int) throws -> JSONValue {
            index += 1
            var values: [JSONValue] = []
            skipSpace()
            if take("]") { return .array([]) }
            while true {
                values.append(try value(depth: depth + 1))
                skipSpace()
                if take("]") { return .array(values) }
                guard take(",") else { throw problem("A comma or ] is missing.") }
            }
        }

        private mutating func word() throws -> JSONValue {
            let start = index
            while let byte, !" \t\r\n,:{}[]\"".utf8.contains(byte) { index += 1 }
            let word = String(decoding: bytes[start..<index], as: UTF8.self)
            switch word {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default:
                guard word.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+\-]?[0-9]+)?/) != nil else {
                    // The word may be part of a secret, so it isn't repeated.
                    throw problem(word.isEmpty ? "A value is missing." : "Text needs double quotes around it.")
                }
                return .number(word)
            }
        }

        private mutating func string() throws -> String {
            index += 1
            var text: [UInt8] = []
            while true {
                guard let byte else { throw problem("A closing quote is missing.") }
                index += 1
                switch byte {
                case UInt8(ascii: "\""): return String(decoding: text, as: UTF8.self)
                case UInt8(ascii: "\\"): text += try escape()
                case 0..<0x20: throw problem("A line break or tab inside quotes has to be written as \\n or \\t.")
                default: text.append(byte)
                }
            }
        }

        private mutating func escape() throws -> [UInt8] {
            guard let byte else { throw problem("A closing quote is missing.") }
            index += 1
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return [byte]
            case UInt8(ascii: "n"): return [0x0A]
            case UInt8(ascii: "r"): return [0x0D]
            case UInt8(ascii: "t"): return [0x09]
            case UInt8(ascii: "b"): return [0x08]
            case UInt8(ascii: "f"): return [0x0C]
            case UInt8(ascii: "u"):
                var units = [try hex()]
                if UTF16.isLeadSurrogate(units[0]), index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                    index += 2
                    units.append(try hex())
                }
                guard let text = String(validating: units, as: UTF16.self) else { throw problem("A \\u code isn’t a character.") }
                return Array(text.utf8)
            default: throw problem("A backslash has to be written as \\\\.")
            }
        }

        private mutating func hex() throws -> UInt16 {
            guard index + 4 <= bytes.count, bytes[index..<index + 4].allSatisfy({ UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 || UInt8(ascii: "a")...UInt8(ascii: "f") ~= $0 | 0x20 }),
                  let unit = UInt16(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else { throw problem("A \\u code needs four digits.") }
            index += 4
            return unit
        }
    }
}
