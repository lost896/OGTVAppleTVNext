import SwiftUI

enum OGTVTheme {
    static let background = Color(red: 3 / 255, green: 6 / 255, blue: 11 / 255)
    static let backgroundLifted = Color(red: 8 / 255, green: 15 / 255, blue: 26 / 255)
    static let panel = Color.white.opacity(0.07)
    static let panelStrong = Color.black.opacity(0.40)
    static let textSecondary = Color.white.opacity(0.68)
    static let textTertiary = Color.white.opacity(0.63)
    static let accent = Color(red: 74 / 255, green: 218 / 255, blue: 238 / 255)
    static let accentSoft = Color(red: 170 / 255, green: 242 / 255, blue: 252 / 255)
    static let secondary = Color(red: 138 / 255, green: 124 / 255, blue: 255 / 255)
    static let gold = Color(red: 1.0, green: 0.76, blue: 0.42)
    static let success = Color(red: 72 / 255, green: 225 / 255, blue: 142 / 255)
    static let warning = Color(red: 1, green: 0.68, blue: 0.24)
    static let danger = Color(red: 1.0, green: 0.38, blue: 0.44)
}

// PlainButtonStyle on tvOS can still supply a system focus plate.
// These rows already draw their own focus border in the label.
struct OGTVRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .focusEffectDisabled()
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(
                        focused ? OGTVTheme.accent : Color.clear,
                        lineWidth: focused ? 2.5 : 0
                    )
            }
            .brightness(configuration.isPressed ? -0.10 : 0)
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.28) : .clear, radius: 18, y: 4)
            .scaleEffect(focused ? 1.012 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.80), value: focused)
    }
}

struct OGTVFocusStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.black.opacity(0.92) : Color.white)
            .padding(.horizontal, 24)
            .frame(minHeight: 58)
            .background(
                LinearGradient(
                    colors: prominent
                        ? (focused
                            ? [OGTVTheme.accentSoft, OGTVTheme.accent]
                            : [OGTVTheme.accent, OGTVTheme.accent.opacity(0.84)])
                        : [Color.white.opacity(focused ? 0.20 : 0.075), Color.white.opacity(focused ? 0.11 : 0.045)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: focused
                                ? [Color.white.opacity(0.92), OGTVTheme.accent.opacity(0.55)]
                                : [Color.white.opacity(0.16), Color.white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: focused ? 2.5 : 1
                    )
            }
            .scaleEffect(configuration.isPressed ? 0.985 : (focused ? 1.055 : 1))
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.38) : .clear, radius: 22, y: 8)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.78), value: focused)
            .focusEffectDisabled()
    }
}

struct CinemaIconButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let side: CGFloat = compact ? 46 : 58
        return configuration.label
            .font(.system(size: compact ? 16 : 20, weight: .bold))
            .foregroundStyle(focused ? Color.black.opacity(0.92) : Color.white.opacity(0.92))
            .frame(width: side, height: side)
            .background(focused ? OGTVTheme.accent : Color.white.opacity(0.075), in: Circle())
            .overlay {
                Circle().stroke(
                    focused ? OGTVTheme.accentSoft : Color.white.opacity(0.14),
                    lineWidth: focused ? 2.5 : 1
                )
            }
            .scaleEffect(configuration.isPressed ? 0.94 : (focused ? 1.10 : 1))
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.42) : .clear, radius: 18, y: 5)
            .animation(.spring(response: 0.24, dampingFraction: 0.76), value: focused)
            .focusEffectDisabled()
    }
}

struct CinemaChipStyle: ButtonStyle {
    var selected = false
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(selected ? Color.black.opacity(0.9) : Color.white.opacity(0.86))
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .background(
                selected ? OGTVTheme.accent : Color.white.opacity(focused ? 0.20 : 0.07),
                in: Capsule()
            )
            .overlay {
                Capsule().stroke(
                    focused ? OGTVTheme.accentSoft : (selected ? Color.clear : Color.white.opacity(0.12)),
                    lineWidth: focused ? 2.5 : 1
                )
            }
            .scaleEffect(configuration.isPressed ? 0.97 : (focused ? 1.07 : 1))
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.38) : .clear, radius: 14, y: 4)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: focused)
            .focusEffectDisabled()
    }
}

struct GlassPanel: ViewModifier {
    var cornerRadius: CGFloat = 26

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.10), Color.black.opacity(0.34)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.22), Color.white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .shadow(color: .black.opacity(0.30), radius: 24, y: 12)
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
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 16, weight: .bold))
            }
            Text(text)
        }
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(tint.opacity(0.94))
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.30), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
    }
}

struct SectionHeading: View {
    let eyebrow: String
    let title: String
    var trailing: String? = nil
    var titleSize: CGFloat = 40

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(eyebrow.uppercased())
                    .font(.system(size: 16, weight: .black))
                    .tracking(2.2)
                    .foregroundStyle(OGTVTheme.accent)
                Text(title)
                    .font(.system(size: titleSize, weight: .bold, design: .serif))
            }
            Spacer()
            if let trailing {
                Text(trailing.uppercased())
                    .font(.system(size: 17, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(OGTVTheme.textSecondary)
            }
        }
    }
}

