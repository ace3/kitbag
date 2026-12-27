// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import AppKit
import SwiftUI

/// The glass capsule under the traffic lights in full screen, while the menu bar shows them. The buttons
/// are AppKit's, in a window above this one (`TrafficLights`).
struct FullScreenLights: View {
    let y: CGFloat
    private static let height = 32.0
    private static let leading = 10.0

    var body: some View {
        Color.clear
            .frame(width: (TrafficLights.fullScreenX - Self.leading) * 2 + TrafficLights.spacing * 2, height: Self.height)
            .liquidGlass(in: Capsule())
            .padding(.leading, Self.leading)
            .padding(.top, y - Self.height / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The hidden sidebar, slid in over the page while the pointer is on it, with the traffic lights and
/// its own sidebar button. Leaving it slides it out.
struct PeekingSidebar: View {
    let model: AppModel
    let width: CGFloat
    let cornerRadius: Double
    let isDocking: Bool
    let dismiss: () -> Void
    private static let inset = 4.0
    @ViewState private var leaveTask: Task<Void, Never>?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isDocking ? 0 : max(10, cornerRadius), style: .continuous)
        let inset = isDocking ? 0 : Self.inset
        SidebarView(model: model, windowInset: inset)
            .frame(width: width)
            .background { WindowBackground(model: model).clipShape(shape) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.separator.opacity(isDocking ? 0 : 0.7), lineWidth: 0.5))
            .shadow(color: .black.opacity(isDocking ? 0 : 0.25), radius: 18, y: 6)
            .padding(inset)
            .onHover { inside in
                leaveTask?.cancel()
                guard !inside else { return }
                // A short grace period, so crossing the gap to a popover or menu doesn't close it.
                leaveTask = Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled { dismiss() }
                }
            }
    }
}

enum Sidebar {
    static let defaultWidth = 250.0
    /// Wide enough for long names, never so wide it crowds the board.
    static let widths = 210.0...320.0
    /// Room for the traffic lights at the top left of the window.
    static let trafficLightsWidth = TrafficLights.center.x + TrafficLights.spacing * 2 + 7 + 12
    /// The row at the top of the sidebar that the traffic lights and the sidebar button share.
    static let titleBarRowHeight = TrafficLights.center.y * 2
}

/// The sidebar's material with the current project's theme over it, behind the whole window. Empty
/// parts of it (the frame around the page) drag the window, as a title bar would.
struct WindowBackground: View {
    let model: AppModel
    @AppStorage(SettingKey.themeTint) private var tint: ThemeTint = .window
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        ZStack {
            SidebarMaterial()
            if tint != .off {
                PagerBackground(model: model, isWash: false)
            }
        }
        .environment(\.colorScheme, model.spaceScheme(tint: tint) ?? systemScheme)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .allowsWindowActivationEvents(true)
    }
}

/// Drags a side column's inner edge (the sidebar's, the task panel's) to resize it. A thin line shows
/// where to grab while the pointer is on it or a drag is under way.
struct ResizeHandle: View {
    /// How wide the area that takes the drag is; the line runs down its middle.
    static let hitWidth: CGFloat = 9
    @Binding var width: Double
    let widths: ClosedRange<Double>
    /// The column's edge the handle sits on: dragging away from the column widens it.
    var edge: HorizontalEdge = .trailing
    /// Keeps the line on the straight part of the page's edge, clear of its rounded corners.
    var verticalInset: CGFloat = 12
    @ViewState private var startWidth: Double?
    @ViewState private var isHovered = false

    var body: some View {
        let isActive = isHovered || startWidth != nil
        ZStack {
            Capsule()
                .fill(startWidth != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary.opacity(0.6)))
                .frame(width: 2)
                .padding(.vertical, max(12, verticalInset))
                .opacity(isActive ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: isActive)
        }
        .frame(width: Self.hitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize)
        .onHover { isHovered = $0 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = startWidth ?? width.clamped(to: widths)
                    startWidth = start
                    let delta = edge == .trailing ? value.translation.width : -value.translation.width
                    width = (start + delta).clamped(to: widths)
                }
                .onEnded { _ in startWidth = nil }
        )
        .help(edge == .trailing ? "Drag to resize the sidebar" : "Drag to resize the panel")
    }
}

/// Shows or hides the sidebar (⌃⌘S).
struct SidebarToggle: View {
    let model: AppModel

    var body: some View {
        Button {
            model.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
        }
        .glassButton(circle: true)
        .controlSize(.small)
        .focusEffectDisabled()
        .focusable(false)
        .help(model.isSidebarVisible ? "Hide Sidebar (⌃⌘S)" : "Show Sidebar (⌃⌘S)")
    }
}

/// The translucent material AppKit uses behind sidebars.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
