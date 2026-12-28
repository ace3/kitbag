import RemoteFiles
import SwiftUI

/// The cloud drives and buckets that Files can open. Servers are on the Hosts page.
struct ConnectionsPage: View {
    let model: AppModel
    @Bindable var files: FilesModel
    /// Google drives by name. Missing until rclone has answered.
    @ViewState private var ownIDs: [String: Bool] = [:]
    @ViewState private var deleting: FileSpot?
    /// What rclone is changing now.
    @ViewState private var changing: FileSpot?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                section("Google Drive and Dropbox", empty: driveNote, add: "Add Google Drive or Dropbox…", files.drives.map(FileSpot.drive)) { files.driveSetup = .init() }
                section("S3 Buckets", empty: "Amazon S3 and services that work like it.", add: "Add an S3 Bucket…", files.buckets.map(FileSpot.bucket)) { files.bucketDraft = Bucket() }
                Text("Servers are on the Hosts page.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task { await files.loadDrives() }
        .task(id: "\(files.drives.map(\.name)) \(files.driveChanges)", findIDs)
        .modifier(ConnectionSheets(model: model, files: files))
        .confirmationDialog("Delete “\(deleting?.title ?? "")” from Kitbag?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { spot in
            Button("Delete", role: .destructive) { delete(spot) }
        } message: { spot in
            Text(spot.drive != nil ? "The files in the drive stay. The sign-in is removed from rclone’s settings, so other programs that use rclone lose the drive too." : "The bucket and its files stay, and so does its key in the vault.")
        }
    }

    private var driveNote: String { Rclone.program == nil ? "These need the rclone command. Install it with: brew install rclone" : files.driveProblem ?? (files.knowsDrives ? "No drives yet. Those that rclone knows show up here." : "Looking…") }

    private func section(_ title: String, empty: String, add: String, _ spots: [FileSpot], action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(add, action: action).glassButton()
            }
            GlassGroup {
                VStack(spacing: 0) {
                    if spots.isEmpty { Text(empty).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: true) }
                    ForEach(spots, id: \.self) { row($0).optionRow(isLast: $0 == spots.last) }
                }
            }
        }
    }

    private func row(_ spot: FileSpot) -> some View {
        HStack(spacing: 12) {
            Image(systemName: spot.symbol).foregroundStyle(.tint).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(spot.title).lineLimit(1).truncationMode(.middle)
                Text(detail(spot)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            if changing == spot { ProgressView().controlSize(.small).accessibilityLabel("Changing \(spot.title)") }
            Button("Open") { model.openFiles(spot) }.glassButton().accessibilityLabel("Open \(spot.title)")
            Button("Edit…") { edit(spot) }.glassButton().accessibilityLabel("Edit \(spot.title)")
            Menu {
                Button("Rename…") { model.prompt = NamePrompt(title: "Rename “\(spot.title)”", action: "Rename", text: spot.title) { rename(spot, to: $0) } }
                if let drive = spot.drive { Button("Sign In Again…") { files.driveSetup = .init(drive: drive) } }
                Divider()
                Button("Delete…", role: .destructive) { deleting = spot }
            } label: { Label("More for \(spot.title)", systemImage: "ellipsis").labelStyle(.iconOnly) }
                .glassMenu(circle: true)
        }
        .disabled(changing == spot)
    }

    private func change(_ spot: FileSpot, or problem: String, _ body: @escaping () async throws -> Void) {
        changing = spot
        Task {
            do { try await body() } catch { model.notice = Notice(title: problem, message: FilesModel.explain(error, spot)) }
            changing = nil
        }
    }

    private func detail(_ spot: FileSpot) -> String {
        if let drive = spot.drive {
            return switch ownIDs[drive.name] {
            case true? where drive.kind == .google: "Google Drive with your own client ID"
            case false? where drive.kind == .google: "Google Drive with rclone’s shared client ID, which Google often refuses. Add your own with Edit."
            default: drive.kind.title
            }
        }
        guard let bucket = spot.bucket else { return "" }
        let account = bucket.account
        return [account.bucket.isEmpty ? "All buckets" : account.bucket, account.endpoint.isEmpty ? "Amazon S3" : URL(string: account.endpoint)?.host() ?? account.endpoint,
                bucket.secret != nil ? "Key in the vault" : account.profile.isEmpty ? "Default AWS profile" : "AWS profile \(account.profile)"].joined(separator: " · ")
    }

    @Sendable private func findIDs() async {
        guard let tool = model.rclone else { return }
        for drive in files.drives where drive.kind == .google { if let isOwn = try? await tool.hasOwnID(drive) { ownIDs[drive.name] = isOwn } }
    }

    private func edit(_ spot: FileSpot) {
        if let drive = spot.drive { files.driveSetup = .init(drive: drive, isEditing: true) } else { files.bucketDraft = spot.bucket }
    }

    private func rename(_ spot: FileSpot, to name: String) {
        guard !name.isEmpty, name != spot.title else { return }
        if var bucket = spot.bucket {
            bucket.name = name
            files.save(bucket)
        } else if let drive = spot.drive, let tool = model.rclone {
            change(spot, or: "Can’t Rename “\(drive.name)”") { try await files.rename(drive, to: name, with: tool) }
        }
    }

    private func delete(_ spot: FileSpot) {
        if let bucket = spot.bucket { files.forget(bucket) } else if let drive = spot.drive, let tool = model.rclone {
            change(spot, or: "Can’t Delete “\(drive.name)”") { try await files.remove(drive, with: tool) }
        }
    }
}

/// The forms for buckets and drives, on each page that opens them.
struct ConnectionSheets: ViewModifier {
    let model: AppModel
    @Bindable var files: FilesModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $files.bucketDraft) { BucketSheet(model: model, bucket: $0) }
            .sheet(item: $files.driveSetup) { DriveSheet(model: model, drive: $0.drive, isEditing: $0.isEditing) }
    }
}
