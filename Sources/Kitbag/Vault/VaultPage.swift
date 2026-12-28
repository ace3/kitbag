import SSHVault
import SwiftUI

/// Private keys in one encrypted file. Unlocking lends them to ssh-agent.
struct VaultPage: View {
    let model: AppModel

    var body: some View {
        let vault = model.vault
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch vault.phase {
                case .none: NewVault(vault: vault)
                case .locked: LockedVault(vault: vault)
                case .unlocked: OpenVault(model: model, vault: vault)
                }
            }
            .frame(maxWidth: 640)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.refreshCount) { await vault.refresh() }
    }
}

struct NewVault: View {
    let vault: VaultModel
    @ViewState private var password = ""
    @ViewState private var again = ""
    @ViewState private var isOpening = false

    var body: some View {
        Text("Keep your private keys and secrets in one encrypted file instead of loose files. Unlocking the vault makes the keys usable in every program that uses ssh.").foregroundStyle(.secondary)
        OptionGroup(title: "New vault") {
            PasswordRow(title: "Master password", text: $password)
            PasswordRow(title: "Again", text: $again) { create() }
            HStack {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Create Vault") { create() }.glassButton(prominent: true).disabled(!isReady || vault.isBusy)
            }
            .optionRow(isLast: true)
        }
        Label("Nobody can reset the master password. If you lose it, everything in the vault is lost.", systemImage: "exclamationmark.triangle").font(.callout)
        Button("Open a Vault From Dropbox or S3…") { isOpening = true }.buttonStyle(.link)
            .sheet(isPresented: $isOpening) { PlaceSheet(vault: vault, isOpening: true) }
    }

    private var isReady: Bool { password.count >= Vault.minimumPasswordLength && password == again }
    private var hint: String {
        if password.count < Vault.minimumPasswordLength { return "At least \(Vault.minimumPasswordLength) characters. Several unrelated words work well." }
        return password == again ? "" : "The two aren’t the same yet."
    }

    private func create() {
        guard isReady else { return }
        Task { await vault.create(password: password) }
    }
}

struct LockedVault: View {
    let vault: VaultModel
    @ViewState private var password = ""

    var body: some View {
        OptionGroup(title: "The vault is locked") {
            PasswordRow(title: "Master password", text: $password, focuses: true) { unlock() }
            if vault.leftInAgent > 0 {
                HStack {
                    Text(vault.leftInAgent == 1 ? "ssh can still use 1 key from before." : "ssh can still use \(vault.leftInAgent) keys from before.")
                    Spacer()
                    Button("Remove Now") { Task { await vault.lock() } }.buttonStyle(.link)
                }
                .optionRow(isLast: false)
            }
            HStack {
                if vault.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Unlock") { unlock() }.glassButton(prominent: true).disabled(password.isEmpty || vault.isBusy)
            }
            .optionRow(isLast: true)
        }
    }

    private func unlock() {
        let typed = password
        password = ""
        Task { await vault.unlock(password: typed) }
    }
}

private struct OpenVault: View {
    let model: AppModel
    let vault: VaultModel
    @ViewState private var isChangingPassword = false

    var body: some View {
        @Bindable var vault = vault
        let missing = vault.items.count { !$0.asksFirst && !vault.available.contains($0.fingerprint) }
        OptionGroup(title: "Unlocked") {
            if !vault.hasAgent {
                Label("ssh-agent doesn’t answer, so ssh can’t use these keys.", systemImage: "exclamationmark.triangle").frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: false)
            } else if missing > 0, !vault.isBusy {
                HStack {
                    Text(missing == 1 ? "1 key isn’t available to ssh." : "\(missing) keys aren’t available to ssh.")
                    Spacer()
                    Button("Make Available") { Task { await vault.lend(again: true) } }.buttonStyle(.link)
                }
                .optionRow(isLast: false)
            }
            HStack {
                Text("Lock by itself")
                Spacer()
                Picker("Lock by itself", selection: $vault.hours) {
                    Text("After 1 hour").tag(1)
                    Text("After 8 hours").tag(8)
                    Text("After 24 hours").tag(24)
                    Text("Only when I lock it or restart").tag(0)
                }
                .labelsHidden().fixedSize()
            }
            .optionRow(isLast: false)
            HStack {
                Text("Quitting Kitbag keeps the keys usable until then.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Change Password…") { isChangingPassword = true }.buttonStyle(.link)
                Button("Lock Now") { vault.leaveDraft { vault.leaveLogin { Task { await vault.lock() } } } }.glassButton()
            }
            .optionRow(isLast: true)
        }
        .sheet(isPresented: $isChangingPassword) { PasswordSheet(vault: vault) }
        SyncGroup(vault: vault)
        VStack(alignment: .leading, spacing: 12) {
            if vault.items.isEmpty {
                Text("The vault is empty. Add key files here or from the Keys page.").foregroundStyle(.secondary)
            }
            ForEach(vault.items) { VaultKeyCard(model: model, vault: vault, item: $0) }
        }
    }
}

