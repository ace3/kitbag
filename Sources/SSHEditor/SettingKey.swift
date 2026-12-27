import Foundation

enum SettingKey {
    static let appearance = "appearance"
    static let accent = "accent"
    static let interfaceStyle = "interfaceStyle"
    static let swipeBetweenSpaces = "swipeBetweenSpaces"
    static let themeTint = "themeTint"
    static let sidebarWidth = "sidebarWidth"
    static let panelWidth = "panelWidth"
    static let groupOrder = "groupOrder"
    static let currentGroup = "currentGroup"
    static let terminalApp = "terminalApp"
    /// `Match exec` commands the user has allowed `ssh -G` to run.
    static let approvedCommands = "approvedCommands"
    /// Folders whose files another tool writes. Read-only in the app.
    static let managedFolders = "managedFolders"
    static let vaultSync = "vaultSync"
    static let vaultHours = "vaultHours"
    /// Public keys the vault gave to ssh-agent.
    static let vaultLent = "vaultLent"
    static let vaultOrigins = "vaultOrigins"
    /// Whether AI agents may ask for secrets.
    static let agentAccess = "agentAccess"
    static let sidebarAutoHides = "sidebarAutoHides"
    static let foldedSidebarSections = "foldedSidebarSections"
    static let pageFrame = "pageFrame"
    static let pageFrameWidth = "pageFrameWidth"
    static let pageCornerRadius = "pageCornerRadius"
    static let pageFrameInFullScreen = "pageFrameInFullScreen"

    static func registerDefaults(in defaults: UserDefaults) {
        defaults.register(defaults: [
            swipeBetweenSpaces: true,
            // Resume would photograph the window after every change; `MainWindowSetup` saves the frame instead.
            "ApplePersistenceIgnoreState": true,
        ])
    }
}
