import SwiftUI

struct ProfileAvatar: View {
    let profile: OGTVProfile?
    var size: CGFloat = 64

    private var initials: String {
        let name = profile?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = name.split(whereSeparator: { $0.isWhitespace })
        let letters = parts.prefix(2).compactMap { $0.first }.map(String.init).joined()
        return (letters.isEmpty ? "?" : letters).uppercased()
    }

    private var colors: [Color] {
        let palettes: [[Color]] = [
            [OGTVTheme.accent, OGTVTheme.secondary],
            [Color(red: 1.0, green: 0.42, blue: 0.52), OGTVTheme.gold],
            [OGTVTheme.success, OGTVTheme.accent],
            [OGTVTheme.secondary, Color(red: 1.0, green: 0.45, blue: 0.70)],
            [OGTVTheme.gold, Color(red: 0.93, green: 0.32, blue: 0.38)],
            [Color(red: 0.35, green: 0.55, blue: 1.0), OGTVTheme.accentSoft]
        ]
        let seed = (profile?.id.unicodeScalars.reduce(0) { $0 + Int($1.value) } ?? 0) % palettes.count
        return palettes[seed]
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle()
                .stroke(Color.white.opacity(0.24), lineWidth: max(1, size * 0.022))
            Text(initials)
                .font(.system(size: size * 0.36, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.32), radius: size * 0.06, y: size * 0.02)
        }
        .frame(width: size, height: size)
    }
}

struct ProfileSwitcherView: View {
    @EnvironmentObject private var api: APIClient
    let close: () -> Void

    @FocusState private var focusedProfileID: String?

    private let columns = [GridItem(.adaptive(minimum: 310), spacing: 28)]

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            CinemaAtmosphereView(palette: .brand, style: .library, intensity: 0.70)
                .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 34) {
                    header
                    if let profilesError = api.profilesError { messageBanner(profilesError) }

                    if api.profiles.isEmpty {
                        if api.profilesLoading {
                            loadingCard
                        } else {
                            emptyCard
                        }
                    } else {
                        LazyVGrid(columns: columns, spacing: 30) {
                            ForEach(api.profiles) { profile in
                                profileCard(profile)
                                    .focused($focusedProfileID, equals: profile.id)
                            }
                        }
                    }
                    Spacer(minLength: 40)
                }
                .padding(.horizontal, 80)
                .padding(.top, 62)
                .padding(.bottom, 48)
            }
        }
        .onExitCommand(perform: close)
        .task {
            await Task.yield()
            focusedProfileID = api.activeProfile?.id ?? api.profiles.first?.id
            await api.loadProfiles()
            await Task.yield()
            if let focusedProfileID, api.profiles.contains(where: { $0.id == focusedProfileID }) {
                return
            }
            focusedProfileID = api.activeProfile?.id ?? api.profiles.first?.id
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                Text("WHO'S WATCHING?")
                    .font(.system(size: 15, weight: .black))
                    .tracking(3)
                    .foregroundStyle(OGTVTheme.accent)
                Text("Choose your profile.")
                    .font(.system(size: 60, weight: .medium, design: .serif))
                Text("Watch progress, continue watching, My List and search recents stay separate for each profile.")
                    .font(.system(size: 22))
                    .foregroundStyle(OGTVTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 20)
            Button("Done") { close() }
                .buttonStyle(OGTVFocusStyle(prominent: true))
                .focusEffectDisabled()
        }
    }

    private func messageBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(OGTVTheme.warning)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var loadingCard: some View {
        VStack(spacing: 20) {
            CinemaOrb(size: 86)
            Text("Finding your profiles")
                .font(.system(size: 32, weight: .semibold, design: .serif))
            Text("Asking the OGTV server who watches here.")
                .font(.system(size: 19))
                .foregroundStyle(OGTVTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
        .ogtvGlass(cornerRadius: 30)
    }

    private var emptyCard: some View {
        VStack(spacing: 20) {
            CinemaOrb(size: 86)
            Text("No profiles found")
                .font(.system(size: 34, weight: .semibold, design: .serif))
            Text("The server did not return a profile list. You can keep using shared history, or try again.")
                .font(.system(size: 20))
                .foregroundStyle(OGTVTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 720)
            Button("Try again") {
                Task { await api.loadProfiles() }
            }
            .buttonStyle(OGTVFocusStyle(prominent: true))
            .focusEffectDisabled()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
        .padding(.horizontal, 32)
        .ogtvGlass(cornerRadius: 30)
    }

    private func profileCard(_ profile: OGTVProfile) -> some View {
        let isCurrent = api.activeProfile?.id == profile.id
        return Button {
            choose(profile)
        } label: {
            VStack(spacing: 18) {
                ProfileAvatar(profile: profile, size: 134)
                Text(profile.name)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(isCurrent ? "WATCHING NOW" : "SWITCH TO PROFILE")
                    .font(.system(size: 13, weight: .black))
                    .tracking(2)
                    .foregroundStyle(isCurrent ? OGTVTheme.accent : OGTVTheme.textSecondary)
                if isCurrent {
                    Label("Current profile", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(OGTVTheme.accent)
                } else {
                    Text("Press Select to switch")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(OGTVTheme.textTertiary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, minHeight: 312)
            .background(
                LinearGradient(
                    colors: isCurrent
                        ? [OGTVTheme.accent.opacity(0.16), Color.white.opacity(0.05)]
                        : [Color.white.opacity(0.08), Color.white.opacity(0.035)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 30, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(isCurrent ? OGTVTheme.accent.opacity(0.55) : Color.white.opacity(0.10), lineWidth: isCurrent ? 1.5 : 1)
            }
        }
        .buttonStyle(ProfileCardFocusStyle())
        .focusEffectDisabled()
    }

    private func choose(_ profile: OGTVProfile) {
        if api.activeProfile?.id != profile.id {
            api.selectProfile(profile)
        }
        close()
    }
}

private struct ProfileCardFocusStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : (focused ? 1.05 : 1))
            .overlay {
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: focused
                                ? [OGTVTheme.accentSoft, OGTVTheme.accent, OGTVTheme.secondary]
                                : [Color.clear, Color.clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: focused ? 3 : 0
                    )
                    .padding(-5)
            }
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.34) : .clear, radius: 24, y: 10)
            .brightness(configuration.isPressed ? -0.10 : 0)
            .animation(.spring(response: 0.26, dampingFraction: 0.80), value: focused)
            .focusEffectDisabled()
    }
}
