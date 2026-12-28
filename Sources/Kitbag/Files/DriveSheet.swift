import RemoteFiles
import SwiftUI

/// Signs in to a Google Drive or Dropbox, for the first time or again, or changes one. rclone does it, in the browser.
struct DriveSheet: View {
    let model: AppModel
    /// The one to sign in to again, or to change.
    let drive: CloudDrive?
    let isEditing: Bool
    @ViewState private var kind: CloudDrive.Kind
    @ViewState private var name: String
    @ViewState private var hasOwnID = false
    @ViewState private var clientID = ""
    @ViewState private var clientSecret = ""
    @ViewState private var problem: String?
    @ViewState private var work: Task<Void, Never>?

    init(model: AppModel, drive: CloudDrive?, isEditing: Bool = false) {
        (self.model, self.drive, self.isEditing) = (model, drive, isEditing)
        _kind = ViewState(initialValue: drive?.kind ?? .google)
        _name = ViewState(initialValue: drive?.name ?? "")
    }

    private var hasFields: Bool { drive == nil || isEditing }
    private var title: String {
        guard let drive else { return "Add a Cloud Drive" }
        return isEditing ? "Drive Settings" : "Sign In to “\(drive.name)” Again"
    }
    private var explanation: String {
        isEditing ? "The name is only for you and for rclone. A new client ID needs a new sign-in in your browser. Until that worked, the drive stays as it is."
            : "You sign in with your browser. The rclone command then has access to all files of the account, and keeps the sign-in in its own settings on this Mac."
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// One that is still free.
    private var suggestion: String {
        let taken = Set(model.files.drives.map(\.name))
        return taken.contains(kind.title) ? (2...).lazy.map { "\(kind.title) \($0)" }.first { !taken.contains($0) }! : kind.title
    }
    private var finalName: String { trimmed(name).isEmpty ? suggestion : trimmed(name) }
    private var usesOwnID: Bool { kind == .google && !trimmed(clientID).isEmpty }
    private var canSignIn: Bool {
        guard Rclone.program != nil, work == nil else { return false }
        guard hasFields else { return true }
        // A name that rclone has already may break its rules.
        guard isEditing ? !trimmed(name).isEmpty && (trimmed(name) == drive?.name || Rclone.isValidName(trimmed(name))) : Rclone.isValidName(finalName) else { return false }
        return kind == .dropbox || trimmed(clientID).isEmpty == trimmed(clientSecret).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold))
            Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if hasFields {
                if drive == nil { GlassTabs(selection: $kind, options: CloudDrive.Kind.allCases.map { ($0, $0.title) }) }
                GlassGroup {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Name")
                            TextField("Name", text: $name, prompt: Text(suggestion)).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel("Name")
                        }
                        .optionRow(isLast: kind == .dropbox)
                        if kind == .google {
                            HStack {
                                Text("Client ID")
                                TextField("Client ID", text: $clientID, prompt: Text(hasOwnID ? "The saved one" : "Recommended")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel("Client ID")
                            }
                            .optionRow(isLast: false)
                            HStack {
                                Text("Client secret")
                                SecureField("Client secret", text: $clientSecret, prompt: Text(hasOwnID ? "The saved one" : "Belongs to the ID")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel("Client secret")
                            }
                            .optionRow(isLast: true)
                        }
                    }
                }
                .disabled(work != nil)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(note)
                if hasFields, kind == .google, Rclone.program != nil { Link("How to make your own ID", destination: URL(string: "https://rclone.org/drive/#making-your-own-client-id")!).foregroundStyle(.tint) }
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if work != nil {
                    ProgressView().controlSize(.small)
                    Text(isEditing && !usesOwnID ? "Saving…" : "Finish signing in in your browser").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button(isEditing && !usesOwnID ? "Save" : "Sign In…", action: signIn).keyboardShortcut(.defaultAction).disabled(!canSignIn)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onDisappear { work?.cancel() }
        .task { if isEditing, kind == .google, let drive, let tool = model.rclone { hasOwnID = (try? await tool.hasOwnID(drive)) ?? false } }
    }

    private var note: String {
        if Rclone.program == nil { return "This needs the rclone command. Install it with: brew install rclone" }
        if isEditing {
            if kind == .dropbox { return "Files that are open or being copied have to be finished before the name can change." }
            return hasOwnID ? "This drive uses a client ID of your own. Enter another one only to replace it." : "This drive uses the client ID that rclone shares with everybody. Google often refuses its requests, and rclone says that it will be very slow from April 2027. One of your own is free."
        }
        if let drive { return drive.kind == .google ? "Google ends the sign-in after a week if the client ID belongs to a project that isn’t published." : "Dropbox ends a sign-in when you disconnect rclone in your account." }
        if kind == .dropbox { return "Drives that rclone knows already are in the menu without signing in here." }
        return usesOwnID ? "rclone keeps the ID and the secret. Kitbag doesn’t." : "Without an ID of your own, rclone uses one that it shares with everybody. It says that one will be very slow from April 2027."
    }

    private func close() {
        work?.cancel()
        model.files.driveSetup = nil
    }

    private func signIn() {
        problem = nil
        let new = drive ?? CloudDrive(name: finalName, kind: kind), id = usesOwnID ? trimmed(clientID) : "", secret = usesOwnID ? trimmed(clientSecret) : ""
        work = Task {
            defer { work = nil }
            do {
                guard let tool = model.rclone else { return }
                if let drive, isEditing {
                    if usesOwnID {
                        try await tool.use(clientID: id, clientSecret: secret, for: drive)
                        (clientID, clientSecret, hasOwnID) = ("", "", true)
                    }
                    if trimmed(name) != drive.name { try await model.files.rename(drive, to: trimmed(name), with: tool) }
                    if !id.isEmpty { await model.files.signedIn(to: CloudDrive(name: trimmed(name), kind: kind), opens: false) }
                    model.files.driveSetup = nil
                    return
                }
                if drive != nil { try await tool.signInAgain(new) } else { try await tool.add(new, clientID: id, clientSecret: secret) }
                guard !Task.isCancelled else { return }
                await model.files.signedIn(to: new, opens: drive != nil || model.page == .files)
            } catch { if !Task.isCancelled { problem = FilesModel.explain(error, .drive(new)) } }
        }
    }
}
