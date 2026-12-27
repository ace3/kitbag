// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SSHEditor",
    platforms: [.macOS(.v15)],
    targets: [
        // Reads, edits and saves SSH config files. No UI code.
        .target(name: "SSHConfigKit"),
        // Runs ssh and other command-line tools.
        .target(name: "SSHRuntime", dependencies: ["SSHConfigKit"]),
        // The encrypted key vault, its sync, and handing keys to ssh-agent.
        .target(name: "SSHVault", dependencies: ["SSHRuntime"]),
        .executableTarget(
            name: "SSHEditor",
            dependencies: ["SSHConfigKit", "SSHRuntime", "SSHVault"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "SSHConfigKitTests", dependencies: ["SSHConfigKit"]),
        .testTarget(name: "SSHRuntimeTests", dependencies: ["SSHRuntime", "SSHConfigKit"]),
        .testTarget(name: "SSHVaultTests", dependencies: ["SSHVault", "SSHRuntime"], exclude: ["fake-s3.py"]),
    ]
)
