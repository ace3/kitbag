// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import SwiftUI

/// A sidebar line with an icon, a title, and an optional trailing detail. The open one sits on a pill.
struct SidebarRow: View {
    let title: String
    let symbol: String
    var detail: String?
    /// Colors the icon, for labels.
    var tint: Color?
    let isSelected: Bool
    let action: () -> Void
    @ViewState private var isHovered = false

    /// A tap target with a button's accessibility, not a `Button`: a button brings its own keyboard
    /// focus view and focus ring, about 80 KB a row, and the sidebar rebuilds its rows on every
    /// project switch. (⌘1 to ⌘4 and the Go menu reach the same places from the keyboard.)
    var body: some View {
        label
            .onTapGesture(perform: action)
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, action)
    }

    private var label: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: tint == nil ? 13 : 8))
                .frame(width: 18)
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? (isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background {
            // The selected row sits on glass, like the sidebar's other controls.
            if isSelected {
                Color.clear.liquidGlass(in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isHovered ? Color.primary.opacity(0.07) : .clear)
            }
        }
        .contentShape(Rectangle())
    }
}

struct SearchButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The same shape as the selected sidebar row, so the two line up.
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .frame(width: 18)
                Text("Search")
                Spacer(minLength: 8)
                Text("⌘K")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(shape)
            .liquidGlass(in: shape, interactive: true)
        }
        .buttonStyle(.plain)
        .help("Search hosts and commands (⌘K)")
    }
}

/// The theme of the current project blended toward the neighbor. Its own view, so a scroll event
/// redraws only this and the pages.
struct PagerBackground: View {
    let model: AppModel
    let isWash: Bool

    var body: some View {
        let pager = model.pager
        ThemeBackground(
            theme: SpaceTheme(pager.currentID(model: model).flatMap(model.space(withID:))),
            other: pager.neighborID.flatMap(model.space(withID:)).map(SpaceTheme.init),
            progress: pager.progress,
            isWash: isWash
        )
    }
}

/// A sidebar section whose title folds it open and closed, like Arc's folders. Folded sections are
/// remembered by name for every project.
struct SidebarSection<Content: View>: View {
    let model: AppModel
    let id: String
    let title: String
    @ViewBuilder let content: () -> Content
    @AppStorage(SettingKey.foldedSidebarSections) private var folded = ""

    private var isFolded: Bool {
        folded.split(separator: ",").contains { $0 == id }
    }

    var body: some View {
        Button {
            var names = Set(folded.split(separator: ",").map(String.init))
            if isFolded { names.remove(id) } else { names.insert(id) }
            withAnimation(.snappy(duration: 0.2)) { folded = names.sorted().joined(separator: ",") }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isFolded ? 0 : 90))
                Spacer()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isFolded ? "Show \(title)" : "Hide \(title)")
        if !isFolded {
            content()
        }
    }
}
