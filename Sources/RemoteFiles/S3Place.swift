import Foundation
import UniformTypeIdentifiers

/// A place whose files appear only when they are complete, and that can't change a part of one.
public protocol ObjectPlace: FilePlace {
    /// `tag` stands for the exact source, so a later try can go on with the parts that arrived.
    func upload(to path: String, size: UInt64, tag: String, replacing: Bool) async throws -> any FileUpload
    /// Throws away the parts of an unfinished upload.
    func discardUpload(to path: String, tag: String) async
    /// Without the data passing through this Mac.
    func copyInside(from path: String, to new: String, replacing: Bool) async throws
}

public protocol FileUpload: Sendable {
    /// All pieces have this size, except the last.
    var chunk: Int { get }
    /// Pieces that are there already, counted from 0.
    var finished: Set<Int> { get async }
    func write(_ data: Data, piece: Int) async throws
    func finish() async throws
}

/// The objects of a bucket, shown as files and folders. A folder is only the part of the names up to a slash.
public final class S3Place: ObjectPlace {
    public let id: String
    public let account: S3Account
    private let tool: S3Tool
    private let ledger: UploadLedger
    /// Small enough to show progress, and the least that S3 takes is 5 MB.
    static let chunk = 8 * 1024 * 1024
    /// More would take minutes, and leaving some out would be dangerous.
    static let mostItems = 200_000

    /// `ledger` is the file that remembers unfinished uploads.
    public init(_ account: S3Account, keys: S3Keys?, program: String, ledger: String) {
        self.account = account
        id = "s3 \(account.endpoint) \(account.bucket.isEmpty ? "\(account.profile) \(keys?.id ?? "")" : account.bucket)"
        tool = S3Tool(program: program, account: account, keys: keys)
        self.ledger = .at(ledger)
    }

    /// Whether it can be reached.
    public func check() async throws {
        if account.bucket.isEmpty { _ = try await list("/") } else {
            struct Page: Decodable {}
            _ = try await tool.call("list-objects-v2", [("bucket", account.bucket), ("max-items", "1")], timeout: .seconds(60), as: Page.self)
        }
    }

    /// Cancels uploads that nobody went on with for a week, because the service charges for their parts.
    public func cancelOldUploads(before date: Date = .now.addingTimeInterval(-7 * 86400)) async {
        for tag in await ledger.old(in: id, before: date) { await cancel(tag) }
    }

    // MARK: Names

    /// The bucket and the name in it. `key` is empty for a whole bucket, and `bucket` for the list of buckets.
    private func split(_ path: String) throws -> (bucket: String, key: String) {
        guard path.hasPrefix("/") else { throw FileError.badName(path) }
        var parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts == [""] { parts = [] }
        guard parts.allSatisfy(FilePath.isSafe) else { throw FileError.badName(path) }
        if !account.bucket.isEmpty { return (account.bucket, parts.joined(separator: "/")) }
        return (parts.first ?? "", parts.dropFirst().joined(separator: "/"))
    }

    private func object(_ path: String) throws -> (bucket: String, key: String) {
        let (bucket, key) = try split(path)
        guard !bucket.isEmpty, !key.isEmpty else { throw FileError.failed("Buckets can only be made and deleted at the service itself.") }
        return (bucket, key)
    }

    private struct Item: Decodable { let Key: String, Size: UInt64?, LastModified: String? }
    private struct Listing: Decodable {
        struct Prefix: Decodable { let Prefix: String }
        let Contents: [Item]?, CommonPrefixes: [Prefix]?, NextToken: String?
    }

    private func listing(_ bucket: String, _ prefix: String, isDeep: Bool, most: Int = mostItems) async throws -> Listing {
        try await tool.call("list-objects-v2", [("bucket", bucket), ("prefix", prefix), ("max-items", "\(most)")] + (isDeep ? [] : [("delimiter", "/")]), timeout: .seconds(300), as: Listing.self)
    }
    private func whole(_ bucket: String, _ prefix: String, isDeep: Bool) async throws -> Listing {
        let listing = try await listing(bucket, prefix, isDeep: isDeep)
        guard listing.NextToken == nil else { throw FileError.failed("There are more than \(Self.mostItems.formatted()) items, too many to show.") }
        return listing
    }

