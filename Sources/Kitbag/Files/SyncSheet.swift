import RemoteFiles
import SwiftUI

/// Compares two folders and shows every change before any of them happens.
struct SyncSheet: View {
    let files: FilesModel
    @Bindable var sync: FolderSync
    @ViewState private var isAsking = false

    private var removals: [FileSync.Item] { sync.chosen.filter { $0.action == .delete } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sync Folders").font(.title3.weight(.semibold))
            HStack(spacing: 10) {
                side("From", sync.from)
                Button("Switch the direction", systemImage: "arrow.left.arrow.right") { sync.isTurned.toggle() }.labelStyle(.iconOnly).glassButton(circle: true).help("Switch the direction")
                side("To", sync.to)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Delete what is only in “\(FilePath.name(sync.to.path).isEmpty ? sync.to.spot.title : FilePath.name(sync.to.path))” on \(sync.to.spot.title)", isOn: $sync.deletes)
                HStack {
                    Text("Leave out")
                    TextField("Leave out", text: $sync.leavesOut, prompt: Text(".DS_Store node_modules *.log")).labelsHidden().font(.callout.monospaced()).accessibilityLabel("Leave out")
                }
                Text("What is left out is neither copied nor deleted. Files count as the same when their size is the same and the first one isn’t newer.").font(.caption).foregroundStyle(.secondary)
            }
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            if let problem = sync.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text(summary).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel") { sync.stop(); files.sync = nil }.keyboardShortcut(.cancelAction)
                if sync.preview == nil {
                    Button("Compare") { files.compare(sync) }.keyboardShortcut(.defaultAction).disabled(sync.isComparing)
                } else {
                    Button("Compare Again") { files.compare(sync) }
                    Button("Sync") { if removals.isEmpty { files.run(sync) } else { isAsking = true } }.keyboardShortcut(.defaultAction).disabled(sync.chosen.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 720, height: 560)
        .alert("Delete \(removals.count) \(removals.count == 1 ? "item" : "items") from “\(sync.to.spot.title)”?", isPresented: $isAsking) {
            Button("Sync and Delete", role: .destructive) { files.run(sync) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(warning) }
    }

    private func side(_ title: String, _ side: FolderSync.Side) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Label(side.spot.title, systemImage: side.spot.symbol).font(.callout.weight(.medium)).lineLimit(1)
            Text(side.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(side.path)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var preview: some View {
        if sync.isComparing {
            VStack(spacing: 8) { ProgressView(); Text("Comparing the folders").foregroundStyle(.secondary) }
        } else if let preview = sync.preview {
            if preview.items.isEmpty, preview.skipped.isEmpty {
                ContentUnavailableView("Nothing to Do", systemImage: "checkmark.circle", description: Text(preview.same == 0 ? "Both folders are empty." : "All \(preview.same.formatted()) files are the same."))
            } else { list(preview) }
        } else {
            ContentUnavailableView("Nothing Happens Yet", systemImage: "eye", description: Text("Compare shows what a sync would copy, replace and delete."))
        }
    }

    private func list(_ preview: FileSync.Preview) -> some View {
        List {
            ForEach(Self.sections, id: \.action) { section in
                let items = preview.items.filter { $0.action == section.action }
                if !items.isEmpty {
                    Section {
                        ForEach(items) { ItemRow(sync: sync, item: $0) }
                    } header: {
                        HStack {
                            Text("\(section.title) (\(items.count.formatted()))")
                            Spacer()
                            Button("All") { sync.off.subtract(items.map(\.id)) }.accessibilityLabel("\(section.title): all")
                            Button("None") { sync.off.formUnion(items.map(\.id)) }.accessibilityLabel("\(section.title): none")
                        }
                        .buttonStyle(.link).font(.callout)
                    }
                }
            }
            if !preview.skipped.isEmpty {
                Section("Left alone (\(preview.skipped.count.formatted()))") {
                    ForEach(Array(preview.skipped.enumerated()), id: \.offset) { _, item in
                        HStack { Text(item.path).lineLimit(1).truncationMode(.middle); Spacer(); Text(item.reason).foregroundStyle(.secondary) }.font(.callout)
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("What a sync would do")
    }

    private static let sections: [(action: FileSync.Item.Action, title: String)] = [(.delete, "Delete"), (.change, "Replace"), (.add, "Copy")]

    private struct ItemRow: View {
        let sync: FolderSync
        let item: FileSync.Item

        var body: some View {
            Toggle(isOn: Binding { !sync.off.contains(item.id) } set: { if $0 { sync.off.remove(item.id) } else { sync.off.insert(item.id) } }) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).foregroundStyle(item.action == .delete ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
                    Text(item.path).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if item.isTargetNewer { Text("Newer on \(sync.to.spot.title)").foregroundStyle(.orange) }
                    if !item.isFolder { Text(item.size.formatted(.byteCount(style: .file))).foregroundStyle(.secondary).monospacedDigit() }
                }
                .font(.callout)
            }
            .help(dates)
            .accessibilityLabel("\(item.action == .delete ? "Delete" : item.action == .add ? "Copy" : "Replace") \(item.path)")
        }

        private var symbol: String { switch item.action { case .add: "plus"; case .change: "arrow.triangle.2.circlepath"; case .delete: "trash" } }
        private var dates: String {
            [("From", item.sourceDate), ("To", item.targetDate)].compactMap { side, date in date.map { "\(side): changed \($0.formatted(date: .abbreviated, time: .standard))" } }.joined(separator: "\n")
        }
    }

    private var summary: String {
        guard let preview = sync.preview, !preview.items.isEmpty else { return "" }
        let chosen = sync.chosen, copies = chosen.filter { $0.action != .delete }, size = copies.reduce(UInt64(0)) { $0 + $1.size }
        var parts = ["\(copies.count.formatted()) to copy (\(size.formatted(.byteCount(style: .file))))"]
        if !removals.isEmpty { parts.append("\(removals.count.formatted()) to delete") }
        if preview.same > 0 { parts.append("\(preview.same.formatted()) the same") }
        return parts.joined(separator: ", ")
    }

    private var warning: String {
        let names = removals.prefix(6).map { $0.isFolder ? sync.to.spot == .mac ? "\($0.path) and everything in it" : "\($0.path) (folder)" : $0.path }.joined(separator: "\n") + (removals.count > 6 ? "\nand \(removals.count - 6) more" : "")
        let end = switch sync.to.spot {
        case .mac: "They go to the Trash."
        case .server: "A server has no Trash, so this can’t be undone."
        case .bucket: "This can’t be undone, unless the bucket keeps old versions."
        }
        return "\(names)\n\nIn \(sync.to.path). \(end) Nothing is deleted if something can’t be copied."
    }
}
