import Foundation

public enum ImportError: Error, Equatable {
    case empty
    case json(JSONError)
    /// A JSON list or a single value.
    case notAnObject
    /// HashiCorp Vault's answer for a version that was deleted there.
    case deletedInVault
    /// A line of an .env file that sets nothing.
    case line(Int)
    case openQuote(Int)
}

/// Fields read from text that another program wrote.
public struct SecretImport: Equatable, Sendable {
    public enum Source: Sendable { case json, hashiCorp, env }

    public let source: Source
    /// Always an object.
    public let value: JSONValue

    public init(_ text: String) throws {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard let first = text.first(where: { !$0.isWhitespace }) else { throw ImportError.empty }
        guard first == "{" || first == "[" else {
            value = .object(try Self.env(text))
            source = .env
            return
        }
        let json: JSONValue
        do { json = try JSONValue(parsing: text) } catch let error as JSONError { throw ImportError.json(error) }
        guard json.fields != nil else { throw ImportError.notAnObject }
        // What `vault kv get -format=json` prints. Version 2 of its key/value store wraps the fields once more.
        guard json["request_id"] != nil, json["lease_id"] != nil, let data = json["data"] else {
            (source, value) = (.json, json)
            return
        }
        source = .hashiCorp
        if data["metadata"]?["version"] != nil, let inner = data["data"] {
            if inner == .null { throw ImportError.deletedInVault }
            value = inner
        } else {
            value = data
        }
        guard value.fields != nil else { throw ImportError.notAnObject }
    }

    // MARK: .env

    /// `NAME=value` lines as programs commonly read them. `$NAME` inside a value stays as it is.
    private static func env(_ text: String) throws -> [JSONValue.Field] {
        var fields: [JSONValue.Field] = []
        var rest = text.replacing("\r\n", with: "\n")[...], line = 1

        func skipBlanks() { rest = rest.drop { $0 == " " || $0 == "\t" } }
        func takeLine() -> Substring {
            let taken = rest.prefix { $0 != "\n" }
            rest = rest[taken.endIndex...].dropFirst()
            line += 1
            return taken
        }

        while !rest.isEmpty {
            skipBlanks()
            if rest.first == "\n" || rest.first == "#" { _ = takeLine(); continue }
            if rest.isEmpty { break }
            if let export = rest.prefixMatch(of: /export[ \t]+/) { rest = rest[export.range.upperBound...] }
            guard let name = rest.prefixMatch(of: /([A-Za-z_][A-Za-z0-9_.\-]*)[ \t]*=[ \t]*/) else { throw ImportError.line(line) }
            rest = rest[name.range.upperBound...]
            let value: String
            if let quote = rest.first, quote == "\"" || quote == "'" {
                let start = line
                value = try quoted(&rest, quote, &line, start)
                let after = takeLine().trimmingCharacters(in: .whitespaces)
                guard after.isEmpty || after.hasPrefix("#") else { throw ImportError.line(start) }
            } else {
                var plain = takeLine()
                // A # counts as a comment only after a space, so it can be part of a password.
                if plain.first == "#" { plain = "" }
                if let comment = plain.firstRange(of: /[ \t]#/) { plain = plain[..<comment.lowerBound] }
                value = plain.trimmingCharacters(in: .whitespaces)
            }
            // The last one counts, as in a shell.
            fields.removeAll { $0.name == name.1 }
            fields.append(.init(String(name.1), .string(value)))
        }
        guard !fields.isEmpty else { throw ImportError.empty }
        return fields
    }

    /// Single quotes keep everything as it is; double quotes know a few escapes. Both may span lines, as keys do.
    private static func quoted(_ rest: inout Substring, _ quote: Character, _ line: inout Int, _ start: Int) throws -> String {
        rest = rest.dropFirst()
        var value = ""
        while let character = rest.popFirst() {
            if character == quote { return value }
            if character == "\n" { line += 1 }
            guard quote == "\"", character == "\\", let next = rest.first else { value.append(character); continue }
            rest = rest.dropFirst()
            switch next {
            case "n": value.append("\n")
            case "r": value.append("\r")
            case "t": value.append("\t")
            case "\"", "\\", "$": value.append(next)
            default:
                if next == "\n" { line += 1 }
                value.append("\\")
                value.append(next)
            }
        }
        throw ImportError.openQuote(start)
    }
}
