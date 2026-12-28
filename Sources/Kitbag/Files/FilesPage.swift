import AppKit
import RemoteFiles
import SwiftUI
import UniformTypeIdentifiers

/// Two folders side by side, and what is being copied between them.
struct FilesPage: View {
    let model: AppModel
    @Bindable var files: FilesModel

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                PaneView(model: model, files: files, pane: files.left).frame(minWidth: 260)
                PaneView(model: model, files: files, pane: files.right).frame(minWidth: 260)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !files.transfers.isEmpty || !files.edits.isEmpty || files.jobs.contains(where: \.isShown) { WorkList(files: files) }
        }
        .onAppear { files.start() }
        .sheet(item: $files.permissions) { PermissionsSheet(files: files, target: $0) }
        .modifier(ConnectionSheets(model: model, files: files))
        .sheet(item: $files.sync) { SyncSheet(files: files, sync: $0) }
        .modifier(FileQuestions(files: files))
    }
}

// MARK: Panes

private struct PaneView: View {
    let model: AppModel
    let files: FilesModel
    @Bindable var pane: FilePane
    @ViewState private var address = ""
    @ViewState private var isTargeted = false

    private var isRight: Bool { pane === files.right }
    private var side: String { isRight ? "right" : "left" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Menu {
                    PlaceChoices(model: model, files: files, pane: pane)
                } label: { Label(pane.spot?.title ?? "Choose", systemImage: pane.spot?.symbol ?? "questionmark.folder") }
                    .glassMenu()
                    .accessibilityLabel("Place on the \(side): \(pane.spot?.title ?? "none")")
                Spacer(minLength: 0)
                Button("Copy to the \(isRight ? "left" : "right")", systemImage: isRight ? "arrow.left" : "arrow.right") { files.copySelection(from: pane) }
                    .labelStyle(.iconOnly)
                    .glassButton(circle: true)
                    .disabled(pane.selected.isEmpty || !files.other(pane).isOpen)
                    .help("Copy the selection to \(files.other(pane).spot?.title ?? "the other side")")
                Menu { paneActions } label: { Label("More on the \(side)", systemImage: "ellipsis").labelStyle(.iconOnly) }
                    .glassMenu(circle: true)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            HStack(spacing: 6) {
                Group {
                    Button("Back on the \(side)", systemImage: "chevron.left") { files.goBack(pane) }.disabled(pane.back.isEmpty || !pane.isOpen).help("Back (⌘[)")
                    Button("Forward on the \(side)", systemImage: "chevron.right") { files.goForward(pane) }.disabled(pane.forward.isEmpty || !pane.isOpen).help("Forward (⌘])")
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                Button("Enclosing folder on the \(side)", systemImage: "chevron.up") { files.goUp(pane) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(!pane.canGoUp)
                    .help("Enclosing folder (⌘↑)")
                TextField("Folder on the \(side)", text: $address, prompt: Text("Folder"))
                    .textFieldStyle(.plain)
                    .font(.callout.monospaced())
                    .onSubmit { if !address.isEmpty { files.go(to: address, in: pane) } }
                    .disabled(pane.spot == nil || pane.problem != nil)
                    .accessibilityLabel("Folder on the \(side)")
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            Divider()
            content.overlay(alignment: .top) { if files.isBusy(pane) { BusyBar().accessibilityLabel("Working on the \(side)") } }
        }
        .onChange(of: pane.path, initial: true) { address = pane.path }
        .onChange(of: pane.selection) { if !pane.selection.isEmpty { files.usedRight = isRight } }
        // Typing a folder that doesn't open must not leave its name here.
        .onChange(of: pane.isLoading) { if !pane.isLoading { address = pane.path } }
    }

    @ViewBuilder private var content: some View {
        if pane.spot == nil {
            ContentUnavailableView {
                Label("Choose a Server, Bucket or Drive", systemImage: "server.rack")
            } description: {
                Text("Its files show up here, next to those of this Mac.")
            } actions: {
                Menu("Choose") { PlaceChoices(model: model, files: files, pane: pane) }.glassMenu()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let problem = pane.problem {
            ContentUnavailableView {
                Label("Can’t Show the Files", systemImage: "bolt.horizontal.circle")
            } description: { Text(problem).textSelection(.enabled) } actions: {
                Button("Try Again") { files.reload(pane) }.glassButton(prominent: true)
                if case .server(let alias)? = pane.spot { Button("Open a Terminal") { model.openTerminal(alias) }.glassButton() }
                if let bucket = pane.spot?.bucket {
                    if bucket.secret != nil, model.vault.phase != .unlocked { Button("Open the Vault") { model.page = .vault }.glassButton() }
                    Button("Bucket Settings…") { files.bucketDraft = bucket }.glassButton()
                }
                if let drive = pane.spot?.drive { Button("Sign In Again…") { files.driveSetup = .init(drive: drive) }.glassButton() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            table
        }
    }

    private var table: some View {
        Table(of: FileEntry.self, selection: $pane.selection, sortOrder: $pane.order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { entry in
                HStack(spacing: 6) {
                    let job = files.job(for: entry, in: pane)
                    if job != nil { ProgressView().controlSize(.mini).frame(width: 16) } else {
                        Image(systemName: entry == FilePane.up ? "arrow.turn.left.up" : entry.symbol).foregroundStyle(entry.opensAsFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).frame(width: 16)
                    }
                    Text(entry.name).lineLimit(1).truncationMode(.middle).foregroundStyle(job == nil ? .primary : .secondary)
                }
                .help(entry == FilePane.up ? "Go up to \(FilePath.parent(pane.path))" : files.job(for: entry, in: pane)?.title ?? entry.name)
                .accessibilityLabel(entry == FilePane.up ? "Enclosing folder" : entry.name)
            }
            .width(min: 90, ideal: 130)
            TableColumn("Size", value: \.size) { entry in
                if entry.isExport { Text("–").foregroundStyle(.secondary).help("A Google document. It has a size only once it is copied, as an Office file.").accessibilityLabel("Unknown") } else if entry.kind == .file { Text(entry.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit() }
            }
            .width(min: 62, ideal: 66, max: 110)
            TableColumn("Changed", value: \.time) { entry in
                if let date = entry.modified { Text(Self.short(date)).foregroundStyle(.secondary).monospacedDigit().help(date.formatted(date: .long, time: .standard)) }
            }
            .width(min: 112, ideal: 112, max: 170)
            TableColumn("Permissions", value: \.modeText) { Text($0.modeText).font(.caption.monospaced()).foregroundStyle(.secondary) }
                .width(min: 70, ideal: 70, max: 90)
        } rows: {
            if pane.canGoUp { TableRow(FilePane.up) }
            ForEach(pane.shown) { entry in
                TableRow(entry).itemProvider { provider(entry) }
            }
        }
        .contextMenu(forSelectionType: String.self) { names in rowActions(names) } primaryAction: { names in
            if names == [FilePane.up.name] { files.goUp(pane) } else if let entry = pane.shown.first(where: { names.contains($0.name) }) { files.openEntry(entry, in: pane) }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .onDeleteCommand { files.delete(pane.selected, in: pane) }
        .dropDestination(for: URL.self) { urls, _ in files.drop(urls, on: pane) } isTargeted: { isTargeted = $0 }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) } }
        .overlay { if pane.shown.isEmpty, !pane.isLoading { Text(pane.entries.isEmpty ? "Empty folder" : "Only hidden files").foregroundStyle(.secondary).allowsHitTesting(false) } }
        .accessibilityLabel("Files on the \(side)")
    }

    /// The time for recent files, the year for old ones, as `ls` does.
    private static func short(_ date: Date) -> String {
        abs(date.timeIntervalSinceNow) < 180 * 86400 ? date.formatted(.dateTime.day().month(.abbreviated).hour().minute()) : date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private func provider(_ entry: FileEntry) -> NSItemProvider? {
        let path = FilePath.join(pane.path, entry.name)
        return switch pane.spot {
        case .mac?: NSItemProvider(object: URL(fileURLWithPath: path) as NSURL)
        case let spot? where !entry.isUnreadable: NSItemProvider(object: FileLink.make(spot, path) as NSURL)
        default: nil
        }
    }

    @ViewBuilder private var paneActions: some View {
        Group {
            Button("New Folder…") { model.prompt = NamePrompt(title: "New Folder", action: "Make") { files.makeFolder($0, in: pane) } }
            Button("Refresh") { files.reload(pane) }
            Button(pane.spot?.isFileSystem == false ? "Top Folder" : "Home Folder") { files.go(to: nil, in: pane) }
        }
        .disabled(!pane.isOpen)
        Button("Sync to \(files.other(pane).spot?.title ?? "the Other Side")…") { files.startSync(from: pane) }.disabled(!pane.isOpen || !files.other(pane).isOpen)
        if let bucket = pane.spot?.bucket {
            Divider()
            Button("Bucket Settings…") { files.bucketDraft = bucket }
            Button("Remove “\(bucket.name)” From Kitbag") { files.forget(bucket) }.help("The bucket itself and its key in the vault stay")
            Divider()
        }
        if let drive = pane.spot?.drive {
            Divider()
            Button("Drive Settings…") { files.driveSetup = .init(drive: drive, isEditing: true) }
            Button("Sign In Again…") { files.driveSetup = .init(drive: drive) }
            Divider()
        }
        Toggle("Show Hidden Files", isOn: $pane.showsHidden)
        Divider()
        Button("Edit With: \(FilesModel.editor.map { FileManager.default.displayName(atPath: $0.path) } ?? "None")…", action: chooseEditor)
    }

    private func chooseEditor() {
        let panel = NSOpenPanel()
        panel.message = "Choose the app that opens files of servers, buckets and drives."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url { model.defaults.set(url.path, forKey: SettingKey.fileEditor) }
    }

    @ViewBuilder private func rowActions(_ names: Set<String>) -> some View {
        let entries = pane.shown.filter { names.contains($0.name) }, other = files.other(pane)
        if entries.isEmpty {
            paneActions
        } else {
            if entries.count == 1, let entry = entries.first, !entry.isUnreadable {
                Button(entry.opensAsFolder || pane.spot == .mac ? "Open" : "Edit") { files.openEntry(entry, in: pane) }
            }
            Button("Copy to \(other.spot?.title ?? "the Other Side")") { files.copy(entries, from: pane, to: other) }.disabled(!other.isOpen)
            Divider()
            if entries.count == 1, let entry = entries.first, !entry.isUnreadable, let spot = pane.spot {
                Button("Rename…") { model.prompt = NamePrompt(title: "Rename “\(entry.name)”", action: "Rename", text: entry.name) { files.rename(entry, to: $0, in: pane) } }
                if spot.isFileSystem { Button("Permissions…") { files.permissions = .init(pane: pane, spot: spot, path: FilePath.join(pane.path, entry.name), entry: entry) }.disabled(entry.kind == .link || entry.mode == nil) }
                if pane.spot?.bucket != nil, entry.kind == .file {
                    Menu("Copy Link") {
                        Button("For 1 Hour") { files.copyLink(entry, in: pane, for: .seconds(3600)) }
                        Button("For 1 Day") { files.copyLink(entry, in: pane, for: .seconds(86400)) }
                        Button("For 7 Days") { files.copyLink(entry, in: pane, for: .seconds(7 * 86400)) }
                    }
                }
            }
            if pane.spot == .mac {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(entries.map { URL(fileURLWithPath: FilePath.join(pane.path, $0.name)) }) }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entries.map { FilePath.join(pane.path, $0.name) }.joined(separator: "\n"), forType: .string)
            }
            Divider()
            Button(pane.spot == .mac ? "Move to Trash" : "Delete…", role: .destructive) { files.delete(entries, in: pane) }
        }
    }
}

private struct PlaceChoices: View {
    let model: AppModel
    let files: FilesModel
    let pane: FilePane

    var body: some View {
        Button { files.open(.mac, in: pane) } label: { Label("This Mac", systemImage: FileSpot.mac.symbol) }
        Divider()
        ForEach(model.fileHosts, id: \.self) { alias in Button(alias) { files.open(.server(alias), in: pane) } }
        Divider()
        ForEach(files.buckets) { bucket in Button { files.open(.bucket(bucket), in: pane) } label: { Label(bucket.name, systemImage: FileSpot.bucket(bucket).symbol) } }
        Button("Add an S3 Bucket…") { files.bucketDraft = Bucket() }
        Divider()
        ForEach(files.drives) { drive in Button { files.open(.drive(drive), in: pane) } label: { Label(drive.name, systemImage: FileSpot.drive(drive).symbol) } }
        Button("Add Google Drive or Dropbox…") { files.driveSetup = .init() }
        Divider()
        Button("Manage Connections…") { model.page = .connections }
    }
}

private extension FileEntry {
    var symbol: String {
        switch kind {
        case .folder: "folder.fill"
        case .link: leadsToFolder ? "folder" : "arrow.up.right.square"
        case .file: "doc"
        case .other: "gearshape"
        }
    }
}

// MARK: Transfers and edits

private struct WorkList: View {
    let files: FilesModel

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text("Activity").font(.callout.weight(.semibold))
                Spacer()
                Button("Clear Finished") { files.clearFinished() }.buttonStyle(.link).disabled(!files.transfers.contains { $0.state == .done })
            }
            .padding(.horizontal, 16)
            .frame(height: 30)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(files.jobs.filter(\.isShown)) { JobRow(files: files, job: $0) }
                    ForEach(files.edits) { EditRow(files: files, edit: $0) }
                    ForEach(files.transfers) { TransferRow(files: files, transfer: $0) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            // As tall as its rows, up to a third of a small window.
            .frame(height: min(190, CGFloat(files.jobs.count(where: \.isShown) + files.edits.count + files.transfers.count) * 44 + 8))
        }
    }
}

/// A light that runs along the top of a side while something happens there.
private struct BusyBar: View {
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        TimelineView(.animation(paused: isStill)) { context in
            GeometryReader { geometry in
                let width = geometry.size.width, part = isStill ? 1 : 0.3
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                Capsule().fill(.tint).frame(width: width * part).offset(x: isStill ? 0 : (phase * (1 + part) - part) * width)
            }
        }
        .frame(height: 3)
        .clipped()
        .allowsHitTesting(false)
    }
}

private struct JobRow: View {
    let files: FilesModel
    let job: FileJob

