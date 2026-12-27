import SSHConfigKit
import SwiftUI

/// The current group's hosts, one section per nested group, with the selected host's panel beside them.
struct HostsPage: View {
    let model: AppModel
    @AppStorage(SettingKey.panelWidth) private var panelWidth = 360.0
    private static let panelWidths = 300.0...520.0

    var body: some View {
        HStack(spacing: 0) {
            HostList(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let host = model.selectedHost {
                Divider()
                HostPanel(model: model, host: host)
                    // Fields belong to one host: what was typed for another must not carry over.
                    .id(host.id)
                    .frame(width: panelWidth.clamped(to: Self.panelWidths))
                    .overlay(alignment: .leading) {
                        ResizeHandle(width: $panelWidth, widths: Self.panelWidths, edge: .leading).offset(x: -ResizeHandle.hitWidth / 2)
                    }
                    .transition(.move(edge: .trailing))
            }
        }
        .clipped()
        .animation(.snappy(duration: 0.22), value: model.selectedHost == nil)
    }
}

private struct HostList: View {
    let model: AppModel

    /// The sections, without the rows and groups the filter leaves out.
    private var sections: [AppModel.Section] {
        guard let space = model.currentSpace, let inventory = model.inventory else { return [] }
        let sections = model.sections(of: space)
        let query = model.filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sections }
        let found = Set(inventory.search(query).map(\.id))
        return sections.compactMap { section in
            let rows = section.rows.filter { found.contains($0.host.id) }
            return rows.isEmpty ? nil : .init(id: section.id, title: section.title, rows: rows)
        }
    }

    var body: some View {
        let sections = sections
        if sections.isEmpty, !model.filter.isEmpty {
            ContentUnavailableView.search(text: model.filter)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            SectionHeader(model: model, section: section)
                            if section.rows.isEmpty {
                                Text("No hosts")
                                    .font(.callout)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                            }
                            ForEach(section.rows, id: \.host.id) { row in
                                HostRow(model: model, host: row.host, depth: row.depth, isSelected: model.selectedHost?.id == row.host.id, groupID: section.groupID)
                                    .id(row.host.id)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 16)
                }
                .focusable()
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    let hosts = sections.flatMap { $0.rows.map(\.host) }
                    guard !hosts.isEmpty, direction == .up || direction == .down else { return }
                    let index = hosts.firstIndex { $0.id == model.selectedHost?.id }
                    let next = index.map { ($0 + (direction == .up ? -1 : 1)).clamped(to: 0...(hosts.count - 1)) } ?? 0
                    model.select(hosts[next])
                    proxy.scrollTo(hosts[next].id)
                }
                .onChange(of: model.selectedHost?.id, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }
}

/// A host being dragged to another place or group.
struct HostDrag: Codable, Transferable {
    let hostID: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

/// A group's name. Hosts dropped on it join the group.
private struct SectionHeader: View {
    let model: AppModel
    let section: AppModel.Section
    @ViewState private var isTargeted = false

    var body: some View {
        HStack(spacing: 6) {
            Text(section.title).font(.callout.weight(.semibold))
            Text("\(section.rows.count)").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background { if isTargeted { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.tint.opacity(0.2)) } }
        .contentShape(Rectangle())
        .contextMenu { GroupActions(model: model, group: section.groupID) }
        .dropDestination(for: HostDrag.self) { items, _ in
            guard let host = items.first.flatMap({ model.inventory?.host(id: $0.hostID) }) else { return false }
            model.move(host, toGroup: section.groupID)
            return true
        } isTargeted: { isTargeted = $0 }
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct HostRow: View {
    let model: AppModel
    let host: HostEntry
    let depth: Int
    let isSelected: Bool
    /// The group of the section it is listed in.
    let groupID: String?
    @ViewState private var isHovered = false
    @ViewState private var isTargeted = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: depth > 0 ? "arrow.turn.down.right" : "server.rack")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(host.alias).fontWeight(.medium)
                Text(host.address + (host.port.map { ":\($0)" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(1)
            Spacer(minLength: 8)
            // Whatever fits: all chips, or only how it connects.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if host.isDisabled { Chip { Text("Off") } }
                    RouteChip(host: host)
                    if let user = host.user { Chip { Image(systemName: "person"); Text(user) } }
                    if let key = host.keyFiles.first { Chip { Image(systemName: "key"); Text((key as NSString).lastPathComponent) } }
                }
                if host.isDisabled { Chip { Text("Off") } } else { RouteChip(host: host) }
            }
            .lineLimit(1)
            Button("Connect", systemImage: "terminal") { model.connect(host) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Connect in \(model.terminalApp.title)")
                .opacity(!host.isDisabled && (isHovered || isSelected) ? 1 : 0)
        }
        .opacity(host.isDisabled ? 0.55 : 1)
        .padding(.leading, 10 + CGFloat(depth) * 22)
        .padding(.trailing, 10)
        .frame(height: 44)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? AnyShapeStyle(.tint.opacity(0.16)) : isHovered ? AnyShapeStyle(.primary.opacity(0.05)) : AnyShapeStyle(.clear))
        }
        // A dropped host goes above this one.
        .overlay(alignment: .top) { if isTargeted { Capsule().fill(.tint).frame(height: 2) } }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .draggable(HostDrag(hostID: host.id)) { Text(host.alias).padding(8) }
        .dropDestination(for: HostDrag.self) { items, _ in
            guard let moved = items.first.flatMap({ model.inventory?.host(id: $0.hostID) }), moved.id != host.id else { return false }
            model.move(moved, toGroup: groupID, before: host)
            return true
        } isTargeted: { isTargeted = $0 }
        .gesture(TapGesture(count: 2).onEnded { model.connect(host) })
        .simultaneousGesture(TapGesture().onEnded { model.select(host) })
        .contextMenu {
            Button("Connect") { model.connect(host) }.disabled(host.isDisabled)
            Button("Copy SSH Command") { model.copyCommand(host) }
            Divider()
            HostActions(model: model, host: host)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(host) }
        .accessibilityAction(named: "Connect") { model.connect(host) }
    }
}

struct RouteChip: View {
    let host: HostEntry

    var body: some View {
        Chip {
            Image(systemName: host.route.symbol)
            Text(host.isConditional ? "\(host.route.title) (auto)" : host.route.title)
        }
        .help(host.isConditional ? "A Match line can change this route when you connect." : host.route.title)
    }
}

extension HostRoute {
    var title: String {
        switch self {
        case .direct: "Direct"
        case .cloudflare: "Cloudflare"
        case .jump(let hops): "Via \(hops.joined(separator: ", "))"
        case .command: "Proxy command"
        }
    }

    var symbol: String {
        switch self {
        case .direct: "arrow.right"
        case .cloudflare: "cloud"
        case .jump: "arrow.triangle.branch"
        case .command: "terminal"
        }
    }
}
