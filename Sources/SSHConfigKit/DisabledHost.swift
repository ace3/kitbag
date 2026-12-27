import Foundation

/// A host that is turned off. Every line of its section starts with `#off> `, so ssh and other editors
/// see comments, and taking the prefix away gives back the exact lines.
public struct DisabledHost: Sendable {
    static let prefix = Array("#off> ".utf8)

    public let lines: Range<Int>
    /// Its lines without the prefix.
    public let document: ConfigDocument

    static func contains(_ line: ConfigLine) -> Bool { line.content.starts(with: prefix) }

    static func commented(_ lines: [ConfigLine]) -> [ConfigLine] { lines.map { ConfigLine(content: prefix + $0.content, ending: $0.ending) } }
}

extension ConfigDocument {
    /// The first `Host` section.
    var host: ConfigBlock? { blocks.first { $0.kind == .host } }

    public var disabledHosts: [DisabledHost] {
        var hosts: [DisabledHost] = [], index = 0
        while index < lines.count {
            guard DisabledHost.contains(lines[index]) else { index += 1; continue }
            var end = index
            var inner: [ConfigLine] = []
            while end < lines.count, DisabledHost.contains(lines[end]) {
                let line = ConfigLine(content: Array(lines[end].content.dropFirst(DisabledHost.prefix.count)), ending: lines[end].ending)
                // Two that touch are still two.
                if line.directive?.key == "host", inner.contains(where: { $0.directive?.key == "host" }) { break }
                inner.append(line)
                end += 1
            }
            hosts.append(DisabledHost(lines: index..<end, document: ConfigDocument(lines: inner)))
            index = end
        }
        return hosts
    }

    public mutating func disable(_ block: ConfigBlock) throws {
        try check(block)
        guard block.kind == .host else { throw ConfigEditError.notAHost }
        replaceLines(block.lines, with: DisabledHost.commented(Array(lines[block.lines])))
    }

    public mutating func enable(_ host: DisabledHost) {
        replaceLines(host.lines, with: host.document.lines)
    }
}