    var body: some View {
        TimelineView(.periodic(from: job.start, by: 1)) { context in
            WorkRow(symbol: job.symbol, name: job.title, detail: detail(at: context.date), progress: job.names.count > 1 && !job.isUpdating && job.canStop ? Double(job.done) / Double(job.names.count) : nil, isWorking: true) {
                if job.canStop, !job.isUpdating { Button("Stop \(job.title)", systemImage: "xmark") { files.stop(job) }.disabled(job.isStopping).help("Stop. What is deleted already stays deleted.") }
            }
        }
    }

    private func detail(at date: Date) -> String {
        var parts = [job.spot.title]
        if job.isUpdating { parts.append("updating the list") } else if job.isStopping { parts.append("stopping") } else {
            if job.names.count > 1, job.canStop { parts.append("\(job.done) of \(job.names.count)") }
            if job.removed > job.done { parts.append("\(job.removed) files and folders deleted") }
        }
        let time = Duration.seconds(max(0, date.timeIntervalSince(job.start)).rounded(.down))
        return (parts + [time.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))]).joined(separator: " · ")
    }
}

private struct WorkRow<Actions: View>: View {
    let symbol: String, name: String, detail: String
    var progress: Double?
    /// Turns, for what has no measure of how far it is.
    var isWorking = false
    var isProblem = false
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isProblem ? "exclamationmark.triangle.fill" : symbol).foregroundStyle(isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).truncationMode(.middle).help(detail)
            }
            Spacer(minLength: 8)
            if isWorking { ProgressView().controlSize(.small).accessibilityLabel(name) }
            if let progress { ProgressView(value: progress).frame(width: 140).accessibilityLabel("Progress of \(name)") }
            actions.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(.callout)
        .frame(height: 44)
    }
}

