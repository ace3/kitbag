import Foundation

/// A file that is gone when nothing uses it any more.
final class TemporaryFile: Sendable {
    let path = FileManager.default.temporaryDirectory.path + "/kitbag-\(UUID().uuidString)"
    init(_ data: Data? = nil) throws {
        guard FileManager.default.createFile(atPath: path, contents: data ?? Data(), attributes: [.posixPermissions: 0o600]) else { throw FileError.failed("A temporary file couldn’t be made.") }
    }
    deinit { unlink(path) }
    var data: Data { get throws { try Data(contentsOf: URL(fileURLWithPath: path)) } }
}

/// Lets only so many programs run at once.
actor Slots {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ count: Int) { free = count }
    func take() async { if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } } }
    func give() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
}
