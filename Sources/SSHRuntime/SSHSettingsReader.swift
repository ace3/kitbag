import Foundation
import SSHConfigKit

/// Reads a host's settings with `ssh -G`, which prints them without connecting. It does run `Match exec`
/// commands, so callers check those first.
public struct SSHSettingsReader: EffectiveSettingsReader {
    public init() {}

    public func settings(for alias: String, configPath: String) async throws -> EffectiveSettings {
        guard !alias.isEmpty, !alias.hasPrefix("-") else { throw ConfigRejected(message: "“\(alias)” can’t be used as a host name.") }
        return try await read(["-F", configPath, "-G", "--", alias])
    }

    /// What a plain `ssh <alias>` uses: the user's config, then the one for the whole Mac.
    public func currentSettings(for alias: String) async throws -> EffectiveSettings {
        guard !alias.isEmpty, !alias.hasPrefix("-") else { throw ConfigRejected(message: "“\(alias)” can’t be used as a host name.") }
        return try await read(["-G", "--", alias])
    }

    private func read(_ arguments: [String]) async throws -> EffectiveSettings {
        let result = try await CommandRunner.run("/usr/bin/ssh", arguments)
        guard result.status == 0 else {
            throw ConfigRejected(message: result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var settings: EffectiveSettings = [:]
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            settings[parts[0], default: []].append(parts.count > 1 ? parts[1] : "")
        }
        return settings
    }
}