private struct TransferRow: View {
    let files: FilesModel
    let transfer: FileTransfer

    var body: some View {
        WorkRow(symbol: transfer.isSync ? "arrow.triangle.2.circlepath" : transfer.target == .mac ? "arrow.down.circle" : "arrow.up.circle", name: "\(transfer.name) → \(transfer.target.title)", detail: detail,
                progress: transfer.state == .running || transfer.state == .paused ? transfer.size == 0 ? 0 : Double(transfer.bytes) / Double(transfer.size) : nil, isProblem: isProblem) {
            if transfer.isRunning || transfer.state == .waiting { Button("Pause \(transfer.name)", systemImage: "pause.fill") { files.pause(transfer) }.help("Pause") }
            if transfer.canResume { Button("Resume \(transfer.name)", systemImage: "arrow.clockwise") { files.resume(transfer) }.help("Go on") }
            if !transfer.isOver { Button("Cancel \(transfer.name)", systemImage: "xmark") { files.cancel(transfer) }.help("Stop and remove what is unfinished") }
        }
    }

    private var isProblem: Bool { if case .failed = transfer.state { true } else { !transfer.problems.isEmpty } }

    private var detail: String {
        let done = transfer.bytes.formatted(.byteCount(style: .file)), size = transfer.size.formatted(.byteCount(style: .file))
        let count = transfer.files > 1 ? ", \(transfer.filesDone) of \(transfer.files) files" : ""
        switch transfer.state {
        case .waiting: return "Waiting"
        case .preparing: return "Looking at what there is to copy"
        case .asking: return "Waiting for your answer"
        case .running:
            guard transfer.speed > 1 else { return "\(done) of \(size)\(count)" }
            let left = Double(transfer.size - transfer.bytes) / transfer.speed
            return "\(done) of \(size)\(count), \(UInt64(transfer.speed).formatted(.byteCount(style: .file)))/s, \(Duration.seconds(left.rounded(.up)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))) left"
        case .paused: return "Paused at \(done) of \(size)\(count)"
        case .failed(let reason): return "Stopped at \(done) of \(size). \(reason)"
        case .canceled: return "Stopping"
        case .done:
            let deleted = transfer.removed > 0 ? ", deleted \(transfer.removed)" : ""
            if transfer.isSync, transfer.problems.isEmpty { return "Synced: copied \(transfer.files) \(transfer.files == 1 ? "file" : "files")\(deleted)" }
            guard let first = transfer.problems.first else {
                if transfer.skipped == transfer.files, transfer.files > 0 { return "Nothing copied, because it was there already" }
                if transfer.skipped > 0 { return "Copied \(transfer.files - transfer.skipped) of \(transfer.files) files. The rest was there already." }
                return "Copied \(size)\(transfer.files > 1 ? ", \(transfer.files) files" : "")"
            }
            return "\(transfer.isSync ? "Synced" : "Copied")\(deleted), except \(transfer.problems.count == 1 ? "" : "\(transfer.problems.count) items, such as ")\(FilePath.name(first.path)): \(first.reason)"
        }
    }
}

