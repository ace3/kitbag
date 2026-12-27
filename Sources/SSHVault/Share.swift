import Foundation

/// The decision to let agents see a folder's secrets, or not any more.
struct Share: Codable, Hashable, Sendable {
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
        var shares = allShares
        if let index = shares.firstIndex(where: { $0.folder == folder }) {
            guard shares[index].isShared != isShared else { return }
            shares[index].isShared = isShared
            shares[index].changed = max(Self.now(), shares[index].changed + 1)
        } else {
            guard isShared else { return }
            shares.append(Share(folder: folder, isShared: true, changed: Self.now()))
        }
        try setShares(Share.merged(shares, []))
    }
}
