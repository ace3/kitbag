import Foundation
import SSHRuntime
import Testing
@testable import SSHVault

@Suite struct FolderSync {
    @Test func twoMacs() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url)
        var a = try makeVault(["one"])
        #expect(try await store.read() == nil)
        try await a.sync(with: store)
        var b = try Vault(data: try #require(try await store.read()).data, password: password)
        try b.add(name: "from-b", .generate(comment: ""))
        try a.add(name: "from-a", .generate(comment: ""))
        try await b.sync(with: store)
        try await a.sync(with: store)
        try await b.sync(with: store)
        #expect(a.items == b.items && a.items.count == 3)

        // Nothing new: the file isn't written again, so Dropbox has nothing to upload.
        let version = try await store.read()?.version
        try await a.sync(with: store)
        #expect(try await store.read()?.version == version)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == [FolderStore.fileName])
    }

    @Test func aWriteInBetweenIsNotLost() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url)
        var a = try makeVault(["one"])
        try await a.sync(with: store)
        let old = try #require(try await store.read()).version
        var b = a
        try b.add(name: "from-b", .generate(comment: ""))
        try await b.sync(with: store)
        await #expect(throws: SyncError.changedMeanwhile) { try await store.write(Data(), replacing: old) }
        await #expect(throws: SyncError.changedMeanwhile) { try await store.write(Data(), replacing: nil) }
        try await a.sync(with: store)
        #expect(a.items == b.items)
    }

    /// What Dropbox leaves behind when two Macs save at the same time.
    @Test func conflictedCopies() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url)
        var a = try makeVault(["one"]), b = a
        try await a.sync(with: store)
        try b.add(name: "from-b", .generate(comment: ""))
        try b.data().write(to: folder.url.appending(path: "Kitbag Vault (Mac’s conflicted copy 2026-12-27).json"))
        try Data("junk".utf8).write(to: folder.url.appending(path: "Kitbag Vault (1).json"))
        try await a.sync(with: store)
        #expect(a.items.map(\.name) == ["from-b", "one"])
        #expect(try Vault(data: try #require(try await store.read()).data, password: password).items == a.items)
    }

    /// A Mac with Kitbag, and one that still has SSH Editor 1.6 and so knows only the old file.
    @Test func theFileFromSSHEditor() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url), old = folder.url.appending(path: "SSH Editor Vault.json"), new = folder.url.appending(path: "Kitbag Vault.json")
        var a = try makeVault(["one", "two"]), b = a
        try a.data().write(to: old)
        // Without a change, too, or this Mac would never leave the old file.
        try await a.sync(with: store)
        #expect(try Data(contentsOf: new) == a.data() && Data(contentsOf: old) == a.data())

        try b.add(name: "from-b", .generate(comment: ""))
        try b.data().write(to: old)
        try a.delete(#require(a.items.first { $0.name == "one" }).id)
        try await a.sync(with: store)
        #expect(a.items.map(\.name).sorted() == ["from-b", "two"])
        #expect(try Vault(data: Data(contentsOf: new), password: password).items == a.items)
        #expect(try Data(contentsOf: old) == b.data())

        let version = try await store.read()?.version
        try await a.sync(with: store)
        #expect(try await store.read()?.version == version)

        // The old file has the old password from now on, and is left alone.
        try a.setPassword(other)
        try await a.sync(with: store)
        try await a.sync(with: store)
        #expect(try Vault(data: Data(contentsOf: new), password: other).items == a.items)
    }

    @Test func aNewMacOpensTheFileFromSSHEditor() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url), a = try makeVault(["one"])
        try a.data().write(to: folder.url.appending(path: "SSH Editor Vault.json"))
        #expect(try Vault(data: #require(try await store.read()).data, password: password).items == a.items)
    }

    /// Made by SSH Editor 1.6. The name in its header must never change.
    @Test func aVaultFromSSHEditorOpens() throws {
        let vault = try Vault(data: Data(contentsOf: #require(Bundle.module.url(forResource: "ssh-editor-1.6-vault", withExtension: "json"))), password: password)
        #expect(vault.items.map(\.name) == ["one"])
    }

    @Test func aMissingFolderIsNotAnEmptyOne() async throws {
        let store = FolderStore(folder: URL(fileURLWithPath: "/tmp/kitbag-not-there"))
        await #expect(throws: SyncError.missingFolder("/tmp/kitbag-not-there")) { try await store.read() }
    }

    /// A broken or foreign file in the cloud must not replace the vault, or be replaced by it.
    @Test func aBrokenFileStopsTheSync() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url)
        var a = try makeVault(["one"])
        let items = a.items
        try Data("not a vault".utf8).write(to: folder.url.appending(path: FolderStore.fileName))
        do { try await a.sync(with: store); Issue.record("It should fail") } catch { #expect(error as? VaultError == .damaged) }
        #expect(a.items == items)
        #expect(try #require(try await store.read()).data == Data("not a vault".utf8))
    }

    @Test func aNewPasswordReachesTheOtherMac() async throws {
        let folder = try Folder(), store = FolderStore(folder: folder.url)
        var a = try makeVault(["one"]), b = a
        try await a.sync(with: store)
        try b.add(name: "from-b", .generate(comment: ""))
        try a.setPassword(other)
        try await a.sync(with: store)
        do { try await b.sync(with: store); Issue.record("It should ask") } catch { #expect(error as? VaultError == .passwordChanged) }
        try await b.join(store, password: other)
        try await a.sync(with: store)
        #expect(a.items == b.items && a.items.count == 2)
        #expect(b.isPassword(other))
    }
}

/// The real `aws` program with invented credentials, against a server on this Mac.
@Suite(.enabled(if: S3Store.program != nil && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")), .serialized) struct S3Sync {
    final class Server {
        private let process = Process()
        let port: Int
        init(_ folder: Folder) throws {
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "fake-s3.py").path]
            process.standardOutput = output
            try process.run()
            port = try #require(Int(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
            try Data("[profile test]\nregion = eu-central-1\naws_access_key_id = AKIAIOSFODNN7EXAMPLE\naws_secret_access_key = invented\n".utf8).write(to: URL(fileURLWithPath: folder.path("aws")))
            // For the `aws` that this test starts. Nothing reads the user's own profiles.
            setenv("AWS_CONFIG_FILE", folder.path("aws"), 1)
            setenv("AWS_SHARED_CREDENTIALS_FILE", folder.path("none"), 1)
        }
        deinit { process.terminate() }
        func store(_ bucket: String) -> S3Store { S3Store(bucket: bucket, profile: "test", endpoint: "http://127.0.0.1:\(port)") }
    }

    @Test func conditionalWrites() async throws {
        let folder = try Folder(), server = try Server(folder), store = server.store("bucket")
        #expect(await S3Store.profiles() == ["test"])
        #expect(try await store.read() == nil)
        try await store.write(Data("one".utf8), replacing: nil)
        await #expect(throws: SyncError.changedMeanwhile) { try await store.write(Data("two".utf8), replacing: nil) }
        let first = try #require(try await store.read())
        #expect(first.data == Data("one".utf8))
        try await store.write(Data("two".utf8), replacing: first.version)
        await #expect(throws: SyncError.changedMeanwhile) { try await store.write(Data("three".utf8), replacing: first.version) }
        #expect(try await store.read()?.data == Data("two".utf8))
    }

    @Test func twoMacsAndErrors() async throws {
        let folder = try Folder(), server = try Server(folder), store = server.store("bucket")
        var a = try makeVault(["one"]), b = a
        try await a.sync(with: store)
        try b.add(name: "from-b", .generate(comment: ""))
        try await b.sync(with: store)
        try await a.sync(with: store)
        #expect(a.items == b.items && a.items.count == 2)
        do { try await a.sync(with: server.store("forbidden")); Issue.record("It should fail") } catch {
            guard case SyncError.failed(let reason) = error else { throw error }
            #expect(reason.contains("AccessDenied"))
        }
        await #expect(throws: SyncError.failed("The address has to start with https://.")) { try await S3Store(bucket: "b", endpoint: "http://example.com").read() }
    }

    @Test func valuesCannotBecomeOptions() {
        #expect(S3Store(bucket: "--debug", key: "-k", profile: "-p").arguments("get-object") == ["s3api", "get-object", "--bucket=--debug", "--key=-k", "--output=json", "--profile=-p"])
    }
}

extension RemoteVault: Equatable {
    public static func == (a: RemoteVault, b: RemoteVault) -> Bool { a.data == b.data && a.version == b.version }
}