private struct EditRow: View {
    let files: FilesModel
    let edit: FileEdit

    var body: some View {
        WorkRow(symbol: "pencil.circle", name: "\(edit.name) on \(edit.spot.title)", detail: detail, isProblem: isProblem) {
            if case .failed = edit.state { again }
            if edit.state == .kept { again }
            Button("Stop editing \(edit.name)", systemImage: "xmark") { files.stop(edit) }.help("Stop sending it to \(edit.spot.title)")
        }
    }

    private var again: some View { Button("Send \(edit.name) again", systemImage: "arrow.clockwise") { files.send(edit, overwriting: false) }.help("Send it to \(edit.spot.title)") }
    private var isProblem: Bool { if case .failed = edit.state { true } else { edit.state == .kept } }

    private var detail: String {
        switch edit.state {
        case .opening: "Opening"
        case .open: "Open in your editor. Each time you save, it goes to \(edit.spot.title)."
        case .sending: "Sending"
        case .asking: "Waiting for your answer"
        case .kept: "Not sent, because the file on \(edit.spot.title) changed"
        case .sentAt(let date): "Sent at \(date.formatted(date: .omitted, time: .standard))"
        case .failed(let reason): "Not sent. \(reason)"
        }
    }
}

// MARK: Questions

private struct FileQuestions: ViewModifier {
    let files: FilesModel

