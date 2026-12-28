import DiskUsage
import SwiftUI

/// What fills a disk or a folder.
struct DiskPage: View {
    let model: AppModel
    @Bindable var disk: DiskModel

    var body: some View {
        Group {
            switch disk.phase {
            case .choosing: DiskChoice(disk: disk)
            case .scanning: ScanProgress(disk: disk)
            case .ready: DiskResult(model: model, disk: disk)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { disk.findDisks() }
        .alert("Move “\(disk.deleting?.item.name ?? "")” to the Trash?", isPresented: Binding { disk.deleting != nil } set: { if !$0 { disk.deleting = nil } }, presenting: disk.deleting) { deletion in
            Button("Move to Trash", role: .destructive) { disk.trash(deletion) }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            let count = deletion.item.folder.map { $0.total.items } ?? 0
            Text("\((deletion.path as NSString).abbreviatingWithTildeInPath)\n\(DiskText.size(deletion.item.size))\(count > 0 ? ", \(count.formatted()) \(count == 1 ? "item" : "items")" : ""). The space is free once you empty the Trash.")
        }
    }
}

/// In the page's top bar.
struct DiskButtons: View {
    let disk: DiskModel

    var body: some View {
        if disk.phase == .ready {
            Button("All Disks") { disk.close() }.glassButton()
            Button("Scan Again", systemImage: "arrow.clockwise") { disk.scanAgain() }.labelStyle(.iconOnly).glassButton(circle: true).help("Scan again")
        }
        if disk.phase != .scanning { Button("Choose Folder…") { disk.chooseFolder() }.glassButton() }
    }
}

// MARK: Before

private struct DiskChoice: View {
    let disk: DiskModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("What takes up space?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("Kitbag reads the names and sizes of files, never what is in them. macOS may ask whether it may look into some folders.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                GlassGroup {
                    VStack(spacing: 0) {
                        ForEach(disk.disks) { one in
                            DiskRow(disk: one) { disk.start(one) }
                            Divider().padding(.leading, 54)
                        }
                        HStack(spacing: 14) {
                            Image(systemName: "house").font(.title2).foregroundStyle(.secondary).frame(width: 26).accessibilityHidden(true)
                            Text("Home folder").font(.headline)
                            Spacer()
                            Button("Scan") { disk.startHome() }.glassButton().accessibilityLabel("Scan the home folder")
                        }
                        .padding(14)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct DiskRow: View {
    let disk: Disk
    let scan: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: disk.isStartup ? "internaldrive" : "externaldrive").font(.title2).foregroundStyle(.secondary).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(disk.name).font(.headline).lineLimit(1)
                GeometryReader { area in
                    Capsule().fill(.quaternary)
                    Capsule().fill(.tint).frame(width: max(area.size.width * Double(disk.used) / Double(disk.capacity), 6))
                }
                .frame(height: 6)
                .accessibilityHidden(true)
                Text("\(DiskText.size(disk.used)) used, \(DiskText.size(disk.free)) of \(DiskText.size(disk.capacity)) free").font(.caption).foregroundStyle(.secondary)
            }
            Button("Scan", action: scan).glassButton().accessibilityLabel("Scan \(disk.name)")
        }
        .padding(14)
    }
}

private struct ScanProgress: View {
    let disk: DiskModel

    var body: some View {
        let progress = disk.progress, used = disk.source?.used
        VStack(spacing: 12) {
            Text("Scanning “\(disk.source?.name ?? "")”").font(.title3.weight(.semibold))
            Group {
                if let used, used > 0 { ProgressView(value: min(Double(progress.size) / Double(used), 1)) } else { ProgressView().progressViewStyle(.linear) }
            }
            .frame(width: 340)
            Text("\(progress.items.formatted()) items, \(DiskText.size(progress.size))").monospacedDigit()
            Text(Disk.familiar(progress.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(width: 420)
            Button("Stop") { disk.close() }.glassButton().keyboardShortcut(.cancelAction)
        }
    }
}

// MARK: After

private struct DiskResult: View {
    let model: AppModel
    let disk: DiskModel
    @ViewState private var highlighted: String?
    @AppStorage(SettingKey.diskListWidth) private var listWidth = 400.0
    private static let listWidths = 280.0...620.0

    var body: some View {
        VStack(spacing: 0) {
            Breadcrumb(disk: disk)
            Divider()
            HStack(spacing: 0) {
                if disk.items.isEmpty || disk.open?.total.size == 0 {
                    ContentUnavailableView(disk.open?.isUnreadable == true ? "Can’t Be Read" : disk.open?.isOnlineOnly == true ? "Only Online" : "Nothing Here", systemImage: "folder", description: Text(disk.open?.isUnreadable == true ? "macOS doesn’t let Kitbag look into this folder." : disk.open?.isOnlineOnly == true ? "This folder takes no space on this Mac." : "This folder takes no space."))
                } else {
                    RingsView(disk: disk, highlighted: $highlighted).padding(12).frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider()
                ItemList(model: model, disk: disk, highlighted: $highlighted)
                    .frame(width: listWidth.clamped(to: Self.listWidths))
                    .overlay(alignment: .leading) { ResizeHandle(width: $listWidth, widths: Self.listWidths, edge: .leading).offset(x: -ResizeHandle.hitWidth / 2).zIndex(1) }
            }
            if disk.trashed > 0 {
                bar("trash", "\(DiskText.size(disk.trashed)) went to the Trash. Empty it in the Finder to free the space.") { Button("Open Trash") { disk.openTrash() }.glassButton() }
            }
            if disk.unreadable > 0 {
                bar("lock", "\(disk.unreadable.formatted()) \(disk.unreadable == 1 ? "folder" : "folders") couldn’t be read, so some sizes are too small.") {
                    Button("Allow Full Disk Access…") { disk.openPrivacySettings() }.glassButton().help("Turn on Kitbag in the list, then scan again")
                }
            }
        }
    }

    private func bar(_ symbol: String, _ text: String, @ViewBuilder _ button: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Label(text, systemImage: symbol).foregroundStyle(.secondary)
                Spacer()
                button()
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}

private struct Breadcrumb: View {
    let disk: DiskModel

    var body: some View {
        let chain = disk.open?.chain ?? []
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(Array(chain.enumerated()), id: \.offset) { index, folder in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
                    let isLast = index == chain.count - 1
                    Button(folder.name) { disk.enter(folder) }
                        .buttonStyle(.plain)
                        .fontWeight(isLast ? .semibold : .regular)
                        .foregroundStyle(isLast ? .primary : .secondary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 17)
        }
        .scrollIndicators(.never)
        .defaultScrollAnchor(.trailing)
        .defaultScrollAnchor(.leading, for: .alignment)
        .frame(height: 38)
    }
}

private struct ItemList: View {
    let model: AppModel
    let disk: DiskModel
    @Binding var highlighted: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(disk.items) { item in
                    ItemRow(model: model, disk: disk, item: item, isHighlighted: highlighted == item.id)
                        .onHover { if $0 { highlighted = item.id } else if highlighted == item.id { highlighted = nil } }
                }
            }
            .padding(8)
        }
        .id(disk.open.map(ObjectIdentifier.init))
        .frame(maxHeight: .infinity)
    }
}

private struct ItemRow: View {
    let model: AppModel
    let disk: DiskModel
    let item: Folder.Item
    let isHighlighted: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            Button { if let folder = item.folder { disk.enter(folder) } } label: {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(RingColors.color(disk.colors[item.id], scheme)).frame(width: 10, height: 10)
                    Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 17)
                    Text(DiskText.name(item)).truncationMode(.middle)
                    if item.folder?.isUnreadable == true { Image(systemName: "lock").font(.caption).foregroundStyle(.secondary).help("macOS doesn’t let Kitbag look into this folder") }
                    Spacer(minLength: 8)
                    Text(DiskText.size(item.size)).monospacedDigit()
                    Text(DiskText.share(item.size, of: disk.open?.total.size ?? 0)).monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(DiskText.name(item)), \(DiskText.size(item.size)), \(DiskText.share(item.size, of: disk.open?.total.size ?? 0))")
            .accessibilityHint(item.folder == nil ? "" : "Opens the folder")
            if item.isReal {
                Menu { actions } label: { Label("Actions for \(item.name)", systemImage: "ellipsis").labelStyle(.iconOnly) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 22)
            } else { Color.clear.frame(width: 22, height: 1) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(isHighlighted ? AnyShapeStyle(.primary.opacity(0.07)) : AnyShapeStyle(.clear)))
        .contextMenu { if item.isReal { actions } }
        .help(help)
    }

    private var symbol: String {
        switch item.kind {
        case .folder(let folder): folder.isOnlineOnly ? "icloud" : item.name.hasSuffix(".app") ? "app" : "folder"
        case .file: "doc"
        case .small: "square.stack.3d.up"
        case .hidden: "gearshape"
        }
    }

    private var help: String {
        switch item.kind {
        case .folder, .file: ""
        case .small: "Files under \(DiskText.size(Scan.smallest)) each"
        case .hidden: "macOS itself, its virtual memory, snapshots, and what Kitbag couldn’t read"
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Show in Finder") { disk.reveal(item) }
        if let path = disk.path(item) {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
            if item.folder != nil { Button("Open Terminal Here") { model.openLocalTerminal(folder: path) } }
        }
        Divider()
        Button("Move to Trash…", role: .destructive) { disk.askToTrash(item) }
    }
}
