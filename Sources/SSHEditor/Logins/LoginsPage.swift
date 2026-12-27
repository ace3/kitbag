import SSHVault
import SwiftUI

/// Logins for websites and apps, kept in the vault.
struct LoginsPage: View {
    let model: AppModel
    @AppStorage(SettingKey.panelWidth) private var panelWidth = 400.0
    private static let panelWidths = 340.0...640.0

    var body: some View {
        let vault = model.vault
        Group {
            if vault.phase == .unlocked {
                HStack(spacing: 0) {
                    LoginList(model: model, vault: vault).frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let draft = vault.loginDraft {
                        Divider()
                        LoginPanel(vault: vault, draft: draft)
                            .id(ObjectIdentifier(draft))
                            .frame(width: panelWidth.clamped(to: Self.panelWidths))
                            .overlay(alignment: .leading) {
                                ResizeHandle(width: $panelWidth, widths: Self.panelWidths, edge: .leading).offset(x: -ResizeHandle.hitWidth / 2)
                            }
                            .transition(.move(edge: .trailing))
                    }
                }
                .clipped()
                .animation(.snappy(duration: 0.22), value: vault.loginDraft == nil)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if vault.phase == .none { NewVault(vault: vault) } else { LockedVault(vault: vault) }
                    }
                    .frame(maxWidth: 640)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .sheet(isPresented: Bindable(model).isSettingUpChrome) { ChromeSheet(browser: model.browser) }
    }
}

/// Filters, adds and imports, in the page's top bar.
struct LoginButtons: View {
    @Bindable var model: AppModel

    var body: some View {
        let vault = model.vault
        if vault.phase == .unlocked { FilterField(text: $model.filter) }
        Button("Fill in Chrome…") { model.isSettingUpChrome = true }.glassButton()
        if vault.phase == .unlocked {
            Button("Import…") { vault.leaveLogin { vault.prepareForLogins { importFile(vault) } } }.glassButton()
            Button("New Login…") { vault.leaveLogin { vault.prepareForLogins { vault.loginDraft = LoginDraft(new: .init()) } } }.glassButton(prominent: true)
        }
    }

    private func importFile(_ vault: VaultModel) {
        let panel = NSOpenPanel()
        panel.message = "Choose the CSV file that 1Password, LastPass or Chrome exported. Delete it afterwards, because it is readable."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await vault.importLogins(url) }
    }
}

private struct LoginList: View {
    let model: AppModel
    let vault: VaultModel

    var body: some View {
        let words = model.filter.lowercased().split(separator: " ")
        // Never passwords; finding one would show that it is there.
        let found = vault.logins.filter { login in
            let text = ([login.content.title, login.content.username] + login.content.websites).joined(separator: " ").lowercased()
            return words.allSatisfy(text.contains)
        }
        if vault.logins.isEmpty {
            ContentUnavailableView("No Logins", systemImage: SidebarPage.logins.symbol, description: Text("Keep usernames, passwords and one-time codes here, encrypted with your keys. Make one, or import a CSV file from another password manager."))
        } else if found.isEmpty {
            ContentUnavailableView.search(text: model.filter)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) { ForEach(found) { LoginRow(vault: vault, login: $0) } }.padding(10)
            }
        }
    }
}

private struct LoginRow: View {
    let vault: VaultModel
    let login: Login
    @ViewState private var isDeleting = false

