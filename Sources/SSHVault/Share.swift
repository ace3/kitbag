import Foundation

/// The decision to let agents see a folder's secrets or use a host, or not any more.
struct Share: Codable, Hashable, Sendable {
    /// Or a host's name.
    let folder: String
    var isShared: Bool
    var changed: Int64

    /// The later decision counts; of two at the same moment, the stricter one.
    static func merged(_ mine: [Share], _ theirs: [Share]) -> [Share] {
        var byFolder: [String: Share] = [:]
        for share in mine + theirs {
            if let known = byFolder[share.folder], (known.changed, known.isShared ? 0 : 1) >= (share.changed, share.isShared ? 0 : 1) { continue }
            byFolder[share.folder] = share
        }
        return byFolder.values.sorted { $0.folder < $1.folder }
    }
}

extension Vault {
    /// With every folder inside them.
    public var sharedFolders: [String] { allShares.filter(\.isShared).map(\.folder) }

    public mutating func setShared(_ folder: String, _ isShared: Bool) throws {
        guard Secret.isValidPath(folder) else { throw VaultError.invalidPath }
        if let shares = Self.changed(allShares, folder, isShared) { try setShares(shares) }
    }

    public var sharedHosts: [String] { allHostShares.filter(\.isShared).map(\.folder) }

    public mutating func setSharedHost(_ name: String, _ isShared: Bool) throws {
        if let shares = Self.changed(allHostShares, name, isShared) { try setHostShares(shares) }
    }

    /// `nil` if it is that way already.
    private static func changed(_ shares: [Share], _ name: String, _ isShared: Bool) -> [Share]? {
        let known = shares.first { $0.folder == name }
        guard known?.isShared ?? false != isShared else { return nil }
        return Share.merged(shares.filter { $0.folder != name } + [Share(folder: name, isShared: isShared, changed: max(now(), (known?.changed ?? 0) + 1))], [])
    }
}
