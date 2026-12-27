import AgentAccess
import Darwin
import Foundation
import Security
import SSHVault

/// How Chrome reaches the app: the extension sends a message, Chrome starts the helper for it, and the helper passes it on.
public enum BrowserLink {
    /// Follows from the public key in the extension's manifest.
    public static let extensionID = "fmceilhbejfpdkehbihdidahhmjifofh"
    public static let hostName = "io.github.ace3.ssheditor"
    public static let origin = "chrome-extension://\(extensionID)/"

    public static func socket(home: String) -> String { "\(home)/Library/Application Support/SSH Editor/Browser/app.sock" }

    /// Where Chrome looks for the helper.
    public static func manifest(home: String) -> URL { URL(fileURLWithPath: home).appending(path: "Library/Application Support/Google/Chrome/NativeMessagingHosts/\(hostName).json") }

    public static func manifestText(helper: String) -> String {
        JSONValue.object([
            .init("name", .string(hostName)), .init("description", .string("Lets the SSH Editor extension fill logins")), .init("path", .string(helper)),
            .init("type", .string("stdio")), .init("allowed_origins", .array([.string(origin)])),
        ]).pretty + "\n"
    }

    // MARK: Messages

    static let maximumMessage = 1024 * 1024

    /// Chrome puts the length before each message, as four bytes in the Mac's own order.
    public static func readMessage(_ read: (Int) -> Data?) -> JSONValue? {
        guard let head = read(4), head.count == 4 else { return nil }
        let count = head.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        guard (1...maximumMessage).contains(count), let body = read(count), body.count == count, let text = String(data: body, encoding: .utf8) else { return nil }
        return try? JSONValue(parsing: text)
    }

    public static func message(_ value: JSONValue) -> Data {
        let body = Data(value.compact.utf8)
        return withUnsafeBytes(of: UInt32(body.count)) { Data($0) } + body
    }

    // MARK: Who is calling

    /// Whether a connection comes from this app's helper, started by the real Chrome. Another program of the same user can
    /// open the socket too, but it can't pass for either: macOS vouches for a running program's signature.
    public static func isFromChrome(_ connection: Int32, helper: String, checksBrowser: Bool = true) -> Bool {
        var token = audit_token_t(), size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        let data = withUnsafeBytes(of: token) { Data($0) }
        guard let code = guest([kSecGuestAttributeAudit: data]), path(of: code) == URL(fileURLWithPath: helper).resolvingSymlinksInPath().path else { return false }
        guard checksBrowser else { return true }
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid_t(bitPattern: token.val.5), PROC_PIDTBSDINFO, 0, &info, length) == length else { return false }
        return guest([kSecGuestAttributePid: Int(info.pbi_ppid)], "anchor apple generic and identifier \"com.google.Chrome\" and certificate leaf[subject.OU] = \"EQHXZ8M8AV\"") != nil
    }

    /// The running program, if its signature is intact and fits.
    private static func guest(_ attributes: [CFString: Any], _ requirement: String? = nil) -> SecCode? {
        var code: SecCode?, rule: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess, let code else { return nil }
        if let requirement { guard SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess else { return nil } }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess ? code : nil
    }

    private static func path(of code: SecCode) -> String? {
        var still: SecStaticCode?, url: CFURL?
        guard SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still, SecCodeCopyPath(still, [], &url) == errSecSuccess, let url else { return nil }
        return (url as URL).resolvingSymlinksInPath().path
    }
}
