import Foundation

/// A folder with the space it takes. The scanner builds it on its threads; after that it belongs to one place.
public final class Folder: @unchecked Sendable {
    public let name: String
    public internal(set) weak var parent: Folder?
    public internal(set) var folders: [Folder] = []
    /// Only the larger files, because a disk has millions of small ones.
    public internal(set) var files: [File] = []
    /// The other files.
    public internal(set) var small = Count()
    /// What the disk says is used but no file explains. Only at the top of a disk.
    public internal(set) var hidden: Int64 = 0
    /// Everything in it, once the scan is over.
    public internal(set) var total = Count()
    /// macOS didn't let the app look inside.
    public internal(set) var isUnreadable = false
    /// Only in iCloud or the like, so it takes no space here. Looking inside would download it.
    public internal(set) var isOnlineOnly = false

    public struct File: Sendable, Equatable {
        public let name: String
        public let size: Int64
    }

    public struct Count: Sendable, Equatable {
        public var items = 0
        public var size: Int64 = 0

        static func += (a: inout Count, b: Count) { a.items += b.items; a.size += b.size }
        static func -= (a: inout Count, b: Count) { a.items -= b.items; a.size -= b.size }
    }

    init(_ name: String, in parent: Folder?) { (self.name, self.parent) = (name, parent) }

    /// From the top of what was scanned down to this one.
    public var chain: [Folder] {
        var result = [self]
        while let parent = result[0].parent { result.insert(parent, at: 0) }
        return result
    }

    /// Below the top of what was scanned. Empty for the top itself.
    public var path: String { chain.dropFirst().map(\.name).joined(separator: "/") }

    /// Also for deep trees: at most as deep as a path can be long.
    func addUp() {
        total = small
        for file in files { total += Count(items: 1, size: file.size) }
        for folder in folders {
            folder.addUp()
            total += folder.total
            total.items += 1
        }
        total.size += hidden
    }

    // MARK: What to show

    public struct Item: Identifiable {
        public enum Kind {
            case folder(Folder), file
            /// Files too small to list, and how many.
            case small(Int)
            case hidden
        }

        public let kind: Kind
        public let name: String
        public let size: Int64

        public var id: String {
            switch kind {
            case .folder: "d/\(name)"
            case .file: "f/\(name)"
            case .small: "small"
            case .hidden: "hidden"
            }
        }

        public var folder: Folder? { if case .folder(let folder) = kind { folder } else { nil } }
        /// There is one thing on the disk that this stands for.
        public var isReal: Bool {
            switch kind {
            case .folder, .file: true
            case .small, .hidden: false
            }
        }
    }

    /// The largest first.
    public var items: [Item] {
        var result = folders.map { Item(kind: .folder($0), name: $0.name, size: $0.total.size) } + files.map { Item(kind: .file, name: $0.name, size: $0.size) }
        if small.items > 0 { result.append(Item(kind: .small(small.items), name: "", size: small.size)) }
        if hidden > 0 { result.append(Item(kind: .hidden, name: "", size: hidden)) }
        return result.sorted { $0.size != $1.size ? $0.size > $1.size : $0.id < $1.id }
    }

    /// Folders in here that couldn't be read.
    public var unreadable: Int { (isUnreadable ? 1 : 0) + folders.reduce(0) { $0 + $1.unreadable } }

    // MARK: Changing

    /// After it went to the Trash. The sizes of the folders above follow.
    public func remove(_ item: Item) {
        let gone: Count
        switch item.kind {
        case .folder(let folder):
            guard let index = folders.firstIndex(where: { $0 === folder }) else { return }
            folders.remove(at: index)
            folder.parent = nil
            gone = Count(items: folder.total.items + 1, size: folder.total.size)
        case .file:
            guard let index = files.firstIndex(where: { $0.name == item.name }) else { return }
            gone = Count(items: 1, size: files.remove(at: index).size)
        case .small, .hidden: return
        }
        for folder in chain { folder.total -= gone }
    }
}
