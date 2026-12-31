import SSHRuntime
import SwiftUI

/// The Settings window (⌘,).
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettings(model: model).tabItem { Label("General", systemImage: "gearshape") }
            TerminalSettingsView(model: model).tabItem { Label("Terminal", systemImage: "apple.terminal") }
            SnippetSettings(expander: model.expander).tabItem { Label("Snippets", systemImage: SidebarPage.snippets.symbol) }
            CalculatorSettings(quick: model.quickCalculator, calculator: model.calculator).tabItem { Label("Calculator", systemImage: SidebarPage.calculator.symbol) }
            LookSettings().tabItem { Label("Appearance", systemImage: "paintpalette") }
            CommandSettings(model: model).tabItem { Label("Commands", systemImage: "checklist") }
        }
        .frame(width: 520)
        .modifier(Themed())
    }
}

private struct GeneralSettings: View {
    let model: AppModel
    @AppStorage(SettingKey.swipeBetweenSpaces) private var swipes = true
    @AppStorage(SettingKey.sidebarAutoHides) private var peeks = true

    var body: some View {
        Form {
            Toggle("Swipe the sidebar to change groups", isOn: $swipes)
            Toggle("Show a hidden sidebar when pointing at the edge", isOn: $peeks)
            LabeledContent("Backups") {
                Button("Show in Finder") {
                    try? FileManager.default.createDirectory(at: model.backupFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    NSWorkspace.shared.open(model.backupFolder)
                }
            }
            Section {
                ForEach(model.scriptFolders, id: \.self) { folder in
                    HStack {
                        Text((folder as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
                        Spacer()
                        Button("Remove") { model.scriptFolders.removeAll { $0 == folder } }
                    }
                }
                Button("Add Folder…", action: addFolder)
            } header: { Text("Read-only folders") } footer: {
                Text("For config files that a script or another tool writes. Their hosts are shown but can’t be edited until you unlock them.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "\(model.home)/.ssh")
        if panel.runModal() == .OK, let path = panel.url?.path { model.scriptFolders.append(path) }
    }
}

private struct TerminalSettingsView: View {
    let model: AppModel
    @AppStorage(SettingKey.terminalFont) private var font = ""
    @AppStorage(SettingKey.terminalFontSize) private var size = 13.0
    @AppStorage(SettingKey.terminalOptionIsMeta) private var optionIsMeta = true
    @AppStorage(SettingKey.terminalServersCopy) private var serversCopy = true
    @AppStorage(SettingKey.terminalNotifies) private var notifies = true
    @AppStorage(SettingKey.terminalServersNotify) private var serversNotify = true
    @AppStorage(SettingKey.terminalEndsSilent) private var endsSilent = true
    @ViewState private var areNotificationsOff = false

    var body: some View {
        Form {
            Picker("Connect in", selection: Binding { model.terminalApp } set: { model.terminalApp = $0 }) {
                ForEach(TerminalApp.allCases.filter(AppModel.isInstalled)) { Text($0.title).tag($0) }
            }
            QuickTerminalSettings(quick: model.quickTerminal)
            Section {
                Picker("Font", selection: $font) {
                    Text("System").tag("")
                    ForEach(TerminalSettings.families, id: \.self) { Text($0).tag($0) }
                }
                Stepper("Size: \(Int(size))", value: $size, in: TerminalSettings.sizes)
                Toggle("Use Option as the Meta key", isOn: $optionIsMeta)
                Toggle("Let servers copy to the clipboard", isOn: $serversCopy)
            } header: { Text("Terminal in Kitbag") } footer: {
                Text("tmux and editors on a server copy this way. Servers can never read the clipboard.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("End a connection when the server stops answering", isOn: $endsSilent)
            } footer: {
                Text("After about 45 seconds without an answer, instead of a terminal that is stuck. For new connections from Kitbag to hosts whose config doesn’t set ServerAliveInterval itself.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("From programs on this Mac", isOn: $notifies)
                Toggle("From programs on servers", isOn: $serversNotify)
                if areNotificationsOff, notifies || serversNotify {
                    Label("macOS doesn’t let Kitbag show notifications. Allow it under System Settings › Notifications.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            } header: { Text("Notifications from the terminal") } footer: {
                Text("Shown when a program asks for one while you look at something else. The first line is always the host’s name.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task { areNotificationsOff = await Reminders.areOff() }
        .onChange(of: [font, "\(size)", "\(optionIsMeta)"]) { model.terminals.applySettings() }
    }
}

private struct LookSettings: View {
    @AppStorage(SettingKey.appearance) private var appearance: AppAppearance = .system
    @AppStorage(SettingKey.accent) private var accent: AccentChoice = .blue
    @AppStorage(SettingKey.interfaceStyle) private var style: SurfaceStyle = .glass
    @AppStorage(SettingKey.themeTint) private var tint: ThemeTint = .window
    @AppStorage(SettingKey.pageFrame) private var showsFrame = true
    @AppStorage(SettingKey.pageFrameWidth) private var frameWidth = PageFrame.defaultWidth
    @AppStorage(SettingKey.pageCornerRadius) private var cornerRadius = PageFrame.defaultCornerRadius
    @AppStorage(SettingKey.pageFrameInFullScreen) private var inFullScreen: FullScreenFrame = .keep

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) { ForEach(AppAppearance.allCases) { Text($0.title).tag($0) } }
                Picker("Accent color", selection: $accent) { ForEach(AccentChoice.allCases) { Text($0.title).tag($0) } }
                Picker("Interface style", selection: $style) { ForEach(SurfaceStyle.allCases) { Text($0.title).tag($0) } }
                Picker("Group colors", selection: $tint) { ForEach(ThemeTint.allCases) { Text($0.title).tag($0) } }
            }
            Section {
                Toggle("Frame around the page", isOn: $showsFrame)
                Slider(value: $frameWidth, in: PageFrame.widths) { Text("Width") }.disabled(!showsFrame)
                Slider(value: $cornerRadius, in: PageFrame.cornerRadii) { Text("Corner radius") }.disabled(!showsFrame)
                Picker("In full screen", selection: $inFullScreen) { ForEach(FullScreenFrame.allCases) { Text($0.title).tag($0) } }.disabled(!showsFrame)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CommandSettings: View {
    let model: AppModel

    var body: some View {
        let commands = model.approvedCommands
        Form {
            Section {
                if commands.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(commands, id: \.self) { command in
                    HStack(alignment: .firstTextBaseline) {
                        Text(command).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("Remove") { model.disapprove(command) }
                    }
                }
            } header: { Text("Allowed commands") } footer: {
                Text("Commands from Match lines that ssh may run when Kitbag asks it for settings. ssh always runs them when you connect.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
