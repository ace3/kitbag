import Darwin
import Foundation

/// The main config file and every file it includes.
public struct ConfigSet: Sendable {
    public struct File: Hashable, Sendable {
        /// As ssh opens it.
        public let path: String
        public var document: ConfigDocument
    }

    /// An `Include` line and the files it brings in, in the order ssh reads them.
    public struct Include: Hashable, Sendable {
        public let file: String
        public let line: Int
        public let paths: [String]
        /// The `Host` or `Match` line this `Include` sits under. Its files then apply only there.
        public let enclosingHeader: Int?
    }

    public let rootPath: String
    public let home: String
    /// By path. `paths` has them in reading order.
    public private(set) var files: [String: File] = [:]
    public private(set) var paths: [String] = []
    public private(set) var includes: [Include] = []

    /// ssh stops at this many nested includes.
    static let maxDepth = 16

    public init(rootPath: String, home: String = NSHomeDirectory(), read: (String) throws -> Data? = ConfigSet.readFile) throws {
        self.rootPath = rootPath
        self.home = home
        let root = File(path: rootPath, document: ConfigDocument(data: try read(rootPath) ?? Data()))
        try add(root, depth: 0, read: read)
    }

    public static func readFile(_ path: String) throws -> Data? {
        do {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public var root: ConfigDocument { files[rootPath]!.document }

    public func document(at path: String) -> ConfigDocument? { files[path]?.document }

    /// This set with some documents replaced, and its includes worked out again.
    public func replacing(_ documents: [String: ConfigDocument]) throws -> ConfigSet {
        try ConfigSet(rootPath: rootPath, home: home) { path in
            if let document = documents[path] { return document.data }
            if let file = files[path] { return file.document.data }
            return try Self.readFile(path)
        }
    }

    private mutating func add(_ file: File, depth: Int, read: (String) throws -> Data?) throws {
        if files[file.path] == nil { paths.append(file.path) }
        files[file.path] = file
        var header: Int?
        for (index, line) in file.document.lines.enumerated() {
            guard let directive = line.directive else { continue }
            if directive.key == "host" || directive.key == "match" { header = index }
            guard directive.key == "include" else { continue }
            let found = directive.arguments.flatMap { Self.expand($0, home: home) }
            includes.append(Include(file: file.path, line: index, paths: found, enclosingHeader: header))
            guard depth < Self.maxDepth else { continue }
            for path in found where files[path] == nil {
                guard let data = try read(path) else { continue }
                try add(File(path: path, document: ConfigDocument(data: data)), depth: depth + 1, read: read)
            }
        }
    }

    /// `~` and patterns, as ssh does it: paths without a folder start in `~/.ssh`.
    static func absolute(_ pattern: String, home: String) -> String {
        if pattern == "~" || pattern.hasPrefix("~/") { return home + pattern.dropFirst() }
        return pattern.hasPrefix("/") || pattern.hasPrefix("~") ? pattern : home + "/.ssh/" + pattern
    }

    static func expand(_ pattern: String, home: String) -> [String] {
        let path = absolute(pattern, home: home)
        var result = glob_t()
        defer { globfree(&result) }
        guard Darwin.glob(path, GLOB_TILDE, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { result.gl_pathv[$0].map { String(cString: $0) } }
    }

    /// The folders to watch: those of every file, and those an `Include` looks in.
    public var folders: Set<String> {
        var folders = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        // A config that is a link changes where it really is.
        folders.formUnion(paths.map { (URL(fileURLWithPath: $0).resolvingSymlinksInPath().path as NSString).deletingLastPathComponent })
        for include in includes {
            for pattern in files[include.file]!.document.lines[include.line].directive?.arguments ?? [] {
                folders.insert((Self.absolute(pattern, home: home) as NSString).deletingLastPathComponent)
            }
        }
        return folders.filter { FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: What it holds

    /// Every name that can be typed after `ssh`, in reading order, without repeats.
    public var aliases: [String] {
        var seen = Set<String>()
        return paths.flatMap { files[$0]!.document.blocks.flatMap(\.aliases) }.filter { seen.insert($0).inserted }
    }

    /// Names that appear only in `Match host` and `Match originalhost` lines.
    var matchNames: [String] {
        matchConditions(["host", "originalhost"])
            .flatMap { $0.split(separator: ",").map(String.init) }
            .filter { !$0.hasPrefix("!") && !$0.contains("*") && !$0.contains("?") }
    }

    /// The commands `Match exec` lines run. `ssh -G` runs them too.
    public var matchCommands: Set<String> { Set(matchConditions(["exec", "!exec"])) }

    /// The words after any of these conditions, from every `Match` line.
    private func matchConditions(_ names: Set<String>) -> [String] {
        var found: [String] = []
        for path in paths {
            for block in files[path]!.document.blocks where block.kind == .match {
                for (name, value) in zip(block.arguments, block.arguments.dropFirst()) where names.contains(name.lowercased()) {
                    found.append(value)
                }
            }
        }
        return found
    }
}
