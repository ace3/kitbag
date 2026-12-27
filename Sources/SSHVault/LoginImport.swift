import Foundation

/// Reads the CSV file that 1Password, LastPass, Chrome and most others export.
public struct LoginImport: Equatable, Sendable {
    public enum Problem: Error, Equatable {
        case empty
        /// The first line doesn't name a password column.
        case unknownColumns
        case openQuote
    }

    public let logins: [Login.Content]

    private static let columns: [String: WritableKeyPath<Login.Content, String> & Sendable] = [
        "title": \.title, "name": \.title, "account": \.title,
        "username": \.username, "login_username": \.username, "login": \.username, "user name": \.username, "email": \.username,
        "password": \.password, "login_password": \.password,
        "otpauth": \.codeKey, "totp": \.codeKey, "login_totp": \.codeKey, "one-time password": \.codeKey,
        "notes": \.notes, "note": \.notes, "extra": \.notes, "comments": \.notes,
    ]
    private static let addresses: Set<String> = ["url", "urls", "website", "login_uri", "web site"]
    /// Says nothing about signing in.
    private static let ignored: Set<String> = ["favorite", "fav", "archived", "reprompt", "type"]

    /// Needn't be hidden. Anything else might be a PIN.
    private static let plain: Set<String> = ["tags", "grouping", "folder"]

    public init(_ text: String) throws {
        var rows = try Self.rows(text)
        guard !rows.isEmpty else { throw Problem.empty }
        let names = rows.removeFirst().map { $0.trimmingCharacters(in: .whitespaces) }, keys = names.map { $0.lowercased() }
        guard keys.contains("password") || keys.contains("login_password") else { throw Problem.unknownColumns }
        logins = rows.compactMap { row in
            var content = Login.Content()
            for (index, value) in row.enumerated() where index < keys.count && !value.isEmpty {
                let key = keys[index]
                if let path = Self.columns[key], content[keyPath: path].isEmpty {
                    content[keyPath: path] = value
                } else if Self.addresses.contains(key) {
                    // LastPass uses http://sn for a note.
                    content.websites = value == "http://sn" ? [] : value.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
                } else if !Self.ignored.contains(key) {
                    content.fields.append(.init(name: names[index].isEmpty ? "Column \(index + 1)" : names[index], value: value, isHidden: !Self.plain.contains(key)))
                }
            }
            if content.title.isEmpty { content.title = content.websites.first.flatMap { Website($0)?.host } ?? content.username }
            return content == Login.Content() ? nil : content
        }
        guard !logins.isEmpty else { throw Problem.empty }
    }

    /// Without those that are there already.
    public func new(besides known: [Login.Content]) -> [Login.Content] {
        struct Key: Hashable { let title, username, password: String }
        var seen = Set(known.map { Key(title: $0.title, username: $0.username, password: $0.password) })
        return logins.filter { seen.insert(Key(title: $0.title, username: $0.username, password: $0.password)).inserted }
    }

    /// Values in quotes may have commas, line ends and doubled quotes.
    static func rows(_ text: String) throws -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], value = "", isQuoted = false
        // By scalar: a carriage return with a line feed would otherwise be one character.
        var rest = text.unicodeScalars.drop { $0 == "\u{FEFF}" }
        func isEmpty(_ row: [String]) -> Bool { row.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        while let next = rest.popFirst() {
            if isQuoted {
                if next != "\"" { value.unicodeScalars.append(next) } else if rest.first == "\"" { value.unicodeScalars.append(rest.removeFirst()) } else { isQuoted = false }
                continue
            }
            switch next {
            case "\"" where value.isEmpty: isQuoted = true
            case ",":
                row.append(value)
                value = ""
            case "\r" where rest.first == "\n": break
            case "\n", "\r":
                rows.append(row + [value])
                (row, value) = ([], "")
            default: value.unicodeScalars.append(next)
            }
        }
        guard !isQuoted else { throw Problem.openQuote }
        return (rows + [row + [value]]).filter { !isEmpty($0) }
    }
}
