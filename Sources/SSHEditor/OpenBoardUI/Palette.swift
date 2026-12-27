// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import SwiftUI

/// Color tokens stored with projects and labels. Unknown tokens fall back to gray.
enum Palette {
    static let tokens = ["indigo", "blue", "teal", "green", "yellow", "orange", "red", "pink", "purple", "gray"]

    static func color(_ token: String) -> Color {
        switch token {
        case "indigo": .indigo
        case "blue": .blue
        case "teal": .teal
        case "green": .green
        case "yellow": .yellow
        case "orange": .orange
        case "red": .red
        case "pink": .pink
        case "purple": .purple
        default: .gray
        }
    }
}

enum ProjectIcons {
    /// A project icon is an SF Symbol name or a single emoji.
    static func isEmoji(_ icon: String) -> Bool {
        guard let first = icon.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && first.value > 0x7F)
    }
}

/// A project icon on its own: the SF Symbol, or the emoji.
struct ProjectGlyph: View {
    let icon: String
    var size: CGFloat = 12

    var body: some View {
        if icon.isEmpty {
            // No icon (removed with the picker's trash): a dot, like Arc's spaces without one.
            Circle().frame(width: size * 0.6, height: size * 0.6)
        } else if ProjectIcons.isEmoji(icon) {
            Text(icon).font(.system(size: size * 1.15))
        } else {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
        }
    }
}

struct ProjectTile: View {
    let icon: String
    var size: CGFloat = 20

    /// The project's symbol or emoji on its own, no colored tile behind it.
    var body: some View {
        Group {
            if ProjectIcons.isEmoji(icon) {
                Text(icon)
                    .font(.system(size: size * 0.7))
            } else {
                // No icon shows a folder here; the bottom bar shows a dot instead (`ProjectGlyph`).
                Image(systemName: icon.isEmpty ? "folder.fill" : icon)
                    .font(.system(size: size * 0.62, weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