    var body: some View {
        let content = login.content, isSelected = vault.loginDraft?.id == login.id
        Button { vault.openLogin(login) } label: {
            HStack(spacing: 10) {
                Image(systemName: SidebarPage.logins.symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(content.title)
                    Text(content.username.isEmpty ? "No username" : content.username).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if login.isShared { Image(systemName: SidebarPage.agents.symbol).foregroundStyle(.secondary).help("Agents can ask to use it.").accessibilityLabel("Shared with agents") }
                Text(content.websites.first.flatMap { Website($0)?.host } ?? "").font(.callout).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSelected ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(content.title), \(content.username)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu { LoginActions(vault: vault, login: login, isDeleting: $isDeleting) }
        .modifier(DeleteQuestion(vault: vault, login: login, isPresented: $isDeleting))
    }
}

private struct LoginActions: View {
    let vault: VaultModel
    let login: Login
    @Binding var isDeleting: Bool

    var body: some View {
        let content = login.content
        if !content.username.isEmpty { Button("Copy Username") { SecretClipboard.copy(content.username) } }
        if !content.password.isEmpty { Button("Copy Password") { SecretClipboard.copy(content.password) } }
        if let code = content.code { Button("Copy One-Time Code") { SecretClipboard.copy(code.code()) } }
        Divider()
        Button(login.isShared ? "Stop Sharing With Agents" : "Share With Agents") { Task { await vault.setLogin(login, shared: !login.isShared) } }
        if login.isShared { Button(login.isReadableByAgents ? "Stop Agents From Reading It" : "Let Agents Read Its Values") { Task { await vault.setLogin(login, readable: !login.isReadableByAgents) } } }
        Divider()
        Button("Delete…", role: .destructive) { isDeleting = true }
    }
}

private struct DeleteQuestion: ViewModifier {
    let vault: VaultModel
    let login: Login
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("Delete “\(login.content.title)”?", isPresented: $isPresented) {
            Button("Delete", role: .destructive) { Task { await vault.delete(login) } }
        } message: { Text("It is deleted with its older versions, from every Mac that shares this vault. It can’t be brought back.") }
    }
}

// MARK: Panel

private struct LoginPanel: View {
    let vault: VaultModel
    @Bindable var draft: LoginDraft
    @ViewState private var isDeleting = false

    var body: some View {
        let login = vault.logins.first { $0.id == draft.id }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.title.isEmpty ? "New Login" : draft.title).font(.title3.weight(.semibold)).lineLimit(1)
                        if login == nil { Text("Not saved yet").font(.caption).foregroundStyle(.secondary) }
                        if let login, login.isShared {
                            Text("Agents use it as \(login.agentName)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if let login {
                        Menu { LoginActions(vault: vault, login: login, isDeleting: $isDeleting) } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly) }
                            .glassMenu(circle: true)
                            .help("More actions")
                            .modifier(DeleteQuestion(vault: vault, login: login, isPresented: $isDeleting))
                    }
                    Button("Close", systemImage: "xmark") { vault.openLogin(nil) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Close the panel")
                }
                if login != nil { GlassTabs(selection: $draft.showsHistory, options: [(false, "Login"), (true, "History")]) }
            }
            .padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if draft.showsHistory, let login { History(vault: vault, login: login) } else { Fields(draft: draft) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if draft.isChanged {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if let problem = draft.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                    HStack {
                        Text("Unsaved changes").foregroundStyle(.secondary)
                        Spacer()
                        Button("Revert") { draft.revert() }.glassButton()
                        Button("Save") { Task { await vault.save(draft) } }.glassButton(prominent: true).disabled(!draft.canSave || vault.isBusy)
                    }
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }
}

private struct Fields: View {
    @Bindable var draft: LoginDraft
    @ViewState private var isMaking = false