    private static func entry(_ name: String, _ item: Item) -> FileEntry { FileEntry(name: name, kind: .file, size: item.Size ?? 0, modified: S3Tool.date(item.LastModified)) }

    // MARK: Looking

    public func home() async throws -> String { "/" }
    public func resolved(_ path: String) async throws -> String { path }

    public func list(_ folder: String) async throws -> [FileEntry] {
        let (bucket, key) = try split(folder)
        if bucket.isEmpty {
            struct Buckets: Decodable { struct Bucket: Decodable { let Name: String, CreationDate: String? }; let Buckets: [Bucket]? }
            return try await (tool.call("list-buckets", [], as: Buckets.self).Buckets ?? []).filter { FilePath.isSafe($0.Name) }.map { FileEntry(name: $0.Name, kind: .folder, modified: S3Tool.date($0.CreationDate)) }
        }
        let prefix = key.isEmpty ? "" : key + "/", found = try await whole(bucket, prefix, isDeep: false)
        let folders = (found.CommonPrefixes ?? []).map { String($0.Prefix.dropFirst(prefix.count).dropLast()) }.filter(FilePath.isSafe)
        let isFolder = Set(folders)
        // A file may have the name of a folder. A window can't show both, and the folder has more in it.
        let files = (found.Contents ?? []).compactMap { item in
            let name = String(item.Key.dropFirst(prefix.count))
            return FilePath.isSafe(name) && !isFolder.contains(name) ? Self.entry(name, item) : nil
        }
        return folders.map { FileEntry(name: $0, kind: .folder) } + files
    }

    public func tree(_ folder: String) async throws -> FileListing? {
        let (bucket, key) = try split(folder)
        guard !bucket.isEmpty else { throw FileError.failed("Open one of the buckets first.") }
        let prefix = key.isEmpty ? "" : key + "/"
        var result = FileListing()
        for item in try await whole(bucket, prefix, isDeep: true).Contents ?? [] {
            var path = String(item.Key.dropFirst(prefix.count))
            // Consoles make an empty object with a slash at the end for an empty folder.
            let isMarker = path.isEmpty || path.hasSuffix("/")
            if isMarker { path = String(path.dropLast()) }
            if path.isEmpty { continue }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.allSatisfy(FilePath.isSafe) else { result.skipped.append((FilePath.join(folder, path), "Its name can’t be used for a file.")); continue }
            for count in 1..<max(1, parts.count + (isMarker ? 1 : 0)) {
                let parent = parts.prefix(count).joined(separator: "/")
                let old = result.entries[parent]
                if old?.kind == .folder { continue }
                if old != nil { result.skipped.append((FilePath.join(folder, parent), "A folder has the same name.")) }
                result.entries[parent] = FileEntry(name: parts[count - 1], kind: .folder)
            }
            if !isMarker {
                if result.entries[path] == nil { result.entries[path] = Self.entry(parts.last!, item) } else { result.skipped.append((FilePath.join(folder, path), "A folder has the same name.")) }
            }
        }
        return result
    }

    private struct Head: Decodable { let ContentLength: UInt64?, LastModified: String?, ETag: String?, ContentRange: String? }

    private func head(_ bucket: String, _ key: String) async throws -> Head? {
        do { return try await tool.call("head-object", [("bucket", bucket), ("key", key)], as: Head.self) } catch FileError.notFound { return nil }
    }

    public func entry(_ path: String, follow: Bool) async throws -> FileEntry? {
        let (bucket, key) = try split(path)
        if key.isEmpty { return FileEntry(name: bucket, kind: .folder) }
        // Asks for both at once, because each takes its time.
        async let below = listing(bucket, key + "/", isDeep: true, most: 1)
        let object = try await head(bucket, key), folder = try await below
        if folder.Contents?.isEmpty == false { return FileEntry(name: FilePath.name(path), kind: .folder) }
        return object.map { FileEntry(name: FilePath.name(path), kind: .file, size: $0.ContentLength ?? 0, modified: S3Tool.date($0.LastModified)) }
    }

    // MARK: Changing

    public func makeFolder(_ path: String) async throws {
        let (bucket, key) = try object(path)
        try await tool.call("put-object", [("bucket", bucket), ("key", key + "/")])
    }