struct CinemaProgressBar: View {
    var value: Double
    var height: CGFloat = 5
    var tint: Color = OGTVTheme.accent

    var body: some View {
        let fraction: CGFloat = value.isFinite ? CGFloat(min(max(value, 0), 1)) : 0
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [tint, OGTVTheme.accentSoft],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(0, geometry.size.width * fraction))
            }
        }
        .frame(height: height)
    }
}

// MARK: - Settings

private struct SettingsCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let content: Content

    init(eyebrow: String, title: String, @ViewBuilder content: () -> Content) {
        self.eyebrow = eyebrow
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(eyebrow.uppercased())
                    .font(.system(size: 12, weight: .black))
                    .tracking(2.2)
                    .foregroundStyle(OGTVTheme.accent)
                Text(title)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
            }
            content
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ogtvGlass(cornerRadius: 28)
    }
}

private struct CinemaToggleRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 20, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 15))
                        .foregroundStyle(OGTVTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? OGTVTheme.accent : Color.white.opacity(0.16))
                        .frame(width: 64, height: 36)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 28, height: 28)
                        .padding(4)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.80), value: isOn)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(OGTVRowButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(isOn ? "On" : "Off"))
    }
}

private struct SettingsValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(OGTVTheme.textSecondary)
            Spacer(minLength: 16)
            Text(value)
                .font(.system(size: 17, weight: .semibold))
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 4)
    }
}

