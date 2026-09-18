import SwiftUI
import UIKit

enum LibraryNavigationFocus: Hashable {
    case dock(Int)
    case card(String)
}

private enum OGTVDestination: Identifiable {
    case title(MediaItem), resume(MediaItem)
    var id: String {
        switch self { case .title(let item): return item.contentKey; case .resume(let item): return "resume:\(item.contentKey)" }
    }
}

struct OGTVRootView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var playbackLifecycle: PlaybackLifecycle
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var browsingFocusScope
    @State private var destination: OGTVDestination?
    @State private var selectedTab = 0
    @State private var showingSearch = false
    @State private var pendingSearchItem: MediaItem?
    @State private var lastMovieCard: String?
    @State private var lastSeriesCard: String?
    @State private var lastCollectionCard: String?
    @State private var returnToLibrary = 0
    @FocusState private var navigationFocus: LibraryNavigationFocus?

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            switch selectedTab {
            case 1:
                CatalogExperience(kind: "movie", open: { destination = .title($0) },
                    navigationFocus: $navigationFocus, lastFocusedCard: $lastMovieCard, returnRequest: returnToLibrary)
            case 2:
                CatalogExperience(kind: "tv", open: { destination = .title($0) },
                    navigationFocus: $navigationFocus, lastFocusedCard: $lastSeriesCard, returnRequest: returnToLibrary)
            case 3:
                CollectionsExperience(navigationFocus: $navigationFocus,
                    lastFocusedCard: $lastCollectionCard, returnRequest: returnToLibrary)
            default: HomeExperience(open: { destination = .title($0) }, resume: { destination = .resume($0) })
            }
            VStack {
                Spacer()
                bottomBar
            }
        }
        .onExitCommand {
            // Home needs this too: its hero/rails do not share the catalog's
            // focus binding. Back must explicitly request the visible dock.
            guard destination == nil, !showingSearch else { return }
            focusBottomBar(selectedTab)
        }
        .focusScope(browsingFocusScope)
        .onChange(of: navigationFocus) { _, target in
            if case .dock = target {
                Task { @MainActor in await Task.yield(); resetFocus(in: browsingFocusScope) }
            }
        }
        .task { await api.loadHome() }
        .overlay {
            if api.loading, api.home == nil {
                VStack(spacing: 18) { ProgressView().tint(OGTVTheme.accent); Text("Opening your library").font(.system(size: 24, weight: .medium, design: .serif)) }
                    .padding(36).ogtvGlass()
            } else if let message = api.error, api.home == nil {
                VStack(spacing: 20) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 40)).foregroundStyle(OGTVTheme.accent)
                    Text("Your library is taking a moment").font(.system(size: 28, weight: .semibold, design: .serif))
                    Text(message).font(.system(size: 17)).foregroundStyle(OGTVTheme.textSecondary).frame(maxWidth: 600)
                    Button("Try again") { Task { await api.loadHome() } }.buttonStyle(OGTVFocusStyle(prominent: true)).focusEffectDisabled()
                }.padding(40).ogtvGlass()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { playbackLifecycle.suspend() }
            if phase == .active {
                returnFromSleep()
                Task { await api.refreshLibrary() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            playbackLifecycle.becameInactive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            playbackLifecycle.suspend()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            returnFromSleep()
        }
        .fullScreenCover(item: $destination, onDismiss: {
            Task { @MainActor in
                await Task.yield()
                focusBottomBar(selectedTab)
            }
        }) { destination in
            switch destination {
            case .title(let item): DetailExperience(item: item, close: { self.destination = nil })
            case .resume(let item):
                DetailExperience(item: item, close: { self.destination = nil }, autoplay: true,
                    resumeEntry: api.latestWatchEntry.flatMap { entry in
                        (entry.parentContentKey ?? entry.contentKey) == (item.parentContentKey ?? item.contentKey) ? entry : nil
                    })
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            tab("house.fill", "Home", 0)
            tab("film", "Movies", 1)
            tab("tv", "Series", 2)
            tab("square.stack.fill", "Collections", 3)
            Button { showingSearch = true } label: { Label("Search", systemImage: "magnifyingglass") }
                .buttonStyle(OGTVFocusStyle())
                .focusEffectDisabled()
                .focused($navigationFocus, equals: .dock(4))
                .prefersDefaultFocus(navigationFocus == .dock(4), in: browsingFocusScope)
        }
        .padding(14)
        .ogtvGlass(cornerRadius: 24)
        .padding(.horizontal, 52)
        .padding(.bottom, 22)
        .focusSection()
        .onMoveCommand { direction in
            if direction == .up, (1...3).contains(selectedTab) {
                returnToLibrary += 1
            }
        }
        .sheet(isPresented: $showingSearch, onDismiss: {
            if let item = pendingSearchItem { destination = .title(item); pendingSearchItem = nil }
            else {
                Task { @MainActor in await Task.yield(); focusBottomBar(4) }
            }
        }) {
            NativeSearchExperience(open: { pendingSearchItem = $0; showingSearch = false })
                .environmentObject(api)
        }
    }

    private func tab(_ icon: String, _ title: String, _ index: Int) -> some View {
        Button { selectedTab = index } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 18, weight: .bold))
        }
        .buttonStyle(OGTVFocusStyle(prominent: selectedTab == index))
        .focusEffectDisabled()
        .focused($navigationFocus, equals: .dock(index))
        .prefersDefaultFocus(navigationFocus == .dock(index), in: browsingFocusScope)
    }

    private func focusBottomBar(_ index: Int) {
        navigationFocus = .dock(index)
        Task { @MainActor in await Task.yield(); resetFocus(in: browsingFocusScope) }
    }

    private func returnFromSleep() {
        guard playbackLifecycle.restoreForeground() else { return }
        destination = nil
        showingSearch = false
        selectedTab = 0
        navigationFocus = .dock(0)
    }
}

