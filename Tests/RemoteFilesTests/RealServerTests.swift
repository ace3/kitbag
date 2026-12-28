import Foundation
import SSHRuntime
import Testing
@testable import RemoteFiles

/// Copies a small file to hosts of your own and back, in a new folder that is deleted again.
/// Run with `KITBAG_REAL_FILES=server,vm swift test --filter RealServers`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KITBAG_REAL_FILES"] != nil)) struct RealServers {
    static let names = (ProcessInfo.processInfo.environment["KITBAG_REAL_FILES"] ?? "").split(separator: ",").map(String.init)

    @Test(arguments: names) func thereAndBack(_ name: String) async throws {
        let clock = ContinuousClock(), folder = try Folder(), mac = LocalPlace()
        let target = try await RemoteTarget.find(name, configPath: nil, home: NSHomeDirectory())
        var start = clock.now
        let place = try await SFTPPlace.connect(name, target.sftpArguments())
        defer { place.disconnect() }
        let connected = clock.now - start, home = try await place.home()
        start = clock.now
        let count = try await place.list(home).count
        print("\(name): connected in \(connected), \(count) items listed in \(clock.now - start)")

        let remote = FilePath.join(home, ".kitbag-test-\(UUID().uuidString.prefix(8))")
        try await place.makeFolder(remote)
        do {
            var data = Data(count: 3_000_000)
            data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try data.write(to: URL(fileURLWithPath: folder["one"]))
            start = clock.now
            try await FileCopy(from: folder["one"], in: mac, to: "\(remote)/é one", in: place).run(replacing: false)
            let up = clock.now - start
            start = clock.now
            try await FileCopy(from: "\(remote)/é one", in: place, to: folder["two"], in: mac).run(replacing: false)
            print("\(name): 3 MB up in \(up), down in \(clock.now - start)")
            #expect(folder.data("two") == data)
            // Again over the file that is there now.
            try await FileCopy(from: folder["one"], in: mac, to: "\(remote)/é one", in: place).run(replacing: true)
            #expect(try await place.list(remote).map(\.name) == ["é one"])
        } catch { Issue.record(error) }
        try await FileTree.delete(remote, in: place)
        #expect(try await place.entry(remote, follow: false) == nil)
    }
}
