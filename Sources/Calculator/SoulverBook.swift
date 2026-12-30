import Foundation

/// The sheets of a Soulver 3 sheetbook, as text for this calculator.
public struct SoulverBook: Sendable {
    public struct Page: Sendable, Equatable {
        /// Empty for the sheets that are in no folder.
        public var folder: String
        /// Its first line, as in Soulver.
        public var title: String
        public var text: String
        public var edited: Date?
        public var made: Date?
        public var isPinned = false
        /// The lines Soulver has an answer for, and how many of those have the same answer here.
        public var answered = 0
        public var same = 0
    }

    public enum Problem: Error { case notABook }

    public private(set) var pages: [Page] = []
    /// Soulver's names for every sheet, as lines such as `unit = 10^3`.
    public private(set) var names: [String] = []
    /// How many sheets were in Soulver's trash. They are left out.
    public private(set) var trashed = 0

    public var answered: Int { pages.reduce(0) { $0 + $1.answered } }
    public var same: Int { pages.reduce(0) { $0 + $1.same } }

    private struct File: Decodable {
        struct Customization: Decodable {
            struct Name: Decodable { var name: String?; var value: String? }
            var globalVariables: [Name]?
        }
        struct Store: Decodable {
            struct Folder: Decodable { var name: String?; var sheets: [Entry]? }
            var folders: [Folder]
        }
        struct Entry: Decodable { var content: String?; var isPinned: Bool?; var modificationDate: Double?; var creationDate: Double? }
        struct Content: Decodable {
            struct Section: Decodable { var lines: [Line]? }
            var sections: [Section]?
        }
        struct Line: Decodable {
            struct Reference: Decodable { var UID: String? }
            var expression: String?
            var rawResult: String?
            var lineReference: Reference?
        }
        var customization: Customization?
        var store: Store
    }

    /// `data` is what the `.sheetbook` file holds.
    public init(_ data: Data) throws {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw Problem.notABook }
        names = (file.customization?.globalVariables ?? []).compactMap { name in
            guard let key = name.name?.trimmingCharacters(in: .whitespaces), let value = name.value?.trimmingCharacters(in: .whitespaces), !key.isEmpty, !value.isEmpty, !key.contains(where: \.isNewline), !value.contains(where: \.isNewline) else { return nil }
            return "\(key) = \(value)"
        }
        let shared = Sheet(names.joined(separator: "\n")).names
        for folder in file.store.folders {
            let sheets = (folder.sheets ?? []).filter { $0.content != nil }
            if folder.name == "SV_TRASH" { trashed += sheets.count; continue }
            let name = folder.name == "SV_GENERAL" ? "" : Self.folderName(folder.name ?? "")
            for sheet in sheets {
                guard let content = Data(base64Encoded: sheet.content ?? ""), let lines = (try? JSONDecoder().decode(File.Content.self, from: content))?.sections?.flatMap({ $0.lines ?? [] }) else { continue }
                var page = Self.page(lines, shared)
                (page.folder, page.isPinned) = (name, sheet.isPinned ?? false)
                (page.edited, page.made) = (sheet.modificationDate.map(Date.init(timeIntervalSinceReferenceDate:)), sheet.creationDate.map(Date.init(timeIntervalSinceReferenceDate:)))
                pages.append(page)
            }
        }
    }

    private static func isReference(_ scalar: Unicode.Scalar) -> Bool { (0xE000...0xF8FF).contains(scalar.value) || scalar.value >= 0xF0000 }

    private static func folderName(_ name: String) -> String {
        var name = String(name.map { $0 == "/" || $0 == ":" || $0.isNewline || $0 == "\0" ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty ? "Folder" : String(name.prefix(80))
    }

    private static func page(_ lines: [File.Line], _ shared: [String: Value]) -> Page {
        // Soulver marks a line that others use with a sign of its own, and puts that sign where it is used.
        var numbers: [Unicode.Scalar: Int] = [:]
        for (index, line) in lines.enumerated() { if let sign = line.lineReference?.UID?.unicodeScalars.first { numbers[sign] = index + 1 } }
        func joins(_ scalar: Unicode.Scalar?) -> Bool { scalar.map { Character($0).isLetter || Character($0).isNumber || $0 == "_" || isReference($0) } ?? false }
        let texts = lines.map { line in
            let scalars = Array((line.expression ?? "").unicodeScalars)
            var text = String.UnicodeScalarView()
            for (index, scalar) in scalars.enumerated() {
                guard isReference(scalar) else { text.append(Character(scalar).isNewline ? " " : scalar); continue }
                if joins(text.last) { text.append(" ") }
                text.append(contentsOf: "line\(numbers[scalar] ?? 0)".unicodeScalars)
                if index + 1 < scalars.count, joins(scalars[index + 1]) { text.append(" ") }
            }
            return String(text)
        }
        var page = Page(folder: "", title: title(texts), text: texts.joined(separator: "\n"))
        let answers = Sheet(page.text, names: shared).lines
        for (line, answer) in zip(lines, answers) {
            guard let raw = line.rawResult?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { continue }
            page.answered += 1
            guard let value = answer.value else { continue }
            if raw == "true" || raw == "false" { if value.isTruth, value.text == raw { page.same += 1 }; continue }
            // 12, 12 USD and 12%
            guard let match = raw.wholeMatch(of: /(-?[0-9]+(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?) ?(%|[A-Za-z]+)?/), let theirs = Decimal(string: String(match.1), locale: Locale(identifier: "en_US_POSIX")) else { continue }
            let unit = match.2.map(String.init)
            guard unit == "%" ? value.isPercent : unit?.lowercased() == value.unit?.name.lowercased() else { continue }
            let gap = abs((unit == "%" ? value.amount : value.plain) - theirs)
            if gap < Decimal(sign: .plus, exponent: -12, significand: 1) || (theirs != 0 && gap / abs(theirs) < Decimal(sign: .plus, exponent: -9, significand: 1)) { page.same += 1 }
        }
        return page
    }

    /// The first line that says something, without the signs of a heading or a comment.
    private static func title(_ lines: [String]) -> String {
        for line in lines {
            let title = line.replacing(/\bline[0-9]+\b/, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "#/").union(.whitespaces))
            if !title.isEmpty { return String(title.prefix(60)).trimmingCharacters(in: .whitespaces) }
        }
        return "Untitled"
    }
}
