import Foundation

/// The address a login is for, and which pages may get it.
public struct Website: Equatable, Sendable {
    /// Without `www.`, and as browsers send it: small letters, with other alphabets in their `xn--` form.
    public let host: String
    let isInsecure: Bool
    let port: Int?

    /// From what a person types, such as `github.com` or `http://nas.local:5000/login`.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let parts = URLComponents(string: text.contains("://") ? text : "https://\(text)"), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme), parts.user == nil,
              var host = parts.encodedHost?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www."), host.split(separator: ".").count > 2 { host = String(host.dropFirst(4)) }
        self.host = host
        isInsecure = scheme == "http"
        port = parts.port == (isInsecure ? 80 : 443) ? nil : parts.port
    }

    /// The page itself, or a part of the site such as `gist.github.com` for `github.com`. Never the other way round,
    /// because `someone.github.io` says nothing about `github.io`.
    public func covers(_ page: String) -> Bool {
        guard page.contains("://"), let other = Website(page), port == other.port else { return false }
        // What is typed on a page without https can be read on the way, so the login has to say http itself.
        guard !other.isInsecure || isInsecure || Self.isThisMac(host) else { return false }
        if host == other.host { return true }
        let labels = host.split(separator: ".")
        return labels.count > 1 && !Self.isNumeric(host) && other.host.hasSuffix(".\(host)")
    }

    /// For a new login made on this page.
    public var text: String { (isInsecure ? "http://" : "") + host + (port.map { ":\($0)" } ?? "") }

    private static func isNumeric(_ host: String) -> Bool { host.hasPrefix("[") || host.utf8.allSatisfy { (0x30...0x39).contains($0) || $0 == 0x2E } }
    private static func isThisMac(_ host: String) -> Bool { ["localhost", "127.0.0.1", "[::1]"].contains(host) || host.hasSuffix(".localhost") }
}
