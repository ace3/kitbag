import Foundation

public enum TextFolderError: Error, Equatable {
    case badName(String)
    case exists(String)
    /// Another app changed the file since it was read.
    case changed
    case gone
    /// A folder that holds far more than was meant, such as the home folder.
    case tooMany
}

/// Text files of one kind in a folder the user chose, and in the folders below it. Everything there belongs to the
/// user, so nothing is ever overwritten that this app hasn't read, and nothing is deleted for good.
public struct TextFolder: Sendable {
    public let root: String
    /// Such as `md`.
    let kind: String
    /// Larger files aren't what was meant.
    let maximumSize: Int
    let maximumCount: Int

    public init(_ root: String, kind: String, maximumSize: Int, maximumCount: Int = 50_000) {
        (self.root, self.kind, self.maximumSize, self.maximumCount) = (root, kind, maximumSize, maximumCount)
    }

    public struct Contents: Sendable {
        /// Below the root, in the order found.
        public var paths: [String] = []
        /// What the files say now, by path.
        public var texts: [String: String] = [:]
        /// When each file was last changed.
        public var dates: [String: Date] = [:]
        public var folders: [String] = []
        /// Files and folders that couldn't be read.
        public var unreadable: [String] = []
        public init() {}
    }

    public func read() throws -> Contents {
        var result = Contents(), count = 0
        func look(_ folder: String, _ depth: Int) throws {
            for name in try FileManager.default.contentsOfDirectory(atPath: full(folder)).sorted() where !name.hasPrefix(".") {
                let path = folder.isEmpty ? name : "\(folder)/\(name)"
                var info = stat()
                count += 1
                guard count <= maximumCount else { throw TextFolderError.tooMany }
                // A link could lead out of the folder, or around in a circle.
                guard lstat(full(path), &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    guard depth < 12, name != "node_modules" else { continue }
                    result.folders.append(path)
                    do { try look(path, depth + 1) } catch TextFolderError.tooMany { throw TextFolderError.tooMany } catch { result.unreadable.append(path) }
                } else if info.st_mode & S_IFMT == S_IFREG, name.lowercased().hasSuffix("." + kind) {
                    guard info.st_size <= maximumSize, let text = try? String(contentsOfFile: full(path), encoding: .utf8) else { result.unreadable.append(path); continue }
                    result.texts[path] = text
                    result.dates[path] = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
                    result.paths.append(path)
                }
            }
        }
        try look("", 0)
        return result
    }

    public func full(_ path: String) -> String { path.isEmpty ? root : "\(root)/\(path)" }

    // MARK: Names

    /// A file name for a title.
    public static func fileName(_ title: String) -> String {
        var name = String(title.map { $0 == "/" || $0 == ":" || $0.isNewline || $0 == "\0" ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > 200 { name.removeLast() }
        return name.isEmpty ? "Untitled" : name
    }

    public static func title(of path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// Folders with a slash between them. Empty for the top.
    public static func isValidFolder(_ folder: String) -> Bool {
        folder.isEmpty || folder.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains(":") && !$0.contains("\0") && $0.utf8.count <= 200 }
    }

    /// Not in use, whichever case it is written in.
    private func freePath(_ title: String, in folder: String, except own: String? = nil) -> String {
        let name = Self.fileName(title), start = folder.isEmpty ? "" : folder + "/"
        var path = "\(start)\(name).\(kind)", number = 2
        while path != own, path.lowercased() != own?.lowercased(), FileManager.default.fileExists(atPath: full(path)) { path = "\(start)\(name) \(number).\(kind)"; number += 1 }
        return path
    }

    // MARK: Changing

    /// Makes a new file, with a number after its name if that is taken. `text` gets the path. Returns the path.
    public func add(_ title: String, in folder: String, text: (String) -> String) throws -> String {
        guard Self.isValidFolder(folder) else { throw TextFolderError.badName(folder) }
        let path = freePath(title, in: folder)
        try FileManager.default.createDirectory(atPath: full(folder), withIntermediateDirectories: true)
        // Fails if the file appeared in this moment.
        try Data(text(path).utf8).write(to: URL(fileURLWithPath: full(path)), options: .withoutOverwriting)
        return path
    }

    /// Replaces the file, if it still says `old`.
    public func save(_ text: String, at path: String, replacing old: String) throws {
        let url = URL(fileURLWithPath: full(path))
        guard let now = try? String(contentsOf: url, encoding: .utf8) else { throw TextFolderError.gone }
        guard now == old else { throw TextFolderError.changed }
        if text != old { try Data(text.utf8).write(to: url, options: .atomic) }
    }

    /// Returns the new path, for another title or folder.
    public func move(_ path: String, title: String, folder: String) throws -> String {
        guard Self.isValidFolder(folder) else { throw TextFolderError.badName(folder) }
        guard FileManager.default.fileExists(atPath: full(path)) else { throw TextFolderError.gone }
        let new = freePath(title, in: folder, except: path)
        guard new != path else { return path }
        try FileManager.default.createDirectory(atPath: full(folder), withIntermediateDirectories: true)
        // Never replaces a file, except when only the case of the letters changes.
        let flags = new.lowercased() == path.lowercased() ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(full(path), full(new), flags) == 0 else { throw errno == EEXIST ? TextFolderError.exists(new) : CocoaError(.fileWriteUnknown) }
        return new
    }

    /// Gives a file the dates it had somewhere else.
    public func setDates(of path: String, made: Date?, edited: Date?) {
        var dates: [FileAttributeKey: Any] = [:]
        (dates[.creationDate], dates[.modificationDate]) = (made, edited)
        if !dates.isEmpty { try? FileManager.default.setAttributes(dates, ofItemAtPath: full(path)) }
    }

    public func trash(_ path: String) throws { try FileManager.default.trashItem(at: URL(fileURLWithPath: full(path)), resultingItemURL: nil) }
}
