import DiskUsage
import SwiftUI

/// Eight colors that stay apart from their neighbors, also for color-blind people. The rest is gray.
enum RingColors {
    private static let light: [UInt32] = [0x257DE0, 0xF47230, 0x00B894, 0xF2A600, 0xEE7FAC, 0x008A17, 0x6A4CE2, 0xEC4647]
    private static let dark: [UInt32] = [0x338CED, 0xE76624, 0x00A888, 0xD28E05, 0xE24D8B, 0x0AAC23, 0x9887EF, 0xEB6263]
    static let count = light.count

    static func color(_ index: Int?, _ scheme: ColorScheme) -> Color {
        guard let index else { return scheme == .dark ? Color(white: 0.55) : Color(white: 0.62) }
        let value = (scheme == .dark ? dark : light)[index]
        return Color(.sRGB, red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// The open folder in the middle, and around it what it holds, ring by ring.
struct RingsView: View {
    let disk: DiskModel
    @Binding var highlighted: String?
    @ViewState private var hovered: Int?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let rings = disk.rings, segment = hovered.flatMap { id in rings.segments.first { $0.id == id } }
        GeometryReader { area in
            let shape = Shape(size: area.size, levels: rings.levels)
            ZStack {
                Canvas { context, _ in
                    for piece in rings.segments {
                        // Farther out is paler, so the rings stay apart.
                        let isLit = hovered == nil && highlighted == nil || hovered == piece.id || (hovered == nil && highlighted == key(piece))
                        context.fill(shape.path(piece), with: .color(RingColors.color(color(piece), scheme).opacity((1 - Double(piece.level) * 0.13) * (isLit ? 1 : 0.45))))
                    }
                }
                .accessibilityHidden(true)
                let text = middle(segment).frame(width: shape.hole * 1.7, height: shape.hole * 1.7).contentShape(Circle())
                if let parent = disk.open?.parent {
                    Button { disk.goUp() } label: { text }
                        .buttonStyle(.plain)
                        .help("Go up to “\(parent.name)”")
                        .accessibilityLabel("Go up to \(parent.name)")
                } else { text }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                var new: Rings.Segment?
                if case .active(let point) = phase { new = shape.segment(at: point, in: rings) }
                if hovered != new?.id { hovered = new?.id }
                let key = new.flatMap(key)
                if highlighted != key { highlighted = key }
            }
            .onTapGesture { point in
                guard let found = shape.segment(at: point, in: rings) else { return }
                hovered = nil
                highlighted = nil
                disk.enter(found.item?.folder ?? found.parent)
            }
        }
        .onChange(of: disk.open.map(ObjectIdentifier.init)) { hovered = nil }
    }

    /// The item of the open folder that a segment belongs to, as the list knows it.
    private func key(_ segment: Rings.Segment) -> String? { segment.branch.flatMap { disk.items.indices.contains($0) ? disk.items[$0].id : nil } }
    private func color(_ segment: Rings.Segment) -> Int? { segment.item?.isReal == false ? nil : key(segment).flatMap { disk.colors[$0] } }

    @ViewBuilder private func middle(_ segment: Rings.Segment?) -> some View {
        let whole = disk.open?.total.size ?? 0
        VStack(spacing: 3) {
            Text(segment.map { $0.item.map(DiskText.name) ?? "Smaller items" } ?? disk.open?.name ?? "").font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
            Text(DiskText.size(segment?.size ?? whole)).font(.title2.weight(.semibold)).minimumScaleFactor(0.6).lineLimit(1)
            Text(segment.map { DiskText.share($0.size, of: whole) } ?? (disk.open.map { "\($0.total.items.formatted()) items" } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private struct Shape {
        let center: CGPoint
        let hole: CGFloat
        let ring: CGFloat

        init(size: CGSize, levels: Int) {
            let radius = max(min(size.width, size.height) / 2 - 12, 40)
            center = CGPoint(x: size.width / 2, y: size.height / 2)
            hole = radius * 0.34
            ring = (radius - hole) / CGFloat(levels)
        }

        func path(_ segment: Rings.Segment) -> Path {
            let inner = hole + CGFloat(segment.level) * ring + 1, outer = inner + ring - 2
            let start = segment.start * 2 * .pi - .pi / 2, end = segment.end * 2 * .pi - .pi / 2
            // The same narrow gap at every radius, unless hardly anything would be left.
            func gap(_ radius: CGFloat) -> CGFloat { segment.end - segment.start > 0.9999 ? 0 : min(0.75 / radius, (end - start) / 4) }
            var path = Path()
            path.addArc(center: center, radius: outer, startAngle: .radians(start + gap(outer)), endAngle: .radians(end - gap(outer)), clockwise: false)
            path.addArc(center: center, radius: inner, startAngle: .radians(end - gap(inner)), endAngle: .radians(start + gap(inner)), clockwise: true)
            path.closeSubpath()
            return path
        }

        func segment(at point: CGPoint, in rings: Rings) -> Rings.Segment? {
            let x = point.x - center.x, y = point.y - center.y, distance = hypot(x, y)
            guard distance >= hole else { return nil }
            var angle = (atan2(y, x) + .pi / 2) / (2 * .pi)
            if angle < 0 { angle += 1 }
            return rings.segment(at: angle, level: Int((distance - hole) / ring))
        }
    }
}

enum DiskText {
    static func size(_ size: Int64) -> String { size.formatted(.byteCount(style: .file)) }

    static func share(_ part: Int64, of whole: Int64) -> String {
        guard whole > 0 else { return "" }
        let share = Double(part) / Double(whole)
        return share > 0 && share < 0.001 ? "<\(0.001.formatted(.percent.precision(.fractionLength(1))))" : share.formatted(.percent.precision(.fractionLength(share > 0 && share < 0.1 ? 1 : 0)))
    }

    static func name(_ item: Folder.Item) -> String {
        switch item.kind {
        case .folder, .file: item.name
        case .small(let count): count == 1 ? "1 small file" : "\(count.formatted()) small files"
        case .hidden: "macOS and hidden space"
        }
    }
}