    public func deleteFile(_ path: String) async throws {
        let (bucket, key) = try object(path)
        try await tool.call("delete-object", [("bucket", bucket), ("key", key)])
    }
    public func deleteFolder(_ path: String) async throws { _ = try await deleteTree(path) }

    public func deleteTree(_ path: String) async throws -> Bool {
        let (bucket, key) = try object(path)
        // Everything below it, also what the window can't show.
        try await delete(try await whole(bucket, key + "/", isDeep: true).Contents?.map(\.Key) ?? [], in: bucket)
        return true
    }

    /// Many at once. For a folder, only the empty object that some consoles make for it.
    func delete(_ items: [(path: String, isFolder: Bool)]) async throws {
        let objects = try items.map { item in
            let (bucket, key) = try object(item.path)
            return (bucket: bucket, key: key + (item.isFolder ? "/" : ""))
        }
        for (bucket, objects) in Dictionary(grouping: objects, by: \.bucket) { try await delete(objects.map(\.key), in: bucket) }
    }

    private func delete(_ keys: [String], in bucket: String) async throws {
        struct Request: Encodable { struct Object: Encodable { let Key: String }; let Objects: [Object]; let Quiet = true }
        struct Answer: Decodable { struct Failure: Decodable { let Key: String?, Code: String?, Message: String? }; let Errors: [Failure]? }
        for start in stride(from: 0, to: keys.count, by: 1000) {
            try Task.checkCancellation()
            let file = try Temporary(JSONEncoder().encode(Request(Objects: keys[start..<min(keys.count, start + 1000)].map { .init(Key: $0) })))
            let answer = try await tool.call("delete-objects", [("bucket", bucket), ("delete", "file://\(file.path)")], as: Answer.self)
            if let failure = answer.Errors?.first { throw failure.Code == "AccessDenied" ? FileError.denied : FileError.failed("“\(failure.Key ?? "")” couldn’t be deleted: \(failure.Message ?? failure.Code ?? "no reason given")") }
        }
    }

    public func copyInside(from path: String, to new: String, replacing: Bool) async throws {
        let (bucket, key) = try object(path), (newBucket, newKey) = try object(new)
        if !replacing, try await head(newBucket, newKey) != nil { throw FileError.exists }
        try await copy(bucket, key, newBucket, newKey)
    }

    private func copy(_ bucket: String, _ key: String, _ newBucket: String, _ newKey: String) async throws {
        var plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\0"..."\u{7F}"))
        plain.insert(charactersIn: "-._~/")
        let source = "\(bucket)/\(key)".addingPercentEncoding(withAllowedCharacters: plain)!
        try await tool.call("copy-object", [("bucket", newBucket), ("key", newKey), ("copy-source", source)], timeout: .seconds(600))
    }

    /// S3 can't rename. It copies first, and deletes the old ones only when every copy is there.
    public func move(_ path: String, to new: String, replacing: Bool) async throws {
        let (bucket, key) = try object(path), (newBucket, newKey) = try object(new)
        guard let old = try await entry(path, follow: false) else { throw FileError.notFound }
        if !replacing, try await entry(new, follow: false) != nil { throw FileError.exists }
        let keys = old.kind == .file ? [key] : try await whole(bucket, key + "/", isDeep: true).Contents?.map(\.Key) ?? []
        try await withThrowingTaskGroup(of: Void.self) { group in
            var rest = keys.makeIterator()
            func add() { if let from = rest.next() { group.addTask { try await self.copy(bucket, from, newBucket, newKey + from.dropFirst(key.count)) } } }
            for _ in 0..<8 { add() }
            while try await group.next() != nil { add() }
        }
        try await delete(keys, in: bucket)
    }

    public func setMode(_ path: String, _ mode: UInt16) async throws { throw FileError.failed("Files in a bucket have no permissions.") }
    public func setOwner(_ path: String, owner: UInt32, group: UInt32) async throws { throw FileError.failed("Files in a bucket have no owner.") }
    /// The service sets the time itself.
    public func setModified(_ path: String, _ date: Date) async throws {}