    var body: some View {
        OptionGroup(title: "Login") {
            row("Title") { field("Title", "GitHub", $draft.title) }
            row("Username") {
                field("Username", "Name or email", $draft.username)
                CopyButton(name: "username", text: draft.username)
            }
            row("Password", isLast: true) {
                if draft.isPasswordShown { field("Password", "Password", $draft.password).font(.callout.monospaced()) } else {
                    SecureField("Password", text: $draft.password, prompt: Text("Password")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel("Password")
                }
                ShowButton(name: "password", isShown: $draft.isPasswordShown)
                CopyButton(name: "password", text: draft.password)
                Button("Make a password", systemImage: "dice") { isMaking = true }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Make a password")
                    .popover(isPresented: $isMaking, arrowEdge: .bottom) {
                        MakerView { password in
                            draft.password = password
                            draft.isPasswordShown = true
                            isMaking = false
                        }
                    }
            }
        }
        OptionGroup(title: "One-time code") {
            if let code = OneTimeCode(draft.codeKey) {
                CodeRow(code: code).optionRow(isLast: false)
            }
            row("Key", isLast: true) {
                SecureField("Key for one-time codes", text: $draft.codeKey, prompt: Text("Paste the key from the site")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel("Key for one-time codes")
                CopyButton(name: "key for one-time codes", text: draft.codeKey)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            OptionGroup(title: "Websites") {
                ForEach($draft.websites) { $website in
                    HStack(spacing: 10) {
                        TextField("Website", text: $website.text, prompt: Text("github.com")).textFieldStyle(.plain).labelsHidden().autocorrectionDisabled().accessibilityLabel("Website")
                        RemoveButton(name: "website") { draft.websites.removeAll { $0.id == website.id } }
                    }
                    .optionRow(isLast: website.id == draft.websites.last?.id)
                }
            }
            Button("Add Website", systemImage: "plus") { draft.websites.append(.init(text: "")) }.buttonStyle(.link).font(.callout)
        }
        VStack(alignment: .leading, spacing: 6) {
            if !draft.rows.isEmpty {
                OptionGroup(title: "Other fields") {
                    ForEach($draft.rows) { $row in CustomField(row: $row) { draft.rows.removeAll { $0.id == row.id } }.optionRow(isLast: row.id == draft.rows.last?.id) }
                }
            }
            Button("Add Field", systemImage: "plus") { draft.rows.append(.init(field: .init(name: "", value: "", isHidden: true), isShown: true)) }.buttonStyle(.link).font(.callout)
        }
        OptionGroup(title: "Notes") {
            TextField("Notes", text: $draft.notes, prompt: Text("Notes"), axis: .vertical).textFieldStyle(.plain).labelsHidden().lineLimit(2...12).accessibilityLabel("Notes").optionRow(isLast: true)
        }
    }

    private func row(_ title: String, isLast: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(title).fixedSize()
            content()
        }
        .optionRow(isLast: isLast)
    }

    private func field(_ name: String, _ example: String, _ text: Binding<String>) -> some View {
        TextField(name, text: text, prompt: Text(example)).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().autocorrectionDisabled().accessibilityLabel(name)
    }
}

private struct CustomField: View {
    @Binding var row: LoginDraft.Row
    let remove: () -> Void

    var body: some View {
        let name = row.field.name
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                TextField("Field name", text: $row.field.name, prompt: Text("Name")).textFieldStyle(.plain).labelsHidden().fontWeight(.medium).autocorrectionDisabled().accessibilityLabel("Field name")
                Button(row.field.isHidden ? "Always show \(name)" : "Hide \(name) at first", systemImage: row.field.isHidden ? "lock" : "lock.open") { row.field.isHidden.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help(row.field.isHidden ? "Hidden until you show it" : "Always shown")
                if row.field.isHidden { ShowButton(name: name, isShown: $row.isShown) }
                CopyButton(name: name, text: row.field.value)
                RemoveButton(name: name, action: remove)
            }
            if row.field.isHidden, !row.isShown {
                Text("••••••••").foregroundStyle(.secondary).accessibilityLabel("Hidden value")
            } else {
                TextField("Value of \(name)", text: $row.field.value, prompt: Text("Value"), axis: .vertical).textFieldStyle(.plain).labelsHidden().font(.callout.monospaced()).lineLimit(1...8).autocorrectionDisabled().accessibilityLabel("Value of \(name)")
            }
        }
    }
}

private struct CodeRow: View {
    let code: OneTimeCode

    var body: some View {
        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { context in
            let text = code.code(at: context.date), left = code.secondsLeft(at: context.date), half = text.count / 2
            HStack(spacing: 10) {
                Text("\(text.prefix(half)) \(text.dropFirst(half))").font(.title3.monospacedDigit().weight(.medium)).accessibilityLabel("One-time code \(text)")
                Spacer()
                Text("\(left) s").font(.callout.monospacedDigit()).foregroundStyle(left <= 5 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).accessibilityLabel("\(left) seconds left")
                CopyButton(name: "one-time code", text: text)
            }
        }
    }
}

private struct MakerView: View {
    let use: (String) -> Void
    @ViewState private var maker = PasswordMaker()
    @ViewState private var password = PasswordMaker().make()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(password).font(.body.monospaced()).textSelection(.enabled).lineLimit(3).frame(width: 280, height: 56, alignment: .topLeading)
            Slider(value: Binding { Double(maker.length) } set: { maker.length = Int($0) }, in: Double(PasswordMaker.lengths.lowerBound)...Double(PasswordMaker.lengths.upperBound)) { Text("\(maker.length) characters").monospacedDigit() }
            Toggle("Symbols", isOn: $maker.hasSymbols)
            HStack {
                Button("Another") { password = maker.make() }.glassButton()
                Spacer()
                Button("Use Password") { use(password) }.glassButton(prominent: true)
            }
        }
        .padding(16)
        .onChange(of: maker) { password = maker.make() }
    }
}

