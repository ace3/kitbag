// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import SwiftUI

/// A small bordered pill, the building block of card properties.
struct Chip<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.background.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.separator))
    }
}

extension View {
    /// Liquid Glass on macOS 26 and later (the regular material on macOS 15), or solid when Settings >
    /// Appearance > Interface style says so. `style` overrides the setting: board cards pass their own.
    func liquidGlass(
        in shape: some InsettableShape, interactive: Bool = false, tint: Color? = nil,
        isPressed: Bool = false, style: SurfaceStyle? = nil
    ) -> some View {
        modifier(GlassSurface(shape: shape, isInteractive: interactive, tint: tint, isPressed: isPressed, style: style))
    }

    /// A Liquid Glass capsule button on macOS 26 and later (`GlassCapsuleButtonStyle`), bordered before.
    /// Prominent, for a view's main action, makes the label bolder (and bordered-prominent before 26).
    /// Circle, for an icon-only label, makes it round.
    @ViewBuilder
    func glassButton(prominent: Bool = false, circle: Bool = false) -> some View {
        if #available(macOS 26, *) {
            buttonStyle(GlassCapsuleButtonStyle(prominent: prominent, isCircle: circle))
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }

    /// A menu shown as a glass button, like `glassButton()`.
    @ViewBuilder
    func glassMenu(prominent: Bool = false, circle: Bool = false) -> some View {
        if #available(macOS 26, *) {
            menuStyle(.button)
                .buttonStyle(GlassCapsuleButtonStyle(prominent: prominent, isCircle: circle))
                .menuIndicator(.hidden)
                .fixedSize()
        } else {
            menuStyle(.button)
                .buttonStyle(.bordered)
                .menuIndicator(.hidden)
                .fixedSize()
        }
    }
}

/// What `liquidGlass` puts behind a view: Liquid Glass, or solid like a solid board card (`CardSurface`):
/// the control background and a hairline around it, a little darker while pressed.
private struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let isInteractive: Bool
    let tint: Color?
    let isPressed: Bool
    /// `nil` follows Settings > Appearance > Interface style.
    let style: SurfaceStyle?
    @AppStorage(SettingKey.interfaceStyle) private var interfaceStyle: SurfaceStyle = .glass

    func body(content: Content) -> some View {
        switch style ?? interfaceStyle {
        case .glass:
            if #available(macOS 26, *) {
                content.glassEffect(Glass.regular.tint(tint).interactive(isInteractive), in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
        case .solid:
            // The hairline is the rim of a second fill, not a stroke: a cached window image
            // (`tools/snap.sh`) draws a stroked capsule's curves fainter than its straight runs.
            content
                .background(shape.inset(by: 1).fill(Color(nsColor: .controlBackgroundColor)))
                .background(shape.fill(.separator))
                .overlay {
                    if isPressed { shape.fill(Color.primary.opacity(0.08)) }
                }
        }
    }
}

/// A label on a capsule of Liquid Glass (the regular material before macOS 26), sized by the control
/// size. Icon-only labels come out round. The look of every glass button and glass menu in the app.
/// Prominent (a view's main action) is the same clear glass with a bolder label: no accent color.
struct GlassCapsule<Label: View>: View {
    var prominent = false
    var isPressed = false
    /// For icon-only labels: a circle as tall as the capsule would be.
    var isCircle = false
    @ViewBuilder let label: () -> Label
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    private var height: CGFloat {
        switch controlSize {
        case .mini, .small: 24
        case .large, .extraLarge: 34
        default: 28
        }
    }

    var body: some View {
        label()
            .font((controlSize == .large || controlSize == .extraLarge ? Font.body : .callout).weight(prominent ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(Color.primary)
            .padding(.horizontal, isCircle ? 0 : height * 0.42)
            .frame(minWidth: height, minHeight: height)
            // A circle is exactly as wide as it is tall, whatever the label measures.
            .frame(width: isCircle ? height : nil, height: isCircle ? height : nil)
            .contentShape(Capsule())
            .liquidGlass(in: Capsule(), interactive: true, isPressed: isPressed)
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(isPressed ? 0.97 : 1)
    }
}

/// Buttons as `GlassCapsule`s. Use `glassButton()`, which keeps bordered buttons before macOS 26.
struct GlassCapsuleButtonStyle: ButtonStyle {
    var prominent = false
    var isCircle = false

    func makeBody(configuration: Configuration) -> some View {
        GlassCapsule(prominent: prominent, isPressed: configuration.isPressed, isCircle: isCircle) { configuration.label }
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// A row of choices on a glass capsule, the chosen one on an accent thumb that slides between them:
/// the task panel's Details and History, the icon picker's Symbols and Emoji.
struct GlassTabs<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background {
                            if isSelected {
                                Capsule().fill(Color.accentColor).matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .liquidGlass(in: Capsule(), interactive: true)
        .accessibilityElement(children: .contain)
    }
}

/// A rounded Liquid Glass group, like the sidebar's controls.
struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A property line in the task panel: icon and name on the left, its control on the right.
struct PropertyRow<Control: View>: View {
    let title: String
    let symbol: String
    var icon: AnyView?
    var isLast = false
    var wraps = false
    @ViewBuilder let control: () -> Control

    init(
        _ title: String, symbol: String, icon: AnyView? = nil, isLast: Bool = false, wraps: Bool = false,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.title = title
        self.symbol = symbol
        self.icon = icon
        self.isLast = isLast
        self.wraps = wraps
        self.control = control
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon { icon } else { Image(systemName: symbol) }
            }
            .foregroundStyle(.secondary)
            .frame(width: 18)
            Text(title)
                .fixedSize(horizontal: wraps, vertical: false)
            Spacer(minLength: 8)
            control()
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize(horizontal: !wraps, vertical: true)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
        .overlay(alignment: .bottom) {
            if !isLast { Divider().padding(.leading, 38) }
        }
    }
}