private struct HomeExperience: View {
    @EnvironmentObject private var api: APIClient
    let open: (MediaItem) -> Void
    let resume: (MediaItem) -> Void

    private var heroItem: MediaItem? { api.resumeWatchingItem ?? api.recommendationItems.first }
    private var heroArt: [String] {
        guard let item = heroItem else { return [] }
        return [item.backdrop, item.poster] + item.metadata.backdrops + item.metadata.images
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CinematicBackground(urls: heroArt, title: heroItem?.title ?? "OGTV")
            GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 38) {
                    header
                    hero.frame(minHeight: geometry.size.height * 0.55, alignment: .bottom)
                    if !api.previouslyWatchedItems.isEmpty { continueRail }
                    rail("Popular Today", api.recommendationItems)
                    if !api.theaterItems.isEmpty {
                        rail("Now Playing in Theaters", api.theaterItems)
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            SectionHeading(eyebrow: "ON THE BIG SCREEN", title: "Now Playing in Theaters")
                            if api.discoveryLoading { ProgressView().tint(OGTVTheme.accent) }
                            else if let message = api.theaterMessage {
                                Text(message).font(.system(size: 18)).foregroundStyle(OGTVTheme.textSecondary)
                            }
                        }
                    }
                    rail("New Episodes", api.episodeItems)
                    Spacer(minLength: 160)
                }
                .padding(.horizontal, 72)
                .padding(.top, 42)
            }
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("OGTV").font(.system(size: 18, weight: .black)).tracking(4).foregroundStyle(OGTVTheme.accent)
                Text("A private cinema. A living library.").font(.system(size: 22, weight: .medium, design: .serif)).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            if api.databaseTotals.all > 0 {
                Text("\(api.databaseTotals.all) TITLES").font(.system(size: 14, weight: .bold)).tracking(1.5).foregroundStyle(.white.opacity(0.58))
            }
            Button { Task { await api.refreshAllHomeSnapshots() } } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(OGTVFocusStyle())
                .focusEffectDisabled()
        }
    }

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 30) {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 18) {
                Text(api.resumeWatchingItem == nil ? "FEATURED TONIGHT" : "CONTINUE WATCHING")
                    .font(.system(size: 15, weight: .black)).tracking(2.8).foregroundStyle(OGTVTheme.accent)
                Text(heroItem?.title ?? "Welcome to OGTV")
                    .font(.system(size: 78, weight: .medium, design: .serif)).lineLimit(2).multilineTextAlignment(.trailing)
                if let item = heroItem {
                    HStack(spacing: 10) {
                        if let year = item.year { MetadataPill(text: String(year)) }
                        if !item.genres.isEmpty { MetadataPill(text: item.genres) }
                        if let rating = item.rating { MetadataPill(text: String(format: "★ %.1f", rating), tint: .yellow) }
                    }
                    Text(item.overview.isEmpty ? "Ready when you are." : item.overview)
                        .font(.system(size: 21)).foregroundStyle(.white.opacity(0.78)).lineLimit(2).multilineTextAlignment(.trailing).frame(maxWidth: 760, alignment: .trailing)
                    Button { if api.resumeWatchingItem == nil { open(item) } else { resume(item) } } label: { Label(api.resumeWatchingItem == nil ? "Enter the screening room" : "Continue your story", systemImage: api.resumeWatchingItem == nil ? "arrow.right" : "play.fill") }
                        .font(.system(size: 21, weight: .bold)).buttonStyle(OGTVFocusStyle(prominent: true)).focusEffectDisabled()
                }
            }
        }
        .frame(minHeight: 330, alignment: .bottom)
    }

    @ViewBuilder private func rail(_ title: String, _ items: [MediaItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeading(eyebrow: "DISCOVER", title: title, trailing: "\(items.count) TITLES")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 22) {
                        ForEach(items) { item in
                            HomeCard(item: item, open: { open(item) })
                        }
                    }
                    .padding(.vertical, 18)
                }
            }
        }
    }

    private var continueRail: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeading(eyebrow: "PICK UP WHERE YOU LEFT OFF", title: "Your viewing journal")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    ForEach(api.previouslyWatchedItems) { item in
                        Button { resume(item) } label: {
                            ZStack(alignment: .bottomLeading) {
                                OGTVArtwork(url: item.backdrop.isEmpty ? item.poster : item.backdrop, title: item.title)
                                LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
                                HStack(alignment: .bottom) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(item.title).font(.system(size: 25, weight: .semibold, design: .serif)).lineLimit(1)
                                        Text(item.kind == "tv" ? "Continue the series" : "Return to the film")
                                            .font(.system(size: 15)).foregroundStyle(.white.opacity(0.68))
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle.fill").font(.system(size: 35)).foregroundStyle(OGTVTheme.accent)
                                }.padding(22)
                            }
                            .frame(width: 400, height: 225).clipShape(RoundedRectangle(cornerRadius: 22))
                        }.buttonStyle(PosterFocusStyle()).focusEffectDisabled()
                    }
                }.padding(.vertical, 18)
            }
        }
    }
}

struct HomeCard: View {
    let item: MediaItem
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                OGTVArtwork(url: item.poster, title: item.title)
                    .frame(width: 215, height: 305)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .overlay(alignment: .bottomLeading) {
                        if item.positionSeconds > 0, item.durationSeconds > 0 {
                            ProgressView(value: min(item.positionSeconds / item.durationSeconds, 1))
                                .tint(OGTVTheme.accent).padding(10)
                        }
                    }
                Text(item.title).font(.system(size: 17, weight: .semibold)).lineLimit(1).frame(width: 215, alignment: .leading)
            }
        }
        .buttonStyle(PosterFocusStyle())
        .focusEffectDisabled()
    }
}

struct PosterFocusStyle: ButtonStyle {
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .focusEffectDisabled()
            .scaleEffect(focused ? 1.06 : 1)
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(focused ? OGTVTheme.accent : .clear, lineWidth: 2).padding(-5))
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.25) : .clear, radius: 18)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: focused)
    }
}