    func body(content: Content) -> some View {
        let question = files.questions.first
        content.alert(title(question), isPresented: Binding { files.questions.first != nil } set: { _ in }, presenting: question) { question in
            switch question {
            case .delete:
                Button("Delete", role: .destructive) { files.answer(question, true) }
                Button("Cancel", role: .cancel) { files.answer(question, nil) }
            case .replace:
                Button("Replace", role: .destructive) { files.answer(question, true) }
                Button("Skip") { files.answer(question, false) }
                Button("Cancel", role: .cancel) { files.answer(question, nil) }
            case .overwrite:
                Button("Replace It", role: .destructive) { files.answer(question, true) }
                Button("Don’t Send", role: .cancel) { files.answer(question, nil) }
            }
        } message: { Text(message($0)) }
    }

    private func title(_ question: FilesModel.Question?) -> String {
        switch question {
        case .delete(let spot, _, let entries)?: entries.count == 1 ? "Delete “\(entries[0].name)” from “\(spot.title)”?" : "Delete \(entries.count) items from “\(spot.title)”?"
        case .replace(let transfer, let there)?: there.count == 1 ? "“\(FilePath.name(there[0]))” is already on \(transfer.target.title)" : "\(there.count) files are already on \(transfer.target.title)"
        case .overwrite(let edit)?: "“\(edit.name)” changed on “\(edit.spot.title)”"
        case nil: ""
        }
    }