private struct ShowButton: View {
    let name: String
    @Binding var isShown: Bool

    var body: some View {
        Button(isShown ? "Hide \(name)" : "Show \(name)", systemImage: isShown ? "eye.slash" : "eye") { isShown.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help(isShown ? "Hide" : "Show")
    }
}

private struct CopyButton: View {
    let name: String
    let text: String

    var body: some View {
        Button("Copy \(name)", systemImage: "doc.on.doc") { SecretClipboard.copy(text) }
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).disabled(text.isEmpty)
            .help("Copy. The clipboard is cleared after a minute.")
    }
}

private struct RemoveButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button("Remove \(name)", systemImage: "minus.circle", action: action).labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove")
    }
}

private struct History: View {
    let vault: VaultModel
    let login: Login
    @ViewState private var shown: UUID?

    var body: some View {
        let versions = login.history
        Text("The latest \(Login.keptVersions) versions are kept.").font(.callout).foregroundStyle(.secondary)
        GlassGroup {
            VStack(spacing: 0) {
                ForEach(versions) { version in
                    let isCurrent = version.id == versions.first?.id
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(version.date.formatted(date: .abbreviated, time: .shortened))
                            if isCurrent { Text("Current").foregroundStyle(.secondary) }
                            Spacer()
                            Button(shown == version.id ? "Hide" : "Show") { shown = shown == version.id ? nil : version.id }.buttonStyle(.link)
                            if !isCurrent { Button("Restore") { vault.leaveLogin { Task { await vault.restore(version, of: login) } } }.buttonStyle(.link).disabled(vault.isBusy) }
                        }
                        Text(version.content.username).font(.caption).foregroundStyle(.secondary)
                        if shown == version.id { Text(version.content.password).font(.callout.monospaced()).textSelection(.enabled) }
                    }
                    .optionRow(isLast: version.id == versions.last?.id)
                }
            }
        }
    }
}

// MARK: Chrome

private struct ChromeSheet: View {
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Fill Logins in Chrome").font(.title3.weight(.semibold))
            Text("SSH Editor’s extension works only when you click it or press ⇧⌘U. It puts nothing into web pages by itself, so it gets along with 1Password, LastPass and others.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GlassGroup {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fill logins in Chrome")
                        if let problem = browser.problem { Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) } else {
                            Text(browser.isOn ? "On. SSH Editor stays in the menu bar when you close its window." : "Off. Chrome can’t reach SSH Editor.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("Fill logins in Chrome", isOn: Binding { browser.isOn } set: { browser.isOn = $0 }).toggleStyle(.switch).labelsHidden()
                }
                .optionRow(isLast: true)
            }
            if browser.isOn, browser.problem == nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Add the extension once").font(.callout.weight(.semibold))
                    Text("1. In Chrome, open chrome://extensions and turn on Developer mode at the top right.")
                    Text("2. Drag the folder “Chrome Extension” from the Finder onto that page.")
                    Text("3. Click the puzzle piece in Chrome’s toolbar and pin SSH Editor.")
                    HStack {
                        Button("Show Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([browser.extensionFolder]) }.glassButton()
                        Button("Copy chrome://extensions") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("chrome://extensions", forType: .string)
                        }
                        .glassButton()
                    }
                }
                .font(.callout)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

/// Asked over the whole window, because leaving can start outside of this page.
struct LoginQuestions: ViewModifier {
    @Bindable var vault: VaultModel

    func body(content: Content) -> some View {
        content
            .alert("Discard Your Changes to “\(vault.loginDraft.map { $0.title.isEmpty ? "New Login" : $0.title } ?? "")”?", isPresented: Binding { vault.afterDiscardingLogin != nil } set: { if !$0 { vault.afterDiscardingLogin = nil } }) {
                Button("Discard", role: .destructive) { vault.go(\.afterDiscardingLogin) { vault.loginDraft?.revert() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("They haven’t been saved to the vault.") }
            .alert("Update the Vault for Passwords?", isPresented: Binding { vault.afterUpgradingForLogins != nil } set: { if !$0 { vault.afterUpgradingForLogins = nil } }) {
                Button("Continue") { vault.go(\.afterUpgradingForLogins) {} }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Saving your first login changes the vault’s file. SSH Editor 1.5 and older can’t open or sync it after that, so update your other Macs too. A copy of the file as it is now stays on this Mac.") }
    }
}
