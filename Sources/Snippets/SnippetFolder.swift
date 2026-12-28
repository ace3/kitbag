import Foundation
import TextFolders

public typealias SnippetError = TextFolderError

/// The folder with all snippets.
public struct SnippetFolder: Sendable {
    private let files: TextFolder
    public var root: String { files.root }

    public init(_ root: String) { files = TextFolder(root, kind: "md", maximumSize: 2_000_000) }
    init(_ root: String, maximumCount: Int) { files = TextFolder(root, kind: "md", maximumSize: 2_000_000, maximumCount: maximumCount) }

    public struct Contents: Sendable {
        public var snippets: [Snippet] = []
        /// All folders below the root.
        public var folders: [String] = []
        /// Files that couldn't be read.
        public var unreadable: [String] = []
        /// What the files say now, by path.
        public var texts: [String: String] = [:]
        public init() {}
    }

    public func read() throws -> Contents {
        let found = try files.read()
        var result = Contents()
        result.snippets = found.paths.map { Snippet(text: found.texts[$0] ?? "", path: $0) }
        (result.folders, result.unreadable, result.texts) = (found.folders, found.unreadable, found.texts)
        return result
    }

    public func full(_ path: String) -> String { files.full(path) }

    /// A file name for a title. What it can't hold stays in the file itself.
    public static func fileName(_ title: String) -> String { TextFolder.fileName(title) }

    /// As a new file. Where the name is taken it gets a number, and with `numbersTitle` so does the title.
    public func add(_ snippet: Snippet, in folder: String, numbersTitle: Bool = false) throws -> Snippet {
        var new = snippet
        _ = try files.add(snippet.title, in: folder) { path in
            new.path = path
            if numbersTitle { new.title += Snippet.title(of: path).dropFirst(Self.fileName(snippet.title).count) }
            return new.text
        }
        return new
    }

    /// Replaces the file, if it still says `old`.
    public func save(_ snippet: Snippet, replacing old: String) throws { try files.save(snippet.text, at: snippet.path, replacing: old) }

    /// The new path, for another title or folder. The file's contents still have to be saved afterwards.
    public func move(_ snippet: Snippet, title: String, folder: String) throws -> Snippet {
        var new = snippet
        new.path = try files.move(snippet.path, title: title, folder: folder)
        new.title = title
        return new
    }

    public func trash(_ snippet: Snippet) throws { try files.trash(snippet.path) }
}
