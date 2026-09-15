import SwiftUI

enum OGTVTheme {
    static let background = Color(red: 4 / 255, green: 7 / 255, blue: 12 / 255)
    static let panel = Color.white.opacity(0.075)
    static let panelStrong = Color.black.opacity(0.34)
    static let textSecondary = Color.white.opacity(0.68)
    static let accent = Color(red: 74 / 255, green: 218 / 255, blue: 238 / 255)
    static let success = Color(red: 72 / 255, green: 225 / 255, blue: 142 / 255)
    static let warning = Color(red: 1, green: 0.68, blue: 0.24)
}

struct OGTVFocusStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.black : Color.white)
            .padding(.horizontal, 24)
            .frame(minHeight: 58)
            .background(
                prominent
                    ? OGTVTheme.accent.opacity(focused ? 1 : 0.88)
                    : Color.white.opacity(focused ? 0.19 : 0.075),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(focused ? OGTVTheme.accent : Color.white.opacity(0.10), lineWidth: focused ? 3 : 1)
            }
            .scaleEffect(focused ? 1.055 : 1)
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.32) : .clear, radius: 18, y: 7)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.78), value: focused)
    }
}

struct GlassPanel: ViewModifier {
    var cornerRadius: CGFloat = 26

    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background(OGTVTheme.panelStrong, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.13), lineWidth: 1)
            }
    }
}

extension View {
    func ogtvGlass(cornerRadius: CGFloat = 26) -> some View {
        modifier(GlassPanel(cornerRadius: cornerRadius))
    }
}

struct MetadataPill: View {
    let text: String
    var tint: Color = .white

    var body: some View {
        Text(text)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint.opacity(0.92))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.24), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
    }
}

struct SectionHeading: View {
    let eyebrow: String
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(eyebrow.uppercased())
                    .font(.system(size: 13, weight: .black))
                    .tracking(2.2)
                    .foregroundStyle(OGTVTheme.accent)
                Text(title)
                    .font(.system(size: 34, weight: .bold, design: .serif))
            }
            Spacer()
            if let trailing {
                Text(trailing.uppercased())
                    .font(.system(size: 14, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(OGTVTheme.textSecondary)
            }
        }
    }
}
