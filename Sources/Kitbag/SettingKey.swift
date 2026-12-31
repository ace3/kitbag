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
    static let terminalFont = "terminalFont"
    static let terminalFontSize = "terminalFontSize"
    static let terminalOptionIsMeta = "terminalOptionIsMeta"
    /// Whether programs on a server may put text on the clipboard.
    static let terminalServersCopy = "terminalServersCopy"
    /// Whether programs on this Mac and on servers may show notifications.
    static let terminalNotifies = "terminalNotifies"
    static let terminalServersNotify = "terminalServersNotify"
    /// Whether a connection ends by itself when the server stops answering.
    static let terminalEndsSilent = "terminalEndsSilent"
    /// Hosts whose session tmux or screen keeps, such as `web1: tmux:main`.
    static let sessionKeepers = "sessionKeepers"
    /// `Match exec` commands the user has allowed `ssh -G` to run.
    static let approvedCommands = "approvedCommands"
    /// Folders whose files another tool writes. Read-only in the app.
    static let managedFolders = "managedFolders"
    /// The app that edits files of a server.
    static let fileEditor = "fileEditor"
    /// Buckets on the Files page, without their keys.
    static let buckets = "buckets"
    /// What a folder sync leaves alone, such as `.DS_Store node_modules`.
    static let syncLeavesOut = "syncLeavesOut"
    /// Where the snippets are, such as `~/Documents/Snippets`.
    static let snippetFolder = "snippetFolder"
    static let snippetListWidth = "snippetListWidth"
    /// Whether abbreviations of snippets are replaced in other apps too.
    static let expandsInOtherApps = "expandsInOtherApps"
    /// Where the calculator's sheets are, such as `~/Documents/Sheets`.
    static let sheetFolder = "sheetFolder"
    static let sheetListWidth = "sheetListWidth"
    static let diskListWidth = "diskListWidth"
    /// What the quick calculation says.
    static let quickCalculation = "quickCalculation"
    /// The keys that open the calculator window in any app. See `HotKey.saved`.
    static let calculatorShortcut = "calculatorShortcut"
    /// The most decimals of an answer.
    static let calculatorPlaces = "calculatorPlaces"
    /// Whether answers have commas, as in 1,234,567.
    static let calculatorGroups = "calculatorGroups"
    /// How large answers are written. See `Format.Large`.
    static let calculatorLarge = "calculatorLarge"
    /// The paths of the sheets that stay at the top of the list.
    static let calculatorPinned = "calculatorPinned"
    /// The order of the sheets in the list. See `SheetOrder`.
    static let calculatorOrder = "calculatorOrder"
    /// The size of the text of a sheet, in points.
    static let calculatorTextSize = "calculatorTextSize"
    /// How wide the answers of a sheet are, in points. 0 goes with the width of the window.
    static let calculatorAnswerWidth = "calculatorAnswerWidth"
    /// Names that every sheet can use, as the lines of a sheet.
    static let calculatorNames = "calculatorNames"
    /// What the footer of a sheet shows of its answers. See `SheetSummary.Kind`.
    static let calculatorSummary = "calculatorSummary"
    /// The keys that open the terminal window in any app.
    static let terminalShortcut = "terminalShortcut"
    /// As a part of the screen.
    static let terminalWindowHeight = "terminalWindowHeight"
    static let terminalWindowHides = "terminalWindowHides"
    /// Port forwards that open when the app starts.
    static let startingTunnels = "startingTunnels"
    /// Whether any is turned on now, which keeps the app in the menu bar.
    static let hasTunnels = "hasTunnels"
    /// Hosts on the Overview page.
    static let watchedServers = "watchedServers"
    static let vaultSync = "vaultSync"
    static let vaultHours = "vaultHours"
    /// Public keys the vault gave to ssh-agent.
    static let vaultLent = "vaultLent"
    static let vaultOrigins = "vaultOrigins"
    /// Whether AI agents may ask for secrets.
    static let agentAccess = "agentAccess"
    /// Whether the extension in Chrome may ask for logins.
    static let browserAccess = "browserAccess"
    static let sidebarAutoHides = "sidebarAutoHides"
    static let foldedSidebarSections = "foldedSidebarSections"
    static let pageFrame = "pageFrame"
    static let pageFrameWidth = "pageFrameWidth"
    static let pageCornerRadius = "pageCornerRadius"
    static let pageFrameInFullScreen = "pageFrameInFullScreen"

    static func registerDefaults(in defaults: UserDefaults) {
        defaults.register(defaults: [
            swipeBetweenSpaces: true,
            terminalFontSize: 13.0,
            terminalOptionIsMeta: true,
            terminalServersCopy: true,
            terminalNotifies: true,
            terminalServersNotify: true,
            terminalEndsSilent: true,
            terminalWindowHides: true,
            calculatorPlaces: 6,
            calculatorGroups: true,
            calculatorTextSize: 14.0,
            // Resume would photograph the window after every change; `MainWindowSetup` saves the frame instead.
            "ApplePersistenceIgnoreState": true,
        ])
    }
}
