import RemoteFiles
import SSHVault
import SwiftUI

/// Sets up a bucket for the Files page, or changes one.
struct BucketSheet: View {
    enum SignIn { case profile, key }
    let model: AppModel
    @ViewState private var bucket: Bucket
    private let isNew: Bool
    @ViewState private var signIn: SignIn
    @ViewState private var profiles: [String] = []
    @ViewState private var keyID = ""
    @ViewState private var secret = ""
    @ViewState private var problem: String?
    /// Everything that decides whether signing in works.
    private struct Attempt: Equatable { let bucket: Bucket, keyID: String, secret: String }
    /// The settings that didn't work, which the user may want anyway.
    @ViewState private var failed: Attempt?
    /// Those that did.
    @ViewState private var worked: Attempt?
    @ViewState private var work: Task<Void, Never>?
    @ViewState private var isAskingToUpgrade = false

    init(model: AppModel, bucket: Bucket) {
        self.model = model
        _bucket = ViewState(initialValue: bucket)
        _signIn = ViewState(initialValue: bucket.secret == nil ? .profile : .key)
        isNew = !model.files.buckets.contains { $0.id == bucket.id }
    }

    private var hasSavedKey: Bool { bucket.secret != nil }
    private var hasNewKey: Bool { !keyID.isEmpty && !secret.isEmpty }
    private var usesSavedKey: Bool { hasSavedKey && keyID.isEmpty && secret.isEmpty }
    private var canSave: Bool {
        guard S3Store.program != nil, work == nil, !cleaned.name.isEmpty else { return false }
        if signIn == .profile { return true }
        return model.vault.phase == .unlocked && (hasNewKey || usesSavedKey)
    }
    /// A key that was only typed needs no vault yet.
    private var canTest: Bool {
        guard S3Store.program != nil, work == nil else { return false }
        return signIn == .profile || hasNewKey || (usesSavedKey && model.vault.phase == .unlocked)
    }
    private var attempt: Attempt { Attempt(bucket: cleaned, keyID: keyID, secret: secret) }
    private var keys: S3Keys? { signIn == .key && hasNewKey ? S3Keys(id: keyID.trimmingCharacters(in: .whitespacesAndNewlines), secret: secret.trimmingCharacters(in: .whitespacesAndNewlines)) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add an S3 Bucket" : "Bucket Settings").font(.title3.weight(.semibold))
            Text("Amazon S3, or a service that works like it, such as Cloudflare R2, Backblaze B2 or MinIO.").font(.callout).foregroundStyle(.secondary)
            GlassTabs(selection: $signIn, options: [(.profile, "AWS Profile"), (.key, "Access Key")])
            GlassGroup {
                VStack(spacing: 0) {
                    row("Name", $bucket.name, bucket.account.bucket.isEmpty ? "Website files" : bucket.account.bucket)
                    row("Bucket", $bucket.account.bucket, "All buckets")
                    if signIn == .profile {
                        HStack {
                            Text("AWS profile")
                            Spacer()
                            Picker("AWS profile", selection: $bucket.account.profile) {
                                Text("Default").tag("")
                                ForEach(profiles, id: \.self) { Text($0).tag($0) }
                                if !bucket.account.profile.isEmpty, !profiles.contains(bucket.account.profile) { Text(bucket.account.profile).tag(bucket.account.profile) }
                            }
                            .labelsHidden().fixedSize()
                        }
                        .optionRow(isLast: false)
                    } else {
                        row("Access key ID", $keyID, hasSavedKey ? "The saved one" : "Required")
                        HStack {
                            Text("Secret access key")
                            SecureField("Secret access key", text: $secret, prompt: Text(hasSavedKey ? "The saved one" : "Required")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel("Secret access key")
                        }
                        .optionRow(isLast: false)
                    }
                    row("Region", $bucket.account.region, signIn == .profile ? "From the profile" : "us-east-1")
                    row("Address", $bucket.account.endpoint, "Only for services like S3", isLast: true)
                }
            }
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if work == nil, worked == attempt {
                Label { Text(cleaned.account.bucket.isEmpty ? "It works. Kitbag can list the buckets." : "It works. Kitbag can list the files in “\(cleaned.account.bucket)”.") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }.font(.callout)
            }
            HStack {
                Button("Test", action: test).disabled(!canTest).help("Signs in and looks, without changing or saving anything")
                if work != nil {
                    ProgressView().controlSize(.small)
                    Text("Trying it").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button(failed == attempt ? (isNew ? "Add Anyway" : "Save Anyway") : (isNew ? "Add" : "Save"), action: save).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 500)
        .task { profiles = await S3Store.profiles() }
        .alert("Update the Vault for Secrets?", isPresented: $isAskingToUpgrade) {
            Button("Continue", action: tryAndKeep)
            Button("Cancel", role: .cancel) {}
        } message: { Text("The access key becomes the vault’s first secret, which changes the vault’s file. SSH Editor 1.1 and older can’t open or sync it after that. A copy of the file as it is now stays on this Mac.") }
    }

    private var note: String {
        if S3Store.program == nil { return "This needs the aws command. Install it with: brew install awscli" }
        if signIn == .profile { return "The aws command signs in with this profile. Kitbag never sees its credentials." }
        return switch model.vault.phase {
        case .none: "Access keys are kept in the vault. Make one on the Vault page first."
        case .locked: "Access keys are kept in the vault. Unlock it on the Vault page first."
        case .unlocked: "The key is kept in the vault, as a secret under s3/. The aws command gets it only while it runs."
        }
    }

    private func row(_ title: String, _ text: Binding<String>, _ example: String, isLast: Bool = false) -> some View {
        HStack {
            Text(title)
            TextField(title, text: text, prompt: Text(example)).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().accessibilityLabel(title)
        }
        .optionRow(isLast: isLast)
    }

    private var cleaned: Bucket {
        var result = bucket
        func trim(_ text: inout String) { text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        trim(&result.name); trim(&result.account.bucket); trim(&result.account.region); trim(&result.account.endpoint)
        if result.name.isEmpty { result.name = result.account.bucket }
        while result.account.endpoint.hasSuffix("/") { result.account.endpoint.removeLast() }
        if signIn == .profile { result.secret = nil } else { result.account.profile = "" }
        return result
    }

    private func close() {
        work?.cancel()
        model.files.bucketDraft = nil
    }

    private func test() {
        problem = nil
        work = Task {
            defer { work = nil }
            _ = await check()
        }
    }

    /// Only looks. Keeps the answer for these settings.
    private func check() async -> Bool {
        let tried = attempt
        (failed, worked) = (nil, nil)
        do { try await model.openBucket(tried.bucket, keys: keys).check() } catch {
            if !Task.isCancelled { (problem, failed) = (FilesModel.explain(error, .bucket(tried.bucket)), tried) }
            return false
        }
        if !Task.isCancelled { worked = tried }
        return true
    }

    private func save() {
        if signIn == .key, hasNewKey, !model.vault.holdsSecrets { isAskingToUpgrade = true } else { tryAndKeep() }
    }

    private func tryAndKeep() {
        var new = cleaned
        let keys = keys, skipsCheck = [failed, worked].contains(attempt)
        problem = nil
        work = Task {
            defer { work = nil }
            if !skipsCheck { guard await check() else { return } }
            guard !Task.isCancelled else { return }
            if let keys {
                guard let id = await model.vault.saveKeys(keys, for: new.name, in: new.secret) else { return problem = "The access key couldn’t be saved in the vault." }
                new.secret = id
            }
            model.files.save(new, opens: model.page == .files)
            model.files.bucketDraft = nil
        }
    }
}
