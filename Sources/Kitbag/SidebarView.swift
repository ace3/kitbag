// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import SwiftUI

/// The sidebar shows one top-level group at a time; the icons along the bottom switch between them.
/// A two-finger swipe slides to the next group, and the theme blends under the fingers.
struct SidebarView: View {
    let model: AppModel
    /// How far in from the window's corner the sidebar sits while it peeks.
    var windowInset = 0.0
    @AppStorage(SettingKey.themeTint) private var tint: ThemeTint = .window
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if !model.isFullScreen {
                    Color.clear.frame(width: Sidebar.trafficLightsWidth - 24)
                }
                SidebarToggle(model: model)
                    .opacity(model.fullScreenLightsY == nil ? 1 : 0)
                    .allowsHitTesting(model.fullScreenLightsY == nil)
                    .offset(x: -windowInset, y: -windowInset)
                Spacer()
            }
            .frame(height: Sidebar.titleBarRowHeight)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            pages
            SpaceBar(model: model)
        }
        .environment(\.colorScheme, model.spaceScheme(tint: tint) ?? systemScheme)
        .background(SwipeCatcher { event, inside in
            model.pager.handle(event, inside: inside, model: model)
        })
    }

    /// The current group's page, and its neighbor while one slides in. Both move as one strip.
    private var pages: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                ForEach(visiblePages, id: \.id) { page in
                    if let space = model.space(withID: page.id) {
                        SpacePage(model: model, space: space)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                            .offset(x: page.isCurrent ? 0 : model.pager.neighborSide * geometry.size.width)
                    }
                }
            }
            .offset(x: model.pager.offset)
            .onChange(of: geometry.size.width, initial: true) { model.pager.width = max(1, geometry.size.width) }
        }
        .clipped()
    }

    private var visiblePages: [(id: String, isCurrent: Bool)] {
        let currentID = model.pager.currentID(model: model)
        var pages = currentID.map { [(id: $0, isCurrent: true)] } ?? []
        if let id = model.pager.neighborID, id != currentID { pages.append((id: id, isCurrent: false)) }
        return pages
    }
}

private struct SpacePage: View {
    let model: AppModel
    let space: HostSpace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                Text(space.name)
                    .font(.headline)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                SearchButton { model.searchQuery = ""; model.isSearching = true }
                ForEach(PageGroup.allCases) { group in
                    SidebarSection(model: model, id: group.rawValue, title: group.rawValue) {
                        ForEach(group.pages) { page in
                            SidebarRow(title: page.title, symbol: page.symbol, detail: detail(page), isSelected: model.page == page) { model.page = page }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
    }

    private func detail(_ page: SidebarPage) -> String? {
        let count = switch page {
        case .hosts: model.hostCount(in: space)
        case .doctor: model.findings.count
        case .terminal: model.terminals.main.tabs.count
        case .tunnels: model.tunnels.openCount
        case .files: model.files.transfers.count { !$0.isOver } + model.files.jobs.count(where: \.isShown)
        default: 0
        }
        return count == 0 ? nil : "\(count)"
    }
}
