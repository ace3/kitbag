// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kitbag",
    platforms: [.macOS(.v15)],
    dependencies: [
        // The terminal. An exact version, because it handles what servers send.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6", traits: []),
    ],
    targets: [
        // Reads, edits and saves SSH config files. No UI code.
        .target(name: "SSHConfigKit"),
        // Runs ssh and other command-line tools.
        .target(name: "SSHRuntime", dependencies: ["SSHConfigKit"]),
        // The encrypted key vault, its sync, and handing keys to ssh-agent.
        .target(name: "SSHVault", dependencies: ["SSHRuntime"]),
        // Lists and copies files on this Mac, on servers, in buckets and in cloud drives.
        .target(name: "RemoteFiles", dependencies: ["SSHRuntime"]),
        // Code and commands as Markdown files. No UI code.
        .target(name: "Snippets", dependencies: ["TextFolders"]),
        // Sheets of calculations. No UI code, and no access to anything else.
        .target(name: "Calculator"),
        // Adds up what folders take on the disk. No UI code.
        .target(name: "DiskUsage"),
        // How the panes of a terminal tab share its space. No UI code.
        .target(name: "Panes"),
        // Text files in a folder the user chose, kept safe from being overwritten.
        .target(name: "TextFolders"),
        // What AI agents can ask for, over MCP, and the rules for answering.
        .target(name: "AgentAccess", dependencies: ["SSHRuntime", "SSHVault"]),
        // Fills logins in Chrome.
        .target(name: "BrowserAccess", dependencies: ["AgentAccess", "SSHVault"]),
        // Started by Chrome; passes the extension's requests on to the app.
        .executableTarget(name: "kitbag-browser", dependencies: ["AgentAccess", "BrowserAccess", "SSHVault"]),
        // Started by an agent; passes its requests on to the app.
        .executableTarget(name: "kitbag-mcp", dependencies: ["AgentAccess"]),
        .executableTarget(
            name: "Kitbag",
            dependencies: ["SSHConfigKit", "SSHRuntime", "SSHVault", "AgentAccess", "BrowserAccess", "RemoteFiles", "Snippets", "Calculator", "TextFolders", "DiskUsage", "Panes", "SwiftTerm"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "SSHConfigKitTests", dependencies: ["SSHConfigKit"]),
        .testTarget(name: "SSHRuntimeTests", dependencies: ["SSHRuntime", "SSHConfigKit"]),
        .testTarget(name: "SSHVaultTests", dependencies: ["SSHVault", "SSHRuntime"], exclude: ["fake-s3.py"], resources: [.copy("ssh-editor-1.6-vault.json")]),
        .testTarget(name: "RemoteFilesTests", dependencies: ["RemoteFiles", "SSHRuntime"], resources: [.copy("fake-s3.py")]),
        .testTarget(name: "SnippetsTests", dependencies: ["Snippets"]),
        .testTarget(name: "CalculatorTests", dependencies: ["Calculator"]),
        .testTarget(name: "DiskUsageTests", dependencies: ["DiskUsage"]),
        .testTarget(name: "PanesTests", dependencies: ["Panes"]),
        .testTarget(name: "BrowserAccessTests", dependencies: ["BrowserAccess", "AgentAccess", "SSHVault"]),
        .testTarget(name: "AgentAccessTests", dependencies: ["AgentAccess", "SSHRuntime", "SSHVault"]),
    ]
)