    /// Anyone with the link can download the file until it runs out.
    public func link(_ path: String, for time: Duration) async throws -> String {
        let (bucket, key) = try object(path)
        return try await tool.link(bucket, key, seconds: Int(time.components.seconds))
    }

    // MARK: Data

    /// A file that is gone when nothing uses it any more.
    private final class Temporary: Sendable {
        let path = FileManager.default.temporaryDirectory.path + "/kitbag-\(UUID().uuidString)"
        init(_ data: Data? = nil) throws {
            guard FileManager.default.createFile(atPath: path, contents: data ?? Data(), attributes: [.posixPermissions: 0o600]) else { throw FileError.failed("A temporary file couldn’t be made.") }
        }
        deinit { unlink(path) }
        var data: Data { get throws { try Data(contentsOf: URL(fileURLWithPath: path)) } }
    }

    public func reader(_ path: String) async throws -> any FileReader {
        let (bucket, key) = try object(path)
        // The first piece says everything about the file, and is all of most files.
        do {
            let (head, data) = try await get(bucket, key, 0, Self.chunk, tag: nil)
            let size = head.ContentRange?.split(separator: "/").last.flatMap { UInt64($0) } ?? head.ContentLength ?? UInt64(data.count)
            return Reader(place: self, bucket: bucket, key: key, info: FileEntry(name: FilePath.name(path), kind: .file, size: size, modified: S3Tool.date(head.LastModified)), tag: head.ETag, first: data)
        } catch FileError.failed(let text) where text.contains("(InvalidRange)") || text.contains("(416)") {
            // Nothing in it.
            guard let head = try await head(bucket, key) else { throw FileError.notFound }
            return Reader(place: self, bucket: bucket, key: key, info: FileEntry(name: FilePath.name(path), kind: .file, size: 0, modified: S3Tool.date(head.LastModified)), tag: nil, first: Data())
        }
    }

    private func get(_ bucket: String, _ key: String, _ offset: UInt64, _ count: Int, tag: String?) async throws -> (Head, Data) {
        let file = try Temporary()
        do {
            let head = try await tool.call("get-object", [("bucket", bucket), ("key", key), ("range", "bytes=\(offset)-\(offset + UInt64(count) - 1)")] + (tag.map { [("if-match", $0)] } ?? []), file: file.path, timeout: .seconds(900), as: Head.self)
            return (head, try file.data)
        } catch FileError.exists { throw FileError.changedMeanwhile }
    }

    private struct Reader: FileReader {
        let place: S3Place
        let bucket: String, key: String
        let info: FileEntry
        let tag: String?
        let first: Data
        var chunk: Int { S3Place.chunk }

        func read(at offset: UInt64, count: Int) async throws -> Data {
            if offset + UInt64(count) <= UInt64(first.count) { return first[(first.startIndex + Int(offset))..<(first.startIndex + Int(offset) + count)] }
            guard offset < info.size else { return Data() }
            return try await place.get(bucket, key, offset, count, tag: tag).1
        }
        /// Each read already insists on the same version.
        func entry() async throws -> FileEntry { info }
        func close() async {}
    }

    public func writer(_ path: String, _ start: FileStart) async throws -> any FileWriter { throw FileError.failed("A file in a bucket can only be replaced as a whole.") }

