// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import Snippets
import SSHConfigKit
import SwiftUI

/// ⌘K: finds hosts and groups and runs commands. Up and Down move, Return opens, ⌘Return connects,
/// Escape closes.
struct SearchPalette: View {
    @Bindable var model: AppModel
    @ViewState private var highlighted: String?

    var body: some View {
        let results = SearchItem.matching(model.searchQuery, in: model)
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    PlainTextField(
                        placeholder: "Search hosts, snippets and commands", text: $model.searchQuery,
                        font: .preferredFont(forTextStyle: .title3), focusesOnAppear: true,
                        onSubmit: { open(current(results)) }, onMove: { move(by: $0, in: results) }, onCancel: close
                    )
                }
                .padding(14)
                Divider()
                if results.isEmpty {
                    Text("No matches for “\(model.searchQuery)”.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    list(results)
                }
                HStack(spacing: 14) {
                    Label("Move", systemImage: "arrow.up.arrow.down")
                    Label("Open", systemImage: "return")
                    Text("⌘↩  Connect")
                    Label("Close", systemImage: "escape")
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Divider() }
            }
            .frame(width: 600)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
            .padding(.top, 70)
            .background {
                Button("Connect") {
                    guard case .host(let host) = current(results) else { return }
                    close()
                    model.connect(host)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
        .onChange(of: model.searchQuery) { highlighted = nil }
        .onExitCommand(perform: close)
        .onAppear { model.snippets.loadIfNeeded() }
    }

    private func list(_ results: [SearchItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(SearchItem.Section.allCases, id: \.self) { section in
                        let items = results.filter { $0.section == section }
                        if !items.isEmpty {
                            Text(section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                            ForEach(items) { item in
                                SearchRow(model: model, item: item, isHighlighted: item.id == current(results)?.id)
                                    .id(item.id)
                                    .onTapGesture { open(item) }
                                    .onHover { if $0 { highlighted = item.id } }
                            }
                        }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: highlighted) { if let highlighted { proxy.scrollTo(highlighted) } }
        }
    }

    /// The highlighted result, or the first.
    private func current(_ results: [SearchItem]) -> SearchItem? { results.first { $0.id == highlighted } ?? results.first }

    private func move(by step: Int, in results: [SearchItem]) {
        guard let index = results.firstIndex(where: { $0.id == current(results)?.id }) else { return }
        highlighted = results[(index + step).clamped(to: 0...(results.count - 1))].id
    }

    private func open(_ item: SearchItem?) {
        guard let item else { return }
        close()
        switch item {
        case .host(let host): model.show(host)
        case .group(let space):
            model.page = .hosts
            model.pager.show(space.id, model: model)
        case .snippet(let snippet):
            model.page = .snippets
            model.snippets.select(snippet)
        case .command(let command): command.run(model)
        }
    }

    private func close() { model.isSearching = false }
}

struct PaletteCommand {
    let title: String
    let symbol: String
    let run: (AppModel) -> Void

    static func available(in model: AppModel) -> [PaletteCommand] {
        PageGroup.allCases.flatMap(\.pages).dropFirst().map { page in PaletteCommand(title: "Open \(page.title)", symbol: page.symbol) { $0.page = page } } + [
            PaletteCommand(title: model.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar", symbol: "sidebar.left") { $0.toggleSidebar() },
            PaletteCommand(title: "Open Calculator Window", symbol: SidebarPage.calculator.symbol) { $0.quickCalculator.show() },
            PaletteCommand(title: "Open Terminal Window", symbol: SidebarPage.terminal.symbol) { $0.quickTerminal.show() },
            PaletteCommand(title: "New Terminal on This Mac", symbol: "plus.rectangle") { $0.openLocalTerminal() },
        ]
    }
}

enum SearchItem: Identifiable {
    case host(HostEntry)
    case group(HostSpace)
    case snippet(Snippet)
    case command(PaletteCommand)

    enum Section: CaseIterable {
        case hosts, groups, snippets, commands

        var title: String {
            switch self {
            case .hosts: "Hosts"
            case .groups: "Groups"
            case .snippets: "Snippets"
            case .commands: "Commands"
            }
        }
    }

    var id: String {
        switch self {
        case .host(let host): "h-\(host.id)"
        case .group(let space): "g-\(space.id)"
        case .snippet(let snippet): "s-\(snippet.id)"
        case .command(let command): "c-\(command.symbol)"
        }
    }

    var section: Section {
        switch self {
        case .host: .hosts
        case .group: .groups
        case .snippet: .snippets
        case .command: .commands
        }
    }

    /// In the order shown.
    static func matching(_ query: String, in model: AppModel) -> [SearchItem] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        func matches(_ title: String) -> Bool { words.allSatisfy { title.lowercased().contains($0) } }
        return (model.inventory?.search(query) ?? []).map(SearchItem.host)
            + model.spaces.filter { matches($0.name) }.map(SearchItem.group)
            // A handful: the page itself has them all.
            + (words.isEmpty ? [] : Snippet.matching(query, in: model.snippets.snippets).prefix(12).map(SearchItem.snippet))
            + PaletteCommand.available(in: model).filter { matches($0.title) }.map(SearchItem.command)
    }
}

private struct SearchRow: View {
    let model: AppModel
    let item: SearchItem
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 10) {
            switch item {
            case .host(let host):
                Image(systemName: "server.rack").foregroundStyle(.secondary).frame(width: 18)
                Text(host.alias)
                Text(host.address).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                Spacer(minLength: 8)
                if let space = model.space(of: host) {
                    Text(host.groupID.flatMap { model.inventory?.path(toGroup: $0).map(\.name).joined(separator: " › ") } ?? space.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .group(let space):
                ProjectTile(icon: space.icon, size: 18)
                Text(space.name)
                Spacer()
            case .snippet(let snippet):
                Image(systemName: SidebarPage.snippets.symbol).foregroundStyle(.secondary).frame(width: 18)
                Text(snippet.title)
                Spacer(minLength: 8)
                Text(snippet.folder.replacing("/", with: " › ")).font(.caption).foregroundStyle(.secondary)
            case .command(let command):
                Image(systemName: command.symbol).foregroundStyle(.secondary).frame(width: 18)
                Text(command.title)
                Spacer()
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHighlighted ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear))
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }
}
