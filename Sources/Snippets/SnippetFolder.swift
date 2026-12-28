import Foundation

public enum SnippetError: Error, Equatable {
    case badName(String)
    case exists(String)
    /// Another app changed the file since it was read.
    case changed
    case gone
    /// A folder that holds far more than snippets, such as the home folder.
    case tooMany
}

/// The folder with all snippets. Everything in it belongs to the user, so nothing is ever overwritten that this
/// app hasn't read, and nothing is deleted for good.
public struct SnippetFolder: Sendable {
    public let root: String
    /// Larger ones are no snippets.
    static let maximumSize = 2_000_000
    let maximumCount: Int

    public init(_ root: String) { self.init(root, maximumCount: 50_000) }
    init(_ root: String, maximumCount: Int) { (self.root, self.maximumCount) = (root, maximumCount) }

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
        var result = Contents(), count = 0
        func look(_ folder: String, _ depth: Int) throws {
            for name in try FileManager.default.contentsOfDirectory(atPath: full(folder)).sorted() where !name.hasPrefix(".") {
                let path = folder.isEmpty ? name : "\(folder)/\(name)"
                var info = stat()
                count += 1
                guard count <= maximumCount else { throw SnippetError.tooMany }
                // A link could lead out of the folder, or around in a circle.
                guard lstat(full(path), &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    guard depth < 12, !["node_modules"].contains(name) else { continue }
                    result.folders.append(path)
                    do { try look(path, depth + 1) } catch SnippetError.tooMany { throw SnippetError.tooMany } catch { result.unreadable.append(path) }
                } else if info.st_mode & S_IFMT == S_IFREG, name.lowercased().hasSuffix(".md") {
                    guard info.st_size <= Self.maximumSize, let text = try? String(contentsOfFile: full(path), encoding: .utf8) else { result.unreadable.append(path); continue }
                    result.texts[path] = text
                    result.snippets.append(Snippet(text: text, path: path))
                }
            }
        }
        try look("", 0)
        return result
    }

    public func full(_ path: String) -> String { path.isEmpty ? root : "\(root)/\(path)" }

    /// A file name for a title. What it can't hold stays in the file itself.
    public static func fileName(_ title: String) -> String {
        var name = String(title.map { $0 == "/" || $0 == ":" || $0.isNewline || $0 == "\0" ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > 200 { name.removeLast() }
        return name.isEmpty ? "Untitled" : name
    }

    /// Folders with a slash between them. Empty for the top.
    public static func isValidFolder(_ folder: String) -> Bool {
        folder.isEmpty || folder.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains(":") && !$0.contains("\0") && $0.utf8.count <= 200 }
    }

    /// Not in use, whichever case it is written in.
    private func freePath(_ title: String, in folder: String, except own: String? = nil) -> String {
        let name = Self.fileName(title), start = folder.isEmpty ? "" : folder + "/"
        var path = "\(start)\(name).md", number = 2
        while path != own, path.lowercased() != own?.lowercased(), FileManager.default.fileExists(atPath: full(path)) { path = "\(start)\(name) \(number).md"; number += 1 }
        return path
    }

    /// As a new file. Where the name is taken it gets a number, and with `numbersTitle` so does the title.
    public func add(_ snippet: Snippet, in folder: String, numbersTitle: Bool = false) throws -> Snippet {
        guard Self.isValidFolder(folder) else { throw SnippetError.badName(folder) }
        var new = snippet
        new.path = freePath(snippet.title, in: folder)
        if numbersTitle { new.title += Snippet.title(of: new.path).dropFirst(Self.fileName(snippet.title).count) }
        try FileManager.default.createDirectory(atPath: full(folder), withIntermediateDirectories: true)
        // Fails if the file appeared in this moment.
        try Data(new.text.utf8).write(to: URL(fileURLWithPath: full(new.path)), options: .withoutOverwriting)
        return new
    }

    /// Replaces the file, if it still says `old`.
    public func save(_ snippet: Snippet, replacing old: String) throws {
        let url = URL(fileURLWithPath: full(snippet.path))
        guard let now = try? String(contentsOf: url, encoding: .utf8) else { throw SnippetError.gone }
        guard now == old else { throw SnippetError.changed }
        let new = snippet.text
        if new != old { try Data(new.utf8).write(to: url, options: .atomic) }
    }

    /// The new path, for another title or folder. The file's contents still have to be saved afterwards.
    public func move(_ snippet: Snippet, title: String, folder: String) throws -> Snippet {
        guard Self.isValidFolder(folder) else { throw SnippetError.badName(folder) }
        guard FileManager.default.fileExists(atPath: full(snippet.path)) else { throw SnippetError.gone }
        var new = snippet
        new.title = title
        new.path = freePath(title, in: folder, except: snippet.path)
        guard new.path != snippet.path else { return new }
        try FileManager.default.createDirectory(atPath: full(folder), withIntermediateDirectories: true)
        // Never replaces a file, except when only the case of the letters changes.
        let flags = new.path.lowercased() == snippet.path.lowercased() ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(full(snippet.path), full(new.path), flags) == 0 else { throw errno == EEXIST ? SnippetError.exists(new.path) : CocoaError(.fileWriteUnknown) }
        return new
    }

    public func trash(_ snippet: Snippet) throws { try FileManager.default.trashItem(at: URL(fileURLWithPath: full(snippet.path)), resultingItemURL: nil) }
}