private struct VaultKeyCard: View {
    let model: AppModel
    let vault: VaultModel
    let item: VaultItem
    @ViewState private var isDeleting = false

    var body: some View {
        let hosts = model.hosts(usingVaultKey: item.name), isAvailable = vault.available.contains(item.fingerprint)
        GlassGroup {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "key.fill").font(.system(size: 15)).foregroundStyle(isAvailable ? Color.green : .secondary).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.name).font(.headline)
                    Text([item.type, item.passphrase == nil ? nil : "Has a passphrase, which the vault knows", item.asksFirst ? "Used only after you approve" : isAvailable ? "Available to ssh" : "Not available to ssh"].compactMap { $0 }.joined(separator: " · "))
                    Text(item.fingerprint).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(hosts.isEmpty ? "No host uses this key." : "Used by \(hosts.map(\.alias).joined(separator: ", "))").foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("Copy Public Key") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.publicKey, forType: .string)
                        }
                        Button("Save a Copy…") { vault.export(item) }
                        Button("Delete…") { isDeleting = true }
                    }
                    .buttonStyle(.link)
                    Toggle("Ask before each use", isOn: Binding { item.asksFirst } set: { asksFirst in
                        if asksFirst { vault.prepareForSecrets { Task { await vault.setAsksFirst(item, true) } } } else { Task { await vault.setAsksFirst(item, false) } }
                    })
                    .toggleStyle(.checkbox)
                    .help("The key is never given to ssh-agent. Other programs, such as a terminal or git, can’t use it.")
                }
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .confirmationDialog("Delete “\(item.name)”?", isPresented: $isDeleting) {
            Button("Delete", role: .destructive) { Task { await vault.delete(item) } }
        } message: {
            Text((hosts.isEmpty ? "" : "\(hosts.count) \(hosts.count == 1 ? "host uses" : "hosts use") it and won’t connect any more. ") + "It is deleted from every Mac that shares this vault, and can’t be brought back unless you have a copy.")
        }
    }
}

// MARK: Sync

private struct SyncGroup: View {
    let vault: VaultModel
    @ViewState private var isChoosing = false
    @ViewState private var password = ""

    var body: some View {
        OptionGroup(title: "Sync") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let status { Text(status.text).font(.caption).foregroundStyle(status.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).textSelection(.enabled) }
                }
                Spacer()
                if vault.syncState == .syncing { ProgressView().controlSize(.small) }
                if vault.place != .off { Button("Sync Now") { Task { await vault.sync() } }.glassButton().disabled(vault.isBusy) }
                Button(vault.place == .off ? "Set Up…" : "Change…") { isChoosing = true }.glassButton().disabled(vault.isBusy)
            }
            .optionRow(isLast: !needsPassword)
            if needsPassword {
                PasswordRow(title: "Its password", text: $password) { join() }
                HStack {
                    Text("Both are combined, and that password becomes this Mac’s master password too.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Combine") { join() }.glassButton(prominent: true).disabled(password.isEmpty || vault.isBusy)
                }
                .optionRow(isLast: true)
            }
        }
        .sheet(isPresented: $isChoosing) { PlaceSheet(vault: vault, isOpening: false) }
    }

    private var needsPassword: Bool { if case .needsPassword = vault.syncState { true } else { false } }

    private var title: String {
        switch vault.place {
        case .off: "Off. The vault is only on this Mac."
        case .folder(let path): (path as NSString).abbreviatingWithTildeInPath
        case .s3(let store): "s3://\(store.bucket)/\(store.key)"
        }
    }

    private var status: (text: String, isProblem: Bool)? {
        switch vault.syncState {
        case .idle: nil
        case .syncing: ("Syncing…", false)
        case .done(let date): ("Synced at \(date.formatted(date: .omitted, time: .shortened))", false)
        case .failed(let reason): ("Not synced. \(reason)", true)
        case .needsPassword(isOther: true): ("Another vault is already there.", true)
        case .needsPassword(isOther: false): ("The password was changed on another Mac.", true)
        }
    }

    private func join() {
        let typed = password
        password = ""
        Task { await vault.sync(joiningWith: typed) }
    }
}

