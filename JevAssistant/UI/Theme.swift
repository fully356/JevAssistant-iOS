import SwiftUI

/// Shared visual language. Kept in one file so the panels read as one system:
/// the danger colour ramp, the card surface, and the small label style are used
/// identically in the analysis panel, the knowledge screens, and the keyboard.
enum Theme {

    // MARK: - Danger ramp

    /// The 1–9 danger score mapped onto a colour ramp. Deliberately goes
    /// green → amber → orange → red → deep red so the level is legible at a
    /// glance without reading the number.
    static func danger(_ score: Double) -> Color {
        switch score {
        case ..<2.5: return Color(red: 0.20, green: 0.72, blue: 0.42)
        case ..<4.5: return Color(red: 0.85, green: 0.72, blue: 0.18)
        case ..<6.5: return Color(red: 0.93, green: 0.55, blue: 0.15)
        case ..<8.5: return Color(red: 0.87, green: 0.28, blue: 0.24)
        default: return Color(red: 0.62, green: 0.12, blue: 0.18)
        }
    }

    static func danger(_ band: String) -> Color {
        switch band {
        case "green": return danger(1)
        case "yellow": return danger(3)
        case "orange": return danger(5.5)
        case "red": return danger(7)
        default: return danger(9)
        }
    }

    // MARK: - Surfaces

    static let cardRadius: CGFloat = 16

    static let cardBackground = Color(.secondarySystemGroupedBackground)
    static let pageBackground = Color(.systemGroupedBackground)
}

/// A titled section card used across the app.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    var accent: Color = .accentColor
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 6) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Spacer(minLength: 0)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// A small pill, used for tags and confidence values.
struct Pill: View {
    var text: String
    var color: Color = Color(.secondaryLabel)

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

/// Empty-state placeholder, used by the knowledge screens.
struct EmptyHint: View {
    var systemImage: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