    public func upload(to path: String, size: UInt64, tag: String, replacing: Bool) async throws -> any FileUpload {
        let (bucket, key) = try object(path)
        let type = UTType(filenameExtension: (path as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        // At most 10,000 pieces.
        let chunk = max(Self.chunk, (Int(clamping: size) / 9000 / 1_048_576 + 1) * 1_048_576)
        guard size > UInt64(chunk) else { return Upload(place: self, bucket: bucket, key: key, type: type, replacing: replacing, chunk: chunk, id: nil, tag: tag, parts: [:]) }
        if let old = await ledger[tag], old.place == id, old.bucket == bucket, old.key == key, old.chunk == chunk {
            struct Parts: Decodable { let Parts: [Part]? }
            do {
                let parts = try await tool.call("list-parts", [("bucket", bucket), ("key", key), ("upload-id", old.id)], as: Parts.self).Parts ?? []
                let good = parts.filter { part in part.Size == min(UInt64(chunk), size - min(size, UInt64(part.PartNumber - 1) * UInt64(chunk))) }
                return Upload(place: self, bucket: bucket, key: key, type: type, replacing: replacing, chunk: chunk, id: old.id, tag: tag, parts: Dictionary(good.map { ($0.PartNumber, $0) }) { $1 })
            } catch FileError.notFound { await ledger.set(tag, nil) }
        }
        struct Begun: Decodable { let UploadId: String }
        let new = try await tool.call("create-multipart-upload", [("bucket", bucket), ("key", key), ("content-type", type)], as: Begun.self).UploadId
        await ledger.set(tag, .init(place: id, bucket: bucket, key: key, id: new, chunk: chunk, began: .now))
        return Upload(place: self, bucket: bucket, key: key, type: type, replacing: replacing, chunk: chunk, id: new, tag: tag, parts: [:])
    }

    public func discardUpload(to path: String, tag: String) async { await cancel(tag) }

    private func cancel(_ tag: String) async {
        guard let old = await ledger[tag] else { return }
        do { try await tool.call("abort-multipart-upload", [("bucket", old.bucket), ("key", old.key), ("upload-id", old.id)]) } catch FileError.notFound {} catch { return }
        await ledger.set(tag, nil)
    }

    /// What the service said about one piece. It wants to hear the same at the end.
    private struct Part: Codable, Sendable {
        var PartNumber: Int
        var ETag: String
        var Size: UInt64?
        var ChecksumCRC32: String?, ChecksumCRC32C: String?, ChecksumCRC64NVME: String?, ChecksumSHA1: String?, ChecksumSHA256: String?
    }

    private actor Upload: FileUpload {
        let place: S3Place
        let bucket: String, key: String, type: String, replacing: Bool
        nonisolated let chunk: Int
        /// `nil` for a file in one piece.
        let id: String?
        let tag: String
        private var parts: [Int: Part]
        private var single = Data()

        init(place: S3Place, bucket: String, key: String, type: String, replacing: Bool, chunk: Int, id: String?, tag: String, parts: [Int: Part]) {
            (self.place, self.bucket, self.key, self.type, self.replacing, self.chunk, self.id, self.tag, self.parts) = (place, bucket, key, type, replacing, chunk, id, tag, parts)
        }

        var finished: Set<Int> { Set(parts.keys.map { $0 - 1 }) }
        /// Refused if somebody else made the file meanwhile.
        private var condition: [(String, String)] { replacing ? [] : [("if-none-match", "*")] }

        func write(_ data: Data, piece: Int) async throws {
            guard let id else { single = data; return }
            struct Answer: Decodable { let ETag: String, ChecksumCRC32: String?, ChecksumCRC32C: String?, ChecksumCRC64NVME: String?, ChecksumSHA1: String?, ChecksumSHA256: String? }
            let file = try Temporary(data)
            let answer = try await place.tool.call("upload-part", [("bucket", bucket), ("key", key), ("upload-id", id), ("part-number", "\(piece + 1)"), ("body", file.path)], timeout: .seconds(900), as: Answer.self)
            parts[piece + 1] = Part(PartNumber: piece + 1, ETag: answer.ETag, ChecksumCRC32: answer.ChecksumCRC32, ChecksumCRC32C: answer.ChecksumCRC32C, ChecksumCRC64NVME: answer.ChecksumCRC64NVME, ChecksumSHA1: answer.ChecksumSHA1, ChecksumSHA256: answer.ChecksumSHA256)
        }

        func finish() async throws {
            guard let id else {
                let file = try Temporary(single)
                try await place.tool.call("put-object", [("bucket", bucket), ("key", key), ("body", file.path), ("content-type", type)] + condition, timeout: .seconds(900))
                return
            }
            struct List: Encodable { let Parts: [Part] }
            let list = parts.values.sorted { $0.PartNumber < $1.PartNumber }.map { part in var part = part; part.Size = nil; return part }
            let file = try Temporary(JSONEncoder().encode(List(Parts: list)))
            try await place.tool.call("complete-multipart-upload", [("bucket", bucket), ("key", key), ("upload-id", id), ("multipart-upload", "file://\(file.path)")] + condition, timeout: .seconds(600))
            await place.ledger.set(tag, nil)
        }
    }
}