struct ExperienceSettings: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var watchlist: WatchlistStore
    let close: () -> Void

    @AppStorage("ogtv.effects.level") private var effectsLevel = "cinematic"
    @AppStorage("ogtv.background.motion") private var backgroundMotion = true
    @AppStorage("ogtv.background.interval") private var backdropInterval = 40.0
    @AppStorage("ogtv.hero.rotate") private var heroRotate = true
    @AppStorage("ogtv.subtitles.enabled") private var captions = false
    @AppStorage("ogtv.subtitle.scale") private var subtitleScale = 1.0
    @AppStorage("ogtv.upnext.autoplay") private var autoplayNext = true
    @AppStorage("ogtv.upnext.seconds") private var nextSeconds = 5.0

    @State private var statusMessage: String?
    @State private var statusTask: Task<Void, Never>?
    @State private var showingProfiles = false

    private var effectsLabel: String {
        switch effectsLevel {
        case "balanced": return "Balanced"
        case "off": return "Off"
        default: return "Cinematic"
        }
    }

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            CinemaAtmosphereView(palette: .brand, style: .library, intensity: 0.62)
                .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    header
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 26, alignment: .top),
                            GridItem(.flexible(), spacing: 26, alignment: .top)
                        ],
                        alignment: .leading,
                        spacing: 26
                    ) {
                        profileCard
                        playbackCard
                        atmosphereCard
                        dataCard
                        aboutCard
                    }
                    Text("Press Back or Menu to return.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(OGTVTheme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 72)
                .padding(.top, 54)
                .padding(.bottom, 40)
            }
        }
        .fullScreenCover(isPresented: $showingProfiles) {
            ProfileSwitcherView(close: { showingProfiles = false })
                .environmentObject(api)
        }
        .onExitCommand(perform: close)
        .onDisappear { statusTask?.cancel() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                Text("SETTINGS")
                    .font(.system(size: 14, weight: .black))
                    .tracking(3)
                    .foregroundStyle(OGTVTheme.accent)
                Text("Shape your cinema.")
                    .font(.system(size: 56, weight: .medium, design: .serif))
                Text("Playback, subtitles, mood and GPU effects. Every choice is remembered on this Apple TV.")
                    .font(.system(size: 21))
                    .foregroundStyle(OGTVTheme.textSecondary)
            }
            Spacer()
            Button("Done") { close() }
                .buttonStyle(OGTVFocusStyle(prominent: true))
                .focusEffectDisabled()
        }
    }

    private var profileCard: some View {
        SettingsCard(eyebrow: "PROFILES", title: "Who is watching?") {
            HStack(spacing: 18) {
                ProfileAvatar(profile: api.activeProfile, size: 74)
                VStack(alignment: .leading, spacing: 5) {
                    Text(api.activeProfile?.name ?? "Shared history")
                        .font(.system(size: 24, weight: .semibold, design: .serif))
                    Text(api.activeProfile == nil
                         ? "Pick a profile to keep watch history, My List and search recents separate."
                         : "Watch history, continue watching, My List and search recents stay with this profile.")
                        .font(.system(size: 15))
                        .foregroundStyle(OGTVTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                showingProfiles = true
            } label: {
                Label("Switch profile", systemImage: "person.2.fill")
                    .font(.system(size: 19, weight: .bold))
            }
            .buttonStyle(OGTVFocusStyle(prominent: true))
            .focusEffectDisabled()
        }
    }

    private var playbackCard: some View {
        SettingsCard(eyebrow: "PLAYBACK", title: "Your screening") {
            CinemaToggleRow(
                title: "Play next episode automatically",
                detail: "Roll into the next chapter after a finished episode.",
                isOn: $autoplayNext
            )
            if autoplayNext {
                HStack(spacing: 12) {
                    Text("Countdown")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(OGTVTheme.textSecondary)
                    Spacer()
                    optionButton("3s", selected: nextSeconds == 3) { nextSeconds = 3 }
                    optionButton("5s", selected: nextSeconds == 5) { nextSeconds = 5 }
                    optionButton("8s", selected: nextSeconds == 8) { nextSeconds = 8 }
                }
            }
            CinemaToggleRow(
                title: "Start with English subtitles",
                detail: "New playback sessions begin with captions on. Each title remembers its own switch.",
                isOn: $captions
            )
            HStack(spacing: 12) {
                Text("Subtitle size")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(OGTVTheme.textSecondary)
                Spacer()
                optionButton("Standard", selected: subtitleScale <= 1.05) { subtitleScale = 1.0 }
                optionButton("Large", selected: subtitleScale > 1.05 && subtitleScale < 1.40) { subtitleScale = 1.25 }
                optionButton("Huge", selected: subtitleScale >= 1.40) { subtitleScale = 1.5 }
            }
        }
    }

    private var atmosphereCard: some View {
        SettingsCard(eyebrow: "ATMOSPHERE & GPU", title: "The room around the story") {
            Text("Cinematic uses the Apple TV GPU for flowing light, lens glow, dust and film grain tuned to each title's artwork.")
                .font(.system(size: 15))
                .foregroundStyle(OGTVTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                optionButton("Cinematic", selected: effectsLevel == "cinematic") { effectsLevel = "cinematic" }
                optionButton("Balanced", selected: effectsLevel == "balanced") { effectsLevel = "balanced" }
                optionButton("Off", selected: effectsLevel == "off") { effectsLevel = "off" }
            }
            CinemaToggleRow(
                title: "Gentle background pan and zoom",
                detail: "Slow artwork drift behind menus and details. Reduce Motion always overrides this.",
                isOn: $backgroundMotion
            )
            CinemaToggleRow(
                title: "Rotate the featured shelf",
                detail: "Let the Home hero move through several featured titles.",
                isOn: $heroRotate
            )
            HStack(spacing: 12) {
                Text("Backdrop changes")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(OGTVTheme.textSecondary)
                Spacer()
                optionButton("Slow", selected: backdropInterval <= 45) { backdropInterval = 40 }
                optionButton("Very slow", selected: backdropInterval > 45 && backdropInterval < 75) { backdropInterval = 60 }
                optionButton("Quiet", selected: backdropInterval >= 75) { backdropInterval = 90 }
            }
        }
    }

    private var dataCard: some View {
        SettingsCard(eyebrow: "DATA & STORAGE", title: "Local to this Apple TV") {
            actionRow(
                title: "Clear artwork cache",
                detail: "Posters and backdrops download again when needed."
            ) {
                OGTVArtworkPipeline.shared.clearCaches()
                flash("Artwork cache cleared.")
            }
            actionRow(
                title: watchlist.count == 0 ? "Clear My List" : "Clear My List (\(watchlist.count))",
                detail: "Removes saved titles from this device. Your server library is not touched."
            ) {
                let count = watchlist.count
                watchlist.removeAll()
                flash(count > 0 ? "Removed \(count) saved titles." : "My List is already empty.")
            }
            if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(OGTVTheme.success)
                    .transition(.opacity)
            }
        }
    }

    private var aboutCard: some View {
        SettingsCard(eyebrow: "ABOUT", title: "OGTV Next 2.0") {
            SettingsValueRow(label: "Library", value: api.databaseTotals.all > 0 ? "\(api.databaseTotals.all) titles" : "Loading…")
            SettingsValueRow(label: "Server", value: api.serverLabel)
            SettingsValueRow(label: "Profile", value: api.activeProfile?.name ?? "Shared history")
            SettingsValueRow(label: "GPU effects", value: effectsLabel)
            SettingsValueRow(label: "My List", value: "\(watchlist.count) saved")
            SettingsValueRow(label: "Playback", value: "Native tvOS player · HLS")
        }
    }

    private func optionButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(CinemaChipStyle(selected: selected))
            .focusEffectDisabled()
    }

    private func actionRow(title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 20, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 15))
                        .foregroundStyle(OGTVTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(OGTVTheme.accent)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(OGTVRowButtonStyle())
        .focusEffectDisabled()
    }

    private func flash(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) { statusMessage = message }
        statusTask?.cancel()
        statusTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { statusMessage = nil }
        }
    }
}
