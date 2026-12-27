import Foundation

/// Where a connection can open.
public enum TerminalApp: String, CaseIterable, Identifiable, Sendable {
    case iTerm, terminal
    /// The app's own.
    case builtIn

    public var id: Self { self }

    public var title: String {
        switch self {
        case .iTerm: "iTerm"
        case .terminal: "Terminal"
        case .builtIn: "SSH Editor"
        }
    }

    /// `nil` for the app itself.
    public var bundleID: String? {
        switch self {
        case .iTerm: "com.googlecode.iterm2"
        case .terminal: "com.apple.Terminal"
        case .builtIn: nil
        }
    }

    /// Takes the command as an argument, so nothing is ever pasted into the script. The command goes to
    /// a normal shell, so the tab and any error stay after ssh ends.
    var script: String? {
        switch self {
        case .iTerm:
            """
            on run argv
                tell application "iTerm"
                    activate
                    if (count of windows) is 0 then
                        set target to current session of (create window with default profile)
                    else
                        tell current window to set target to current session of (create tab with default profile)
                    end if
                    tell target to write text (item 1 of argv)
                end tell
            end run
            """
        case .terminal:
            """
            on run argv
                tell application "Terminal"
                    activate
                    do script (item 1 of argv)
                end tell
            end run
            """
        case .builtIn: nil
        }
    }
}

public enum ConnectError: Error, Equatable {
    /// The name has characters a shell could act on.
    case unsafeName(String)
    /// macOS doesn't let this app control the terminal.
    case notPermitted(TerminalApp)
    case failed(String)
}

public enum Connector {
    /// What is typed in the terminal. The full path avoids a shell alias named `ssh`.
    public static func command(for alias: String) throws -> String {
        let isSafe = alias.utf8.allSatisfy { c in
            (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || "._-@:+%".utf8.contains(c)
        }
        guard isSafe, !alias.isEmpty, !alias.hasPrefix("-") else { throw ConnectError.unsafeName(alias) }
        return "/usr/bin/ssh \(alias)"
    }

    public static func connect(to alias: String, in app: TerminalApp) async throws {
        guard let script = app.script else { return }
        let command = try command(for: alias)
        // Long enough to answer the permission question macOS asks the first time.
        let result = try await CommandRunner.run("/usr/bin/osascript", ["-e", script, command], timeout: .seconds(120))
        guard result.status == 0 else {
            if result.errorOutput.contains("-1743") { throw ConnectError.notPermitted(app) }
            throw ConnectError.failed(result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
