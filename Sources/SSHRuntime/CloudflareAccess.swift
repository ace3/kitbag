import Foundation

/// Whether Cloudflare asks for a sign-in before SSH to a hostname, and whether there is a valid one.
public enum AccessStatus: Hashable, Sendable {
    case signedIn
    case signInNeeded
    /// Cloudflare has no Access application for the hostname. Connecting still works.
    case notProtected
    /// `cloudflared` isn't installed at the configured path.
    case missingProgram
    /// The hostname or Cloudflare can't be reached.
    case unreachable(String)
    /// cloudflared said something this app doesn't know. Never shown as OK.
    case unknown(String)
}

public struct CloudflareAccess: Sendable {
    /// The `cloudflared` program, by its full path.
    let program: String

    /// `nil` if the program named in a `ProxyCommand` can't be found.
    public init?(program: String) {
        guard let path = Doctor.cloudflaredPath(program) else { return nil }
        self.program = path
    }

    /// Doesn't sign in or open a browser.
    public func status(of hostname: String) async -> AccessStatus {
        // Prints an access token when signed in, so its output is never read.
        do {
            let result = try await CommandRunner.run(program, ["access", "token", "--app=https://\(hostname)"], timeout: .seconds(15), keepsOutput: false)
            return Self.status(exitCode: result.status, errorOutput: result.errorOutput)
        } catch CommandError.timedOut {
            return .unreachable("Cloudflare didn’t answer in time.")
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    static func status(exitCode: Int32, errorOutput: String) -> AccessStatus {
        func says(_ text: String) -> Bool { errorOutput.localizedCaseInsensitiveContains(text) }
        // The text comes first: a missing token may still exit with 0.
        if says("failed to find Access application") { return .notProtected }
        if says("Unable to find token") || says("token is expired") { return .signInNeeded }
        let line = Secrets.removed(from: errorOutput.split(separator: "\n").last.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
        if says("no such host") { return .unreachable("The hostname doesn’t exist.") }
        if says("failed to get app info") { return .unreachable(line) }
        return exitCode == 0 ? .signedIn : .unknown(line.isEmpty ? "cloudflared stopped with code \(exitCode)." : line)
    }

    /// Opens the browser and waits for the sign-in. The token it prints is thrown away.
    public func signIn(to hostname: String) async throws -> Bool {
        try await CommandRunner.run(program, ["access", "login", "https://\(hostname)"], timeout: .seconds(300), keepsOutput: false).status == 0
    }

    public func version() async -> String? {
        let output = try? await CommandRunner.run(program, ["--version"]).output
        return output?.split(separator: " ").first { $0.first?.isNumber == true }.map(String.init)
    }
}
