import Foundation

/// The message types of SFTP version 3, https://datatracker.ietf.org/doc/html/draft-ietf-secsh-filexfer-02
enum SFTPType: UInt8 {
    case start = 1, version = 2, open = 3, close = 4, read = 5, write = 6, lstat = 7, fstat = 8, setstat = 9, opendir = 11, readdir = 12
    case remove = 13, mkdir = 14, rmdir = 15, realpath = 16, stat = 17, rename = 18
    case status = 101, handle = 102, data = 103, name = 104, attributes = 105, extended = 200, extendedReply = 201
}

struct SFTPWriter {
    private(set) var data = Data()
    mutating func add(_ value: UInt8) { data.append(value) }
    mutating func add(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func add(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
    mutating func add(_ value: Data) { add(UInt32(value.count)); data.append(value) }
    mutating func add(_ value: String) { add(Data(value.utf8)) }
}

/// Reads what a server sent. Every length is checked, because nothing about it can be trusted.
struct SFTPReader {
    struct Malformed: Error {}
    private var rest: Data
    init(_ data: Data) { rest = data }
    var isAtEnd: Bool { rest.isEmpty }

    private mutating func take(_ count: Int) throws -> Data {
        guard count <= rest.count else { throw Malformed() }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }
    mutating func byte() throws -> UInt8 { try take(1).first! }
    mutating func number() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func long() throws -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func bytes() throws -> Data { try take(Int(number())) }

    /// Size, owner, permissions and times, whichever the server knows.
    mutating func entry(named name: String) throws -> FileEntry {
        let flags = try number()
        var entry = FileEntry(name: name, kind: .other)
        if flags & 1 != 0 { entry.size = try long() }
        if flags & 2 != 0 { (entry.owner, entry.group) = (try number(), try number()) }
        if flags & 4 != 0 {
            let mode = try number()
            entry.mode = UInt16(mode & 0o7777)
            entry.kind = switch mode & 0o170000 { case 0o100000, 0: .file; case 0o040000: .folder; case 0o120000: .link; default: .other }
        }
        if flags & 8 != 0 {
            _ = try number()
            entry.modified = Date(timeIntervalSince1970: Double(try number()))
        }
        if flags & 0x8000_0000 != 0 { for _ in 0..<(try number()) { _ = try bytes(); _ = try bytes() } }
        return entry
    }
}