/// Picks a folder or an S3 bucket; when opening, also asks for the password of the vault that is there.
private struct PlaceSheet: View {
    enum Kind { case off, folder, s3 }
    let vault: VaultModel
    let isOpening: Bool
    @Environment(\.dismiss) private var dismiss
    @ViewState private var kind = Kind.folder
    @ViewState private var folder = ""
    @ViewState private var s3 = S3Store(bucket: "")
    @ViewState private var profiles: [String] = []
    @ViewState private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isOpening ? "Open a Vault" : "Sync the Vault").font(.title3.weight(.semibold))
            Text("Only the encrypted file leaves this Mac.").font(.callout).foregroundStyle(.secondary)
            GlassTabs(selection: $kind, options: (isOpening ? [] : [(.off, "Off")]) + [(.folder, "Dropbox or Folder"), (.s3, "S3 Bucket")])
            if kind == .folder {
                GlassGroup {
                    HStack {
                        Text(folder.isEmpty ? "No folder chosen" : (folder as NSString).abbreviatingWithTildeInPath).foregroundStyle(folder.isEmpty ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose Folder…", action: choose)
                    }
                    .optionRow(isLast: true)
                }
                Text("Any folder that syncs by itself works, such as Dropbox or iCloud Drive.").font(.caption).foregroundStyle(.secondary)
            }
            if kind == .s3 {
                GlassGroup {
                    VStack(spacing: 0) {
                        row("Bucket", $s3.bucket, "my-bucket")
                        row("File", $s3.key, "kitbag/vault.json")
                        HStack {
                            Text("AWS profile")
                            Spacer()
                            Picker("AWS profile", selection: $s3.profile) {
                                Text("Default").tag("")
                                ForEach(profiles, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                        }
                        .optionRow(isLast: false)
                        row("Region", $s3.region, "From the profile")
                        row("Address", $s3.endpoint, "Only for services like S3", isLast: true)
                    }
                }
                Text(S3Store.program == nil ? "This needs the aws command. Install it with: brew install awscli" : "The aws command signs in with this profile. Kitbag never sees its credentials. The profile needs GetObject, PutObject and ListBucket.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if isOpening { GlassGroup { PasswordRow(title: "Master password", text: $password, isLast: true) } }
            HStack {
                if vault.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isOpening ? "Open" : "Use This", action: use).keyboardShortcut(.defaultAction).disabled(place == nil || vault.isBusy || (isOpening && password.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            switch vault.place {
            case .off: if !isOpening { kind = .folder }
            case .folder(let path): (kind, folder) = (.folder, path)
            case .s3(let store): (kind, s3) = (.s3, store)
            }
            profiles = await S3Store.profiles()
        }
    }

    private func row(_ title: String, _ text: Binding<String>, _ example: String, isLast: Bool = false) -> some View {
        HStack {
            Text(title)
            TextField(title, text: text, prompt: Text(example)).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel(title)
        }
        .optionRow(isLast: isLast)
    }

    private var place: SyncPlace? {
        switch kind {
        case .off: return .off
        case .folder: return folder.isEmpty ? nil : .folder(folder)
        case .s3:
            var store = s3
            for part in [\S3Store.bucket, \.key, \.region, \.endpoint] { store[keyPath: part] = store[keyPath: part].trimmingCharacters(in: .whitespaces) }
            return store.bucket.isEmpty || store.key.isEmpty || S3Store.program == nil ? nil : .s3(store)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose a folder that Dropbox or another service keeps in sync"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Dropbox")
        if panel.runModal() == .OK, let path = panel.url?.path { folder = path }
    }

    private func use() {
        guard let place else { return }
        Task {
            if isOpening {
                let isOpen = await vault.open(place, password: password)
                if isOpen { dismiss() }
            } else {
                vault.setPlace(place)
                dismiss()
                await vault.sync()
            }
        }
    }
}

private struct PasswordSheet: View {
    let vault: VaultModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var old = ""
    @ViewState private var new = ""
    @ViewState private var again = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Change the Master Password").font(.title3.weight(.semibold))
            GlassGroup {
                VStack(spacing: 0) {
                    PasswordRow(title: "Current password", text: $old, focuses: true)
                    PasswordRow(title: "New password", text: $new)
                    PasswordRow(title: "Again", text: $again, isLast: true)
                }
            }
            Text("Other Macs ask for the new password at their next sync. Someone who has an old copy of the file and the old password can still open that copy.\(vault.hasOldCopy ? " SSH Editor left one on this Mac, in Library/Application Support/SSH Editor." : "")").font(.caption).foregroundStyle(.secondary)
            HStack {
                if vault.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Change") { Task { if await vault.changePassword(from: old, to: new) { dismiss() } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(old.isEmpty || new.count < Vault.minimumPasswordLength || new != again || vault.isBusy)
            }
        }
        .padding(20)
        .frame(width: 440)
        // The page's alert is behind this sheet.
        .alert(vault.notice?.title ?? "", isPresented: Binding { vault.notice != nil } set: { if !$0 { vault.notice = nil } }, presenting: vault.notice) { _ in Button("OK") {} } message: { Text($0.message) }
    }
}

private struct PasswordRow: View {
    let title: String
    @Binding var text: String
    var focuses = false
    var isLast = false
    var submit: () -> Void = {}
    @FocusState private var isFocused: Bool

    init(title: String, text: Binding<String>, focuses: Bool = false, isLast: Bool = false, submit: @escaping () -> Void = {}) {
        self.title = title
        _text = text
        self.focuses = focuses
        self.isLast = isLast
        self.submit = submit
    }

    var body: some View {
        HStack {
            Text(title)
            SecureField(title, text: $text, prompt: Text("")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().focused($isFocused).onSubmit(submit).accessibilityLabel(title)
        }
        .optionRow(isLast: isLast)
        .onAppear { if focuses { isFocused = true } }
    }
}

/// Adds and makes keys, in the page's top bar.
struct VaultButtons: View {
    let model: AppModel

    var body: some View {
        if model.vault.phase == .unlocked {
            Button("New Key…") {
                model.prompt = NamePrompt(title: "New Key", action: "Make Key", text: model.vault.freeName(for: "id_ed25519")) { name in Task { await model.vault.generate(name: name) } }
            }
            .glassButton()
            Button("Add Key Files…") {
                let panel = NSOpenPanel()
                panel.message = "Choose private keys to copy into the vault"
                panel.allowsMultipleSelection = true
                panel.showsHiddenFiles = true
                panel.directoryURL = URL(fileURLWithPath: "\(model.home)/.ssh")
                if panel.runModal() == .OK { model.addToVault(panel.urls.map(\.path)) }
            }
            .glassButton(prominent: true)
        }
    }
}

/// Asks for the passphrase of a key that is being added.
struct PassphrasePrompt: ViewModifier {
    @Bindable var model: AppModel
    @ViewState private var text = ""

    func body(content: Content) -> some View {
        content
            .alert("“\((model.lockedKeyFile ?? "" as String).split(separator: "/").last ?? "")” Has a Passphrase", isPresented: Binding { model.lockedKeyFile != nil } set: { if !$0 { model.lockedKeyFile = nil } }, presenting: model.lockedKeyFile) { path in
                SecureField("Passphrase", text: $text)
                Button("Add") {
                    let typed = text
                    text = ""
                    model.addToVault([path], passphrase: typed)
                }
                Button("Cancel", role: .cancel) { text = "" }
            } message: { _ in Text("The vault keeps the passphrase with the key, so you won’t be asked again.") }
            .alert(model.vault.notice?.title ?? "", isPresented: Binding { model.vault.notice != nil } set: { if !$0 { model.vault.notice = nil } }, presenting: model.vault.notice) { _ in Button("OK") {} } message: { Text($0.message) }
    }
}