    private func message(_ question: FilesModel.Question) -> String {
        switch question {
        case .delete(let spot, let folder, let entries):
            "\(list(entries.map { $0.kind == .folder ? "\($0.name) and everything in it" : $0.name }))\n\nIn \(folder). \(spot.afterDeleting)"
        case .replace(_, let there): "\(list(there))\n\nSkip copies only what isn’t there yet."
        case .overwrite(let edit): "Someone else changed \(edit.path) since you opened it. Replacing it loses their changes. If you don’t send yours, they stay in your editor."
        }
    }

    private func list(_ names: [String]) -> String { names.prefix(6).joined(separator: "\n") + (names.count > 6 ? "\nand \(names.count - 6) more" : "") }
}

private struct PermissionsSheet: View {
    let files: FilesModel
    let target: FilesModel.Permissions
    @Environment(\.dismiss) private var dismiss
    @ViewState private var mode: UInt16 = 0
    @ViewState private var owner = ""
    @ViewState private var group = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Permissions of “\(target.entry.name)”").font(.headline)
                Text("On \(target.spot.title), in \(FilePath.parent(target.path))").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    Text("Read"); Text("Write"); Text(target.entry.kind == .folder ? "Open" : "Run")
                }
                .foregroundStyle(.secondary)
                ForEach(Array(["Owner", "Group", "Everyone"].enumerated()), id: \.offset) { row, who in
                    GridRow {
                        Text(who)
                        ForEach(0..<3, id: \.self) { column in
                            let bit = UInt16(0o400) >> (row * 3 + column)
                            Toggle("\(who) can \(["read", "write", target.entry.kind == .folder ? "open" : "run"][column])", isOn: Binding { mode & bit != 0 } set: { mode = $0 ? mode | bit : mode & ~bit }).labelsHidden()
                        }
                    }
                }
            }
            HStack(spacing: 12) {
                Text("As a number")
                Text(String(mode, radix: 8)).monospaced().foregroundStyle(.secondary).textSelection(.enabled)
            }
            if target.entry.owner != nil {
                HStack(spacing: 8) {
                    Text("Owner number")
                    TextField("Owner number", text: $owner).labelsHidden().frame(width: 80)
                    Text("Group number")
                    TextField("Group number", text: $group).labelsHidden().frame(width: 80)
                }
                Text("Usually only root may give a file to someone else.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Change") {
                    files.setPermissions(target, mode: mode, owner: UInt32(owner), group: UInt32(group))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(target.entry.owner != nil && (UInt32(owner) == nil || UInt32(group) == nil))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { (mode, owner, group) = (target.entry.mode ?? 0, target.entry.owner.map(String.init) ?? "", target.entry.group.map(String.init) ?? "") }
    }
}
