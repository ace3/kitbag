import AgentAccess
import SSHVault
import SwiftUI

/// Named values in the vault, by folder, with the open one's panel beside them.
struct SecretsPage: View {
    let model: AppModel
    @AppStorage(SettingKey.panelWidth) private var panelWidth = 360.0
    private static let panelWidths = 300.0...520.0

    var body: some View {
        let vault = model.vault
        if vault.phase == .unlocked {
            HStack(spacing: 0) {
                SecretList(model: model, vault: vault)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let draft = vault.draft {
                    Divider()
                    SecretPanel(model: model, vault: vault, draft: draft)
                        .id(ObjectIdentifier(draft))
                        .frame(width: panelWidth.clamped(to: Self.panelWidths))
                        .overlay(alignment: .leading) {
                            ResizeHandle(width: $panelWidth, widths: Self.panelWidths, edge: .leading).offset(x: -ResizeHandle.hitWidth / 2)
                        }
                        .transition(.move(edge: .trailing))
                }
            }
            .clipped()
            .animation(.snappy(duration: 0.22), value: vault.draft == nil)
            .sheet(isPresented: Bindable(vault).isImporting) { ImportSheet(vault: vault) }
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
}

/// Filters, adds and imports, in the page's top bar.
struct SecretButtons: View {
    @Bindable var model: AppModel

    var body: some View {
        let vault = model.vault
        if vault.phase == .unlocked {
            FilterField(text: $model.filter)
            Button("Import…") { vault.leaveDraft { vault.prepareForSecrets { vault.isImporting = true } } }.glassButton()
            Button("New Secret…") {
                vault.leaveDraft {
                    vault.prepareForSecrets {
                        let folder = vault.draft.map { ($0.path as NSString).deletingLastPathComponent } ?? ""
                        model.prompt = NamePrompt(title: "New Secret", action: "Make Secret", text: folder.isEmpty ? "" : folder + "/", example: "myapp/staging/db") { vault.newSecret(at: $0) }
                    }
                }
            }
            .glassButton(prominent: true)
        }
    }
}

private struct SecretList: View {
    let model: AppModel
    let vault: VaultModel

    private var folders: [(name: String, secrets: [Secret])] {
        let words = model.filter.lowercased().split(separator: " ")
        // Paths and field names; finding a value would show that it is there.
        let found = vault.secrets.filter { secret in
            let text = ([secret.path] + (secret.value.fields ?? []).map(\.name)).joined(separator: " ").lowercased()
            return words.allSatisfy(text.contains)
        }
        return Dictionary(grouping: found, by: \.folder).map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let folders = folders
        if vault.secrets.isEmpty {
            ContentUnavailableView("No Secrets", systemImage: SidebarPage.secrets.symbol, description: Text("Keep passwords, tokens and other values here, encrypted with your keys. Make one, or import an .env file, JSON, or what HashiCorp Vault prints."))
        } else if folders.isEmpty {
            ContentUnavailableView.search(text: model.filter)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(folders, id: \.name) { folder in
                        HStack(spacing: 6) {
                            Text(folder.name.isEmpty ? "Top level" : folder.name).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            Text("\(folder.secrets.count)").font(.callout).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                        ForEach(folder.secrets) { SecretRow(model: model, vault: vault, secret: $0) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
        }
    }
}

private struct SecretRow: View {
    let model: AppModel
    let vault: VaultModel
    let secret: Secret
    @ViewState private var isDeleting = false

    var body: some View {
        let names = (secret.value.fields ?? []).map(\.name), isSelected = vault.draft?.id == secret.id
        Button { vault.open(secret) } label: {
            HStack(spacing: 10) {
                Image(systemName: SidebarPage.secrets.symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                Text(secret.name)
                Text(names.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSelected ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(secret.path)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu { SecretActions(model: model, vault: vault, secret: secret, isDeleting: $isDeleting) }
        .modifier(DeleteQuestion(vault: vault, secret: secret, isPresented: $isDeleting))
    }
}

private struct SecretActions: View {
    let model: AppModel
    let vault: VaultModel
    let secret: Secret
    @Binding var isDeleting: Bool

    var body: some View {
        Button("Move or Rename…") {
            model.prompt = NamePrompt(title: "Move “\(secret.path)”", action: "Move", text: secret.path, example: "myapp/staging/db") { path in Task { await vault.move(secret, to: path) } }
        }
        Button("Copy as JSON") { SecretClipboard.copy(secret.value.pretty) }
        if secret.isReadableByAgents {
            Button("Stop Agents From Reading It") { Task { await vault.setReadableByAgents(secret, false) } }
        } else if AgentService.isShared(secret.path, vault.sharedFolders) {
            Button("Let Agents Read Its Values") { Task { await vault.setReadableByAgents(secret, true) } }
        }
        Divider()
        Button("Delete…", role: .destructive) { isDeleting = true }
    }
}

private struct DeleteQuestion: ViewModifier {
    let vault: VaultModel
    let secret: Secret
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("Delete “\(secret.path)”?", isPresented: $isPresented) {
            Button("Delete", role: .destructive) { Task { await vault.delete(secret) } }
        } message: {
            Text("It is deleted with all its versions, from every Mac that shares this vault. It can’t be brought back.")
        }
    }
}

// MARK: Panel

private struct SecretPanel: View {
    let model: AppModel
    let vault: VaultModel
    @Bindable var draft: SecretDraft
    @ViewState private var isDeleting = false

    var body: some View {
        let secret = vault.secrets.first { $0.id == draft.id }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.path.split(separator: "/").last.map(String.init) ?? "").font(.title3.weight(.semibold))
                        Text(secret == nil ? "New, not saved yet" : draft.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .textSelection(.enabled)
                    Spacer()
                    if let secret, AgentService.isShared(secret.path, vault.sharedFolders) {
                        Chip { Label(secret.isReadableByAgents ? "Agents can read" : "Shared", systemImage: SidebarPage.agents.symbol) }
                            .help(secret.isReadableByAgents ? "Agents can ask to be given the values of this secret." : "Agents can see its name and ask to use it.")
                    }
                    if let secret {
                        Menu { SecretActions(model: model, vault: vault, secret: secret, isDeleting: $isDeleting) } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly) }
                            .glassMenu(circle: true)
                            .help("More actions")
                            .modifier(DeleteQuestion(vault: vault, secret: secret, isPresented: $isDeleting))
                    }
                    Button("Close", systemImage: "xmark") { vault.open(nil) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Close the panel")
                }
                GlassTabs(selection: Binding { draft.tab } set: { draft.show($0) }, options: [(.fields, "Fields"), (.json, "JSON")] + (secret == nil ? [] : [(.history, "History")]))
            }
            .padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch draft.tab {
                    case .fields: FieldList(draft: draft)
                    case .json:
                        GlassGroup {
                            CodeEditor(text: $draft.text, label: "JSON")
                                .frame(height: min(max(CGFloat(draft.text.split(separator: "\n", omittingEmptySubsequences: false).count) * 15 + 36, 160), 460))
                        }
                    case .history: if let secret { VersionList(vault: vault, secret: secret) }
                    }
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

private struct FieldList: View {
    @Bindable var draft: SecretDraft

    var body: some View {
        if !draft.rows.isEmpty {
            GlassGroup {
                VStack(spacing: 0) {
                    ForEach($draft.rows) { $row in
                        FieldRow(row: $row) { draft.rows.removeAll { $0.id == row.id } }
                            .optionRow(isLast: row.id == draft.rows.last?.id)
                    }
                }
            }
        }
        Button("Add Field", systemImage: "plus") { draft.addRow() }.buttonStyle(.link).font(.callout)
    }
}

private struct FieldRow: View {
    @Binding var row: SecretDraft.Row
    let remove: () -> Void

    /// `nil` for a number, a list or an object, which the JSON tab edits without turning it into text.
    private var text: Binding<String>? {
        guard case .string = row.value else { return nil }
        return Binding { if case .string(let text) = row.value { text } else { "" } } set: { row.value = .string($0) }
    }

    private var plain: String { if case .string(let text) = row.value { text } else { row.value.compact } }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                TextField("Field name", text: $row.name, prompt: Text("Name")).textFieldStyle(.plain).labelsHidden().fontWeight(.medium).autocorrectionDisabled().accessibilityLabel("Field name")
                Group {
                    Button(row.isShown ? "Hide \(row.name)" : "Show \(row.name)", systemImage: row.isShown ? "eye.slash" : "eye") { row.isShown.toggle() }
                        .help(row.isShown ? "Hide the value" : "Show and edit the value")
                    Button("Copy \(row.name)", systemImage: "doc.on.doc") { SecretClipboard.copy(plain) }
                        .help("Copy the value. The clipboard is cleared after a minute.")
                    Button("Remove \(row.name)", systemImage: "minus.circle", action: remove)
                        .help("Remove the field")
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            if !row.isShown {
                Text("••••••••").foregroundStyle(.secondary).accessibilityLabel("Hidden value")
            } else if let text {
                TextField("Value of \(row.name)", text: text, prompt: Text("Value"), axis: .vertical).textFieldStyle(.plain).labelsHidden().font(.callout.monospaced()).lineLimit(1...8).autocorrectionDisabled().accessibilityLabel("Value of \(row.name)")
            } else {
                Text(row.value.pretty).font(.callout.monospaced()).textSelection(.enabled)
                Text("Edit this one on the JSON tab.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct VersionList: View {
    let vault: VaultModel
    let secret: Secret
    @ViewState private var shown: UUID?

    var body: some View {
        let versions = secret.history
        Text("The latest \(Secret.keptVersions) versions are kept.").font(.callout).foregroundStyle(.secondary)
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
                            if !isCurrent { Button("Restore") { vault.leaveDraft { Task { await vault.restore(version, of: secret) } } }.buttonStyle(.link).disabled(vault.isBusy) }
                        }
                        if shown == version.id {
                            Text(version.value.pretty).font(.callout.monospaced()).textSelection(.enabled)
                        } else {
                            Text((version.value.fields ?? []).map(\.name).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .optionRow(isLast: version.id == versions.last?.id)
                }
            }
        }
    }
}

// MARK: Import

private struct ImportSheet: View {
    let vault: VaultModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var path = ""
    @ViewState private var text = ""

    var body: some View {
        let result = Result { try SecretImport(text) }
        VStack(alignment: .leading, spacing: 16) {
            Text("Import a Secret").font(.title3.weight(.semibold))
            GlassGroup {
                HStack {
                    Text("Path")
                    TextField("Path", text: $path, prompt: Text("myapp/staging/db")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().autocorrectionDisabled().accessibilityLabel("Path")
                }
                .optionRow(isLast: true)
            }
            GlassGroup { CodeEditor(text: $text, label: "Text to import").frame(height: 190) }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    switch result {
                    case .success(let found):
                        Text(Self.summary(found))
                        if let known { Text("“\(known.path)” is already in the vault. This becomes its new version, and the old one stays in its history.") }
                    case .failure(let error):
                        Text(text.isEmpty ? "Paste an .env file, JSON, or what “vault kv get -format=json” prints." : Self.explain(error)).foregroundStyle(text.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    }
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Choose File…", action: choose)
            }
            HStack {
                if vault.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    guard let value = try? result.get().value else { return }
                    Task { if await vault.importSecret(value, at: path) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((try? result.get()) == nil || path.isEmpty || vault.isBusy)
            }
        }
        .padding(20)
        .frame(width: 520)
        // The page's alert is behind this sheet.
        .alert(vault.notice?.title ?? "", isPresented: Binding { vault.notice != nil } set: { if !$0 { vault.notice = nil } }, presenting: vault.notice) { _ in Button("OK") {} } message: { Text($0.message) }
    }

    private var known: Secret? { vault.secrets.first { $0.path == path } }

    private static func summary(_ found: SecretImport) -> String {
        let names = (found.value.fields ?? []).map(\.name)
        let source = switch found.source {
        case .env: ".env file"
        case .json: "JSON"
        case .hashiCorp: "From HashiCorp Vault"
        }
        return "\(source), \(names.count) \(names.count == 1 ? "field" : "fields"): \(names.prefix(8).joined(separator: ", "))\(names.count > 8 ? "…" : "")"
    }

    private static func explain(_ error: Error) -> String {
        switch error {
        case ImportError.empty: "There are no fields in it."
        case ImportError.json(let problem): "Line \(problem.line): \(problem.reason)"
        case ImportError.notAnObject: "The JSON has to start with { and have named fields."
        case ImportError.deletedInVault: "This version was deleted in HashiCorp Vault, so it has no fields."
        case ImportError.line(let line): "Line \(line) isn’t NAME=value."
        case ImportError.openQuote(let line): "The quote that opens on line \(line) is never closed."
        default: error.localizedDescription
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = "Choose an .env or JSON file"
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= Secret.maximumSize else { throw VaultError.tooLarge }
            text = try String(contentsOf: url, encoding: .utf8)
        } catch { vault.notice = Notice(title: "Can’t Read the File", message: vault.explain(error)) }
    }
}

// MARK: Questions

/// Asked over any page, because leaving a secret can start anywhere.
struct SecretQuestions: ViewModifier {
    @Bindable var vault: VaultModel

    func body(content: Content) -> some View {
        content
            .alert("Discard Your Changes to “\(vault.draft?.path ?? "")”?", isPresented: Binding { vault.afterDiscarding != nil } set: { if !$0 { vault.afterDiscarding = nil } }) {
                Button("Discard", role: .destructive) { vault.go(\.afterDiscarding) { vault.draft?.revert() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("They haven’t been saved to the vault.") }
            .alert("Update the Vault for Secrets?", isPresented: Binding { vault.afterUpgrading != nil } set: { if !$0 { vault.afterUpgrading = nil } }) {
                Button("Continue") { vault.go(\.afterUpgrading) {} }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Saving your first secret changes the vault’s file. SSH Editor 1.1 and older can’t open or sync it after that, so update your other Macs too. A copy of the file as it is now stays on this Mac.") }
    }
}

extension VaultModel {
    /// After this alert has closed, because the action may open another one.
    func go(_ action: ReferenceWritableKeyPath<VaultModel, (() -> Void)?>, first: () -> Void) {
        let next = self[keyPath: action]
        first()
        self[keyPath: action] = nil
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            next?()
        }
    }
}
