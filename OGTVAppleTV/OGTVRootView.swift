import SwiftUI
import UIKit

enum LibraryNavigationFocus: Hashable {
    case dock(Int)
    case card(String)
}

private enum OGTVDestination: Identifiable {
    case title(MediaItem), resume(MediaItem)
    var id: String {
        switch self {
        case .title(let item): return item.contentKey
        case .resume(let item): return "resume:\(item.contentKey)"
        }
    }
}

private enum DockSlot {
    static let home = 0
    static let movies = 1
    static let series = 2
    static let collections = 3
    static let myList = 4
    static let search = 5
    static let settings = 6
}

struct OGTVRootView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var playbackLifecycle: PlaybackLifecycle
    @EnvironmentObject private var watchlist: WatchlistStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var browsingFocusScope
    @State private var destination: OGTVDestination?
    @State private var selectedCollection: MovieGroup?
    @State private var selectedTab = DockSlot.home
    @State private var showingSearch = false
    @State private var showingSettings = false
    @State private var showingAmbient = false
    @State private var showingProfiles = false
    @State private var pendingSearchItem: MediaItem?
    @State private var lastMovieCard: String?
    @State private var lastSeriesCard: String?
    @State private var lastCollectionCard: String?
    @State private var lastMyListCard: String?
    @State private var returnToLibrary = 0
    @State private var homeTopRequest = 0
    @State private var searchSeed = ""
    @State private var recentTerms: [String] = []
    @FocusState private var navigationFocus: LibraryNavigationFocus?

    private var rootCoverVisible: Bool {
        destination != nil || showingSearch || showingSettings || showingAmbient || showingProfiles
    }

    private var ambientItems: [MediaItem] {
        var seen = Set<String>()
        return (api.recommendationItems + api.theaterItems + api.episodeItems).filter {
            !($0.backdrop.isEmpty && $0.poster.isEmpty) && seen.insert($0.contentKey).inserted
        }
    }

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            if api.home == nil {
                if api.loading || api.error == nil {
                    CinemaBootView(
                        title: "Opening your library",
                        subtitle: "Waking the projector and checking your catalog."
                    )
                    .ignoresSafeArea()
                    .transition(.opacity)
                } else if let message = api.error {
                    cinemaOfflineView(message)
                        .transition(.opacity)
                }
            } else if let collection = selectedCollection {
                CollectionWorldExperience(group: collection, close: {
                    selectedCollection = nil
                    Task { @MainActor in
                        await Task.yield()
                        focusHomeBar(DockSlot.collections)
                    }
                })
                .id(collection.id)
                .environmentObject(api)
                .transition(.opacity)
            } else {
                libraryRoot
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.45), value: api.home != nil)
        .task { await api.loadHome() }
        .onChange(of: api.activeProfile?.id, initial: true) { _, profileID in
            watchlist.activate(profileID: profileID)
            recentTerms = SearchQueryModel(profileID: profileID).recents
        }
        .onChange(of: api.home == nil) { _, isNil in
            guard !isNil else { return }
            Task { @MainActor in
                await Task.yield()
                resetFocus(in: browsingFocusScope)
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
                focusHomeBar(selectedTab)
            }
        }) { destination in
            switch destination {
            case .title(let item):
                DetailExperience(item: item, close: { self.destination = nil })
            case .resume(let item):
                DetailExperience(
                    item: item,
                    close: { self.destination = nil },
                    autoplay: true,
                    resumeEntry: api.latestWatchEntry.flatMap { entry in
                        (entry.parentContentKey ?? entry.contentKey) == (item.parentContentKey ?? item.contentKey) ? entry : nil
                    }
                )
            }
        }
        .fullScreenCover(isPresented: $showingSettings, onDismiss: {
            Task { @MainActor in
                await Task.yield()
                focusHomeBar(DockSlot.settings)
            }
        }) {
            ExperienceSettings(close: { showingSettings = false })
                .environmentObject(api)
                .environmentObject(watchlist)
        }
        .fullScreenCover(isPresented: $showingAmbient, onDismiss: {
            Task { @MainActor in
                await Task.yield()
                focusHomeBar(selectedTab)
            }
        }) {
            AmbientCinemaView(items: ambientItems, close: { showingAmbient = false })
                .environmentObject(api)
        }
        .fullScreenCover(isPresented: $showingProfiles, onDismiss: {
            Task { @MainActor in
                await Task.yield()
                focusHomeBar(selectedTab)
            }
        }) {
            ProfileSwitcherView(close: { showingProfiles = false })
                .environmentObject(api)
        }
    }

    private var libraryRoot: some View {
        ZStack {
            if [DockSlot.movies, DockSlot.series, DockSlot.myList].contains(selectedTab) {
                CinemaAtmosphereView(
                    palette: .brand,
                    style: .library,
                    intensity: 0.62,
                    active: !rootCoverVisible
                )
                .ignoresSafeArea()
            }
            VStack(spacing: 0) {
                // Keep the navigation chrome above content that extends into
                // the safe area (animated backdrop and focused shelf cards).
                homeBar
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
                    .background(OGTVTheme.background)
                    .zIndex(1)
                ZStack {
                    switch selectedTab {
                    case DockSlot.movies:
                        CatalogExperience(
                            kind: "movie",
                            open: { destination = .title($0) },
                            navigationFocus: $navigationFocus,
                            lastFocusedCard: $lastMovieCard,
                            returnRequest: returnToLibrary
                        )
                    case DockSlot.series:
                        CatalogExperience(
                            kind: "tv",
                            open: { destination = .title($0) },
                            navigationFocus: $navigationFocus,
                            lastFocusedCard: $lastSeriesCard,
                            returnRequest: returnToLibrary
                        )
                    case DockSlot.collections:
                        CollectionsExperience(
                            navigationFocus: $navigationFocus,
                            lastFocusedCard: $lastCollectionCard,
                            returnRequest: returnToLibrary,
                            active: !rootCoverVisible,
                            open: { group in
                                lastCollectionCard = "collection:\(group.id)"
                                navigationFocus = nil
                                selectedCollection = group
                            }
                        )
                    case DockSlot.myList:
                        MyListExperience(
                            open: { destination = .title($0) },
                            browse: {
                                selectedTab = DockSlot.movies
                                focusHomeBar(DockSlot.movies)
                            },
                            navigationFocus: $navigationFocus,
                            lastFocusedCard: $lastMyListCard,
                            returnRequest: returnToLibrary
                        )
                    default:
                        HomeExperience(
                            open: { destination = .title($0) },
                            resume: { destination = .resume($0) },
                            startAmbient: { showingAmbient = true },
                            openProfiles: { showingProfiles = true },
                            search: { term in searchSeed = term; showingSearch = true },
                            topRequest: homeTopRequest,
                            recentTerms: recentTerms,
                            active: !rootCoverVisible,
                            focusScope: browsingFocusScope,
                            prefersHeroFocus: navigationFocus == nil
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onExitCommand {
            // Home needs this too: its hero/rails do not share the catalog's
            // focus binding. Back must explicitly request the visible dock.
            guard destination == nil, !showingSearch, !showingSettings, !showingAmbient, !showingProfiles else { return }
            if selectedTab == DockSlot.home {
                navigationFocus = nil
                homeTopRequest += 1
            } else if case .dock = navigationFocus {
                // Back from a tab's contents returns to its bar; Back again
                // from any bar control actually changes the page to Home.
                selectedTab = DockSlot.home
                focusHomeBar(DockSlot.home)
            } else {
                focusHomeBar(selectedTab)
            }
        }
        .focusScope(browsingFocusScope)
        .onChange(of: navigationFocus) { _, target in
            if case .dock = target {
                Task { @MainActor in await Task.yield(); resetFocus(in: browsingFocusScope) }
            }
        }
    }

    private func cinemaOfflineView(_ message: String) -> some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            CinemaAtmosphereView(palette: .brand, style: .screening, intensity: 0.72)
                .ignoresSafeArea()
            VStack(spacing: 20) {
                CinemaOrb(size: 96)
                Text("THE PROJECTOR IS WAITING")
                    .font(.system(size: 13, weight: .black))
                    .tracking(3)
                    .foregroundStyle(OGTVTheme.accent)
                Text("Your library is taking a moment")
                    .font(.system(size: 40, weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.system(size: 19))
                    .foregroundStyle(OGTVTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 680)
                Button {
                    Task { await api.loadHome() }
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(OGTVFocusStyle(prominent: true))
                .focusEffectDisabled()
            }
            .padding(48)
            .ogtvGlass(cornerRadius: 34)
            .padding(60)
        }
        .onExitCommand { }
    }

    private var homeBar: some View {
        HStack(spacing: 10) {
            tab("house.fill", "Home", DockSlot.home)
            tab("film", "Movies", DockSlot.movies)
            tab("tv", "Series", DockSlot.series)
            tab("square.stack.3d.up.fill", "Collections", DockSlot.collections)
            tab("bookmark.fill", "My List", DockSlot.myList)
            Button { searchSeed = ""; showingSearch = true } label: {
                Label("Search", systemImage: "magnifyingglass")
                    .font(.system(size: 17, weight: .bold))
            }
            .buttonStyle(OGTVFocusStyle())
            .focusEffectDisabled()
            .focused($navigationFocus, equals: .dock(DockSlot.search))
            .prefersDefaultFocus(navigationFocus == .dock(DockSlot.search), in: browsingFocusScope)
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape.fill")
            }
            .buttonStyle(CinemaIconButtonStyle())
            .focusEffectDisabled()
            .focused($navigationFocus, equals: .dock(DockSlot.settings))
            .prefersDefaultFocus(navigationFocus == .dock(DockSlot.settings), in: browsingFocusScope)
            .accessibilityLabel(Text("Settings"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .ogtvGlass(cornerRadius: 28)
        .padding(.horizontal, 52)
        .padding(.top, 16)
        .focusSection()
        .onMoveCommand { direction in
            if direction == .down, (DockSlot.movies...DockSlot.myList).contains(selectedTab) {
                returnToLibrary += 1
            }
        }
        .fullScreenCover(isPresented: $showingSearch, onDismiss: {
            searchSeed = ""
            recentTerms = SearchQueryModel(profileID: api.activeProfile?.id).recents
            if let item = pendingSearchItem {
                destination = .title(item)
                pendingSearchItem = nil
            } else {
                Task { @MainActor in await Task.yield(); focusHomeBar(DockSlot.search) }
            }
        }) {
            NativeSearchExperience(
                profileID: api.activeProfile?.id,
                initialQuery: searchSeed,
                open: { pendingSearchItem = $0; showingSearch = false }
            )
            .environmentObject(api)
        }
    }

    private func tab(_ icon: String, _ title: String, _ index: Int) -> some View {
        Button { selectedTab = index } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                if index == DockSlot.myList, watchlist.count > 0 {
                    Text("\(watchlist.count)")
                        .font(.system(size: 12, weight: .black))
                        .foregroundStyle(selectedTab == index ? Color.black.opacity(0.75) : Color.white.opacity(0.86))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            selectedTab == index ? Color.black.opacity(0.14) : Color.white.opacity(0.12),
                            in: Capsule()
                        )
                }
            }
        }
        .buttonStyle(OGTVFocusStyle(prominent: selectedTab == index))
        .focusEffectDisabled()
        .focused($navigationFocus, equals: .dock(index))
        .prefersDefaultFocus(navigationFocus == .dock(index), in: browsingFocusScope)
    }

    private func focusHomeBar(_ index: Int) {
        navigationFocus = .dock(index)
        Task { @MainActor in await Task.yield(); resetFocus(in: browsingFocusScope) }
    }

    private func returnFromSleep() {
        guard playbackLifecycle.restoreForeground() else { return }
        destination = nil
        selectedCollection = nil
        showingSearch = false
        showingSettings = false
        showingAmbient = false
        showingProfiles = false
        selectedTab = DockSlot.home
        navigationFocus = .dock(DockSlot.home)
    }
}

// MARK: - Home

private enum HeroControl: Hashable {
    case primary, secondary, next
}

private struct HomeExperience: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var watchlist: WatchlistStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("ogtv.hero.rotate") private var heroRotates = true
    let open: (MediaItem) -> Void
    let resume: (MediaItem) -> Void
    let startAmbient: () -> Void
    let openProfiles: () -> Void
    let search: (String) -> Void
    let topRequest: Int
    let recentTerms: [String]
    let active: Bool
    let focusScope: Namespace.ID
    let prefersHeroFocus: Bool

    @State private var heroIndex = 0
    @State private var heroHasFocus = false
    @FocusState private var heroControl: HeroControl?

    private var heroItems: [MediaItem] {
        var seen = Set<String>()
        var result: [MediaItem] = []
        if let resumeItem = api.resumeWatchingItem, seen.insert(resumeItem.contentKey).inserted {
            result.append(resumeItem)
        }
        for item in api.recommendationItems + api.theaterItems where seen.insert(item.contentKey).inserted {
            result.append(item)
            if result.count >= 6 { break }
        }
        return result
    }

    private var currentHeroIndex: Int {
        heroItems.isEmpty ? 0 : min(heroIndex, heroItems.count - 1)
    }

    private var heroItem: MediaItem? {
        heroItems.isEmpty ? nil : heroItems[currentHeroIndex]
    }

    private var heroArt: [String] {
        guard let item = heroItem else { return [] }
        return [item.backdrop, item.poster] + item.metadata.backdrops + item.metadata.images
    }

    private var rotationTaskID: String {
        "\(heroItems.map(\.contentKey).joined(separator: "|"))|\(active)|\(heroRotates)|\(reduceMotion)"
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CinematicBackground(
                urls: heroArt,
                title: heroItem?.title ?? "OGTV",
                style: .ambient,
                active: active
            )
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 38) {
                        header.id("home-top")
                        hero.frame(minHeight: geometry.size.height * 0.56, alignment: .bottom)
                        if !api.previouslyWatchedItems.isEmpty { continueRail }
                        if !api.recommendationItems.isEmpty { topTenRail }
                        if !watchlist.saved.isEmpty {
                            rail("My List", eyebrow: "SAVED FOR LATER", items: watchlist.items)
                        }
                        theaterShelf
                        episodeShelf
                        recentSearches
                        Spacer(minLength: 170)
                    }
                    .padding(.horizontal, 72)
                    .padding(.top, 42)
                }
                .onChange(of: topRequest) { _, _ in
                    withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("home-top", anchor: .top) }
                    Task { @MainActor in await Task.yield(); heroControl = .primary }
                }
                .onChange(of: heroControl) { _, control in
                    if control != nil {
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("home-top", anchor: .top) }
                    }
                }
                }
            }
        }
        .onChange(of: heroControl) { _, newValue in
            heroHasFocus = newValue != nil
        }
        .task(id: rotationTaskID) {
            if heroIndex >= heroItems.count { heroIndex = 0 }
            guard heroItems.count > 1, active, heroRotates, !reduceMotion else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                } catch {
                    return
                }
                guard !heroHasFocus, heroItems.count > 1 else { continue }
                advanceHero()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text("OGTV")
                        .font(.system(size: 24, weight: .black))
                        .tracking(5)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [OGTVTheme.accentSoft, OGTVTheme.accent, OGTVTheme.secondary],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    Text("NEXT")
                        .font(.system(size: 11, weight: .black))
                        .tracking(2)
                        .foregroundStyle(Color.black.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(OGTVTheme.accent, in: Capsule())
                }
                Text("A private cinema. A living library.")
                    .font(.system(size: 19, weight: .medium, design: .serif))
                    .foregroundStyle(.white.opacity(0.72))
            }
            Spacer()
            if api.databaseTotals.all > 0 {
                Label("\(api.databaseTotals.all) TITLES", systemImage: "square.stack.3d.up.fill")
                    .font(.system(size: 14, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(.white.opacity(0.62))
            }
            Button { openProfiles() } label: {
                HStack(spacing: 9) {
                    ProfileAvatar(profile: api.activeProfile, size: 30)
                    Text(api.activeProfile?.name ?? "Profiles")
                        .font(.system(size: 17, weight: .bold))
                        .lineLimit(1)
                }
            }
            .buttonStyle(CinemaChipStyle())
            .focusEffectDisabled()
            .accessibilityLabel(Text("Switch profile"))
            Button { startAmbient() } label: {
                Image(systemName: "sparkles.tv")
            }
            .buttonStyle(CinemaIconButtonStyle())
            .focusEffectDisabled()
            .accessibilityLabel(Text("Start ambient mode"))
            Button {
                Task { await api.refreshAllHomeSnapshots() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(CinemaIconButtonStyle())
            .focusEffectDisabled()
            .disabled(api.feedLoading)
            .opacity(api.feedLoading ? 0.55 : 1)
            .accessibilityLabel(Text("Refresh home"))
        }
    }

    private var hero: some View {
        VStack(alignment: .trailing, spacing: 16) {
            ZStack(alignment: .bottomTrailing) {
                if let item = heroItem {
                    heroContent(item)
                        .id(item.contentKey)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 16)),
                            removal: .opacity
                        ))
                } else {
                    VStack(alignment: .trailing, spacing: 30) {
                        Text("A PRIVATE CINEMA")
                            .font(.system(size: 15, weight: .black))
                            .tracking(2.8)
                            .foregroundStyle(OGTVTheme.accent)
                        Text("Welcome to OGTV")
                            .font(.system(size: 78, weight: .medium, design: .serif))
                            .multilineTextAlignment(.trailing)
                        Text("Your library, your films, your series. Press Up to open the shelves.")
                            .font(.system(size: 21))
                            .foregroundStyle(.white.opacity(0.72))
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 700, alignment: .trailing)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.55), value: heroItem?.contentKey)

            if heroItems.count > 1 {
                heroPager
            }
        }
        .frame(maxWidth: .infinity, minHeight: 340, alignment: .bottomTrailing)
    }

    @ViewBuilder
    private func heroContent(_ item: MediaItem) -> some View {
        let isResume = api.resumeWatchingItem?.contentKey == item.contentKey
        let saved = watchlist.contains(item)
        let progress: Double = item.durationSeconds > 0 && item.positionSeconds > 0
            ? min(max(item.positionSeconds / item.durationSeconds, 0), 1)
            : 0
        VStack(alignment: .trailing, spacing: 17) {
            HStack(spacing: 10) {
                Text(isResume ? "CONTINUE WATCHING" : "FEATURED TONIGHT")
                    .font(.system(size: 15, weight: .black))
                    .tracking(2.8)
                    .foregroundStyle(OGTVTheme.accent)
                if isResume {
                    Text("·")
                        .foregroundStyle(OGTVTheme.accent.opacity(0.6))
                    Text("PROGRESS")
                        .font(.system(size: 12, weight: .black))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            Text(item.title)
                .font(.system(size: 80, weight: .medium, design: .serif))
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .shadow(color: .black.opacity(0.45), radius: 22, y: 8)
            heroFacts(item)
            Text(item.overview.isEmpty ? "Ready when you are." : item.overview)
                .font(.system(size: 21))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(3)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 780, alignment: .trailing)
            if isResume, progress > 0 {
                VStack(alignment: .trailing, spacing: 7) {
                    CinemaProgressBar(value: progress, height: 6, tint: OGTVTheme.accent)
                        .frame(width: 430)
                    Text(heroProgressLabel(item, progress: progress))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))
                }
            }
            HStack(spacing: 14) {
                Button {
                    if isResume { resume(item) } else { open(item) }
                } label: {
                    Label(isResume ? "Continue your story" : "Enter the screening room", systemImage: isResume ? "play.fill" : "arrow.right")
                }
                .buttonStyle(OGTVFocusStyle(prominent: true))
                .focusEffectDisabled()
                .focused($heroControl, equals: .primary)
                .prefersDefaultFocus(prefersHeroFocus, in: focusScope)

                Button {
                    if isResume {
                        open(item)
                    } else {
                        watchlist.toggle(item)
                    }
                } label: {
                    Label(
                        isResume ? "Details" : (saved ? "In My List" : "Add to My List"),
                        systemImage: isResume ? "info.circle" : (saved ? "bookmark.fill" : "bookmark")
                    )
                }
                .buttonStyle(OGTVFocusStyle())
                .focusEffectDisabled()
                .focused($heroControl, equals: .secondary)
            }
        }
        .frame(maxWidth: 920, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func heroFacts(_ item: MediaItem) -> some View {
        let genres = splitGenres(item.genres)
        HStack(spacing: 10) {
            if let year = item.year { MetadataPill(text: String(year)) }
            if let rating = item.rating {
                MetadataPill(text: String(format: "%.1f", rating), tint: OGTVTheme.gold, systemImage: "star.fill")
            }
            ForEach(Array(genres.prefix(2)), id: \.self) { genre in
                MetadataPill(text: genre)
            }
            if !item.runtime.isEmpty { MetadataPill(text: item.runtime) }
        }
    }

    private var heroPager: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                ForEach(heroItems.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == currentHeroIndex ? OGTVTheme.accent : Color.white.opacity(0.24))
                        .frame(width: index == currentHeroIndex ? 26 : 8, height: 8)
                }
            }
            .animation(.spring(response: 0.30, dampingFraction: 0.80), value: currentHeroIndex)
            Button { advanceHero() } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(CinemaIconButtonStyle(compact: true))
            .focusEffectDisabled()
            .focused($heroControl, equals: .next)
            .accessibilityLabel(Text("Next featured title"))
        }
    }

    private func advanceHero() {
        guard heroItems.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.65)) {
            heroIndex = (currentHeroIndex + 1) % heroItems.count
        }
    }

    private func heroProgressLabel(_ item: MediaItem, progress: Double) -> String {
        let percent = Int((progress * 100).rounded())
        let remaining = max(0, item.durationSeconds - item.positionSeconds)
        let minutes = Int(remaining / 60)
        if minutes >= 60 {
            return "\(percent)% watched · \(minutes / 60)h \(minutes % 60)m left"
        }
        return "\(percent)% watched · \(max(1, minutes))m left"
    }

    private var continueRail: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(
                eyebrow: "PICK UP WHERE YOU LEFT OFF",
                title: "Your viewing journal",
                trailing: "\(api.previouslyWatchedItems.count) TITLES"
            )
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 24) {
                    ForEach(api.previouslyWatchedItems) { item in
                        ContinueWatchingCard(
                            item: item,
                            resume: { resume(item) },
                            remove: { removeFromJournal(item) }
                        )
                    }
                }
                .padding(.vertical, 18)
            }
            .contentMargins(.horizontal, 28, for: .scrollContent)
            .padding(.horizontal, -28)
        }
    }

    private func removeFromJournal(_ item: MediaItem) {
        api.hidePreviouslyWatched(item)
        Task { @MainActor in
            await Task.yield()
            if api.previouslyWatchedItems.isEmpty, heroControl == nil {
                heroControl = .primary
            }
        }
    }

    private var topTenRail: some View {
        let items = Array(api.recommendationItems.prefix(10))
        return VStack(alignment: .leading, spacing: 14) {
            SectionHeading(
                eyebrow: "DISCOVER",
                title: "Popular Today",
                trailing: items.isEmpty ? nil : "TOP \(items.count)"
            )
            if !items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 24) {
                        ForEach(Array(items.enumerated()), id: \.offset) { pair in
                            RankedHomeCard(item: pair.element, rank: pair.offset + 1, open: { open(pair.element) })
                        }
                    }
                    .padding(.vertical, 18)
                }
                .contentMargins(.horizontal, 28, for: .scrollContent)
                .padding(.horizontal, -28)
            }
        }
    }

    @ViewBuilder
    private var theaterShelf: some View {
        if !api.theaterItems.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeading(
                    eyebrow: "ON THE BIG SCREEN",
                    title: "Now Playing in Theaters",
                    trailing: "\(api.theaterItems.count) TITLES"
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 24) {
                        ForEach(api.theaterItems) { item in
                            WideHomeCard(item: item, open: { open(item) })
                        }
                    }
                    .padding(.vertical, 18)
                }
                .contentMargins(.horizontal, 28, for: .scrollContent)
                .padding(.horizontal, -28)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeading(eyebrow: "ON THE BIG SCREEN", title: "Now Playing in Theaters")
                if api.discoveryLoading {
                    HStack(spacing: 14) {
                        ProgressView().tint(OGTVTheme.accent)
                        Text("Checking the theater snapshot…")
                            .font(.system(size: 18))
                            .foregroundStyle(OGTVTheme.textSecondary)
                    }
                } else if let message = api.theaterMessage {
                    Text(message)
                        .font(.system(size: 18))
                        .foregroundStyle(OGTVTheme.textSecondary)
                }
            }
        }
    }

    // Keep snapshot ordering by first appearance, but group releases by series.
    private var episodeGroups: [[MediaItem]] {
        var groups: [[MediaItem]] = []
        var indices: [String: Int] = [:]
        for item in api.episodeItems {
            let key = item.parentContentKey ?? item.contentKey
            if let index = indices[key] {
                if !groups[index].contains(where: { $0.season == item.season && $0.episode == item.episode }) {
                    groups[index].append(item)
                }
            } else {
                indices[key] = groups.count
                groups.append([item])
            }
        }
        return groups
    }

    @ViewBuilder
    private var episodeShelf: some View {
        if !api.episodeItems.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeading(
                    eyebrow: "JUST IN",
                    title: "New Episodes",
                    trailing: "\(api.episodeItems.count) EPISODES"
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 22) {
                        ForEach(Array(episodeGroups.enumerated()), id: \.offset) { _, group in
                            let item = group[0]
                            EpisodeHomeCard(item: item, releases: group, open: { open(item) })
                        }
                    }
                    .padding(.vertical, 18)
                }
                .contentMargins(.horizontal, 28, for: .scrollContent)
                .padding(.horizontal, -28)
            }
        }
    }

    private var recentSearches: some View {
        let terms = recentTerms
        return Group {
            if !terms.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeading(eyebrow: "YOUR ACTIVITY", title: "Recently Searched")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(terms, id: \.self) { term in
                                Button { search(term) } label: {
                                    Label(term, systemImage: "magnifyingglass")
                                }
                                .buttonStyle(OGTVFocusStyle())
                                .focusEffectDisabled()
                            }
                        }
                        .padding(.vertical, 20)
                    }
                    .contentMargins(.horizontal, 28, for: .scrollContent)
                    .padding(.horizontal, -28)
                }
            }
        }
    }

    @ViewBuilder
    private func rail(_ title: String, eyebrow: String, items: [MediaItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeading(eyebrow: eyebrow, title: title, trailing: "\(items.count) TITLES")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 22) {
                        ForEach(items) { item in
                            HomeCard(item: item, open: { open(item) })
                        }
                    }
                    .padding(.vertical, 18)
                }
                .contentMargins(.horizontal, 28, for: .scrollContent)
                .padding(.horizontal, -28)
            }
        }
    }
}

// MARK: - Home cards

private struct ContinueWatchingCard: View {
    let item: MediaItem
    let resume: () -> Void
    let remove: () -> Void

    private var progress: Double {
        guard item.durationSeconds > 0 else { return 0 }
        return min(max(item.positionSeconds / item.durationSeconds, 0), 1)
    }

    private var subtitle: String {
        if item.kind == "tv", let season = item.lastSeason, let episode = item.lastEpisode {
            return "Continue the series · S\(season) E\(episode)"
        }
        return item.kind == "tv" ? "Continue the series" : "Return to the film"
    }

    private var progressLabel: String {
        guard progress > 0 else { return "Saved position" }
        let remaining = max(0, item.durationSeconds - item.positionSeconds)
        let minutes = Int(remaining / 60)
        let left = minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m left" : "\(max(1, minutes))m left"
        return "\(Int((progress * 100).rounded()))% · \(left)"
    }

    var body: some View {
        Button(action: resume) {
            ZStack(alignment: .bottomLeading) {
                OGTVArtwork(url: item.backdrop.isEmpty ? item.poster : item.backdrop, title: item.title)
                LinearGradient(colors: [.clear, .black.opacity(0.34), .black.opacity(0.94)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 10) {
                    Spacer(minLength: 0)
                    HStack(alignment: .bottom, spacing: 16) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.title)
                                .font(.system(size: 26, weight: .semibold, design: .serif))
                                .lineLimit(1)
                            Text(subtitle)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(OGTVTheme.accent)
                            .shadow(color: OGTVTheme.accent.opacity(0.45), radius: 12)
                    }
                    if progress > 0 {
                        CinemaProgressBar(value: progress, height: 5, tint: OGTVTheme.accent)
                        Text(progressLabel)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.64))
                    }
                }
                .padding(22)
            }
            .frame(width: 430, height: 242)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            }
        }
        .buttonStyle(PosterFocusStyle(cornerRadius: 24))
        .focusEffectDisabled()
        .contextMenu {
            Button("Remove from Continue Watching", role: .destructive, action: remove)
        }
    }
}

struct HomeCard: View {
    let item: MediaItem
    let open: () -> Void
    var posterWidth: CGFloat = 215

    private var posterHeight: CGFloat { (posterWidth * 305 / 215).rounded() }
    private var titleSize: CGFloat { posterWidth >= 240 ? 20 : 17 }
    private var metaSize: CGFloat { posterWidth >= 240 ? 15 : 13 }
    private var ratingSize: CGFloat { posterWidth >= 240 ? 15 : 13 }
    private var ratingIconSize: CGFloat { posterWidth >= 240 ? 13 : 11 }

    private var progress: Double {
        guard item.durationSeconds > 0, item.positionSeconds > 0 else { return 0 }
        return min(max(item.positionSeconds / item.durationSeconds, 0), 1)
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 9) {
                ZStack(alignment: .bottomLeading) {
                    OGTVArtwork(url: item.poster, title: item.title)
                        .frame(width: posterWidth, height: posterHeight)
                    LinearGradient(colors: [.clear, .black.opacity(0.70)], startPoint: .center, endPoint: .bottom)
                    if progress > 0 {
                        CinemaProgressBar(value: progress, height: 5, tint: OGTVTheme.accent)
                            .padding(.horizontal, 13)
                            .padding(.bottom, 12)
                    }
                    if let rating = item.rating, rating > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill").font(.system(size: ratingIconSize, weight: .bold))
                            Text(String(format: "%.1f", rating)).font(.system(size: ratingSize, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.64), in: Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
                .frame(width: posterWidth, height: posterHeight)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                }
                Text(item.title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .lineLimit(1)
                    .frame(width: posterWidth, alignment: .leading)
                HStack(spacing: 6) {
                    if let year = item.year { Text(String(year)) }
                    if item.year != nil { Text("·") }
                    Text(item.kind == "tv" ? "Series" : "Film")
                    if !item.runtime.isEmpty {
                        Text("·")
                        Text(item.runtime)
                    }
                }
                .font(.system(size: metaSize, weight: .medium))
                .foregroundStyle(OGTVTheme.textTertiary)
                .lineLimit(1)
                .frame(width: posterWidth, alignment: .leading)
            }
        }
        .buttonStyle(PosterFocusStyle(cornerRadius: 18))
        .focusEffectDisabled()
    }
}

private struct RankedHomeCard: View {
    let item: MediaItem
    let rank: Int
    let open: () -> Void

    var body: some View {
        HomeCard(item: item, open: open)
            .overlay(alignment: .topLeading) {
                Text("#\(rank)")
                    .font(.system(size: 17, weight: .black))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(OGTVTheme.accent, in: Capsule())
                    .padding(9)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Rank \(rank)")
            }
    }
}

private struct WideHomeCard: View {
    let item: MediaItem
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            ZStack(alignment: .bottomLeading) {
                OGTVArtwork(url: item.backdrop.isEmpty ? item.poster : item.backdrop, title: item.title)
                    .frame(width: 430, height: 242)
                LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 25, weight: .semibold, design: .serif))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        if let year = item.year { Text(String(year)) }
                        if let rating = item.rating { Text(String(format: "★ %.1f", rating)).foregroundStyle(OGTVTheme.gold) }
                        if let genre = splitGenres(item.genres).first { Text(genre) }
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(1)
                }
                .padding(22)
            }
            .frame(width: 430, height: 242)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            }
        }
        .buttonStyle(PosterFocusStyle(cornerRadius: 22))
        .focusEffectDisabled()
    }
}

private struct EpisodeHomeCard: View {
    let item: MediaItem
    let releases: [MediaItem]
    let open: () -> Void

    private var episodeLabel: String {
        releases.count == 1 ? "1 NEW EPISODE" : "\(releases.count) NEW EPISODES"
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    OGTVArtwork(url: item.backdrop.isEmpty ? item.poster : item.backdrop, title: item.title)
                        .frame(width: 380, height: 214)
                    LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(episodeLabel.uppercased())
                            .font(.system(size: 12, weight: .black))
                            .tracking(1.7)
                            .foregroundStyle(OGTVTheme.accent)
                        Text(item.title)
                            .font(.system(size: 22, weight: .semibold, design: .serif))
                            .lineLimit(1)
                    }
                    .padding(18)
                }
                .frame(width: 380, height: 214)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                }
            }
        }
        .buttonStyle(PosterFocusStyle(cornerRadius: 20))
        .focusEffectDisabled()
    }
}

struct PosterMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var posterMotionActive: Bool {
        get { self[PosterMotionKey.self] }
        set { self[PosterMotionKey.self] = newValue }
    }
}

struct PosterFocusStyle: ButtonStyle {
    var cornerRadius: CGFloat = 20
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.posterMotionActive, focused)
            .focusEffectDisabled()
            // The ring is wider than the card and is drawn before the scale
            // effect, so it scales with the card and stays clear of the poster and text.
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius + 10, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: focused
                                ? [OGTVTheme.accentSoft, OGTVTheme.accent, OGTVTheme.secondary]
                                : [Color.clear, Color.clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: focused ? 4 : 0
                    )
                    .padding(-10)
            }
            .scaleEffect(configuration.isPressed ? 0.98 : (focused ? 1.04 : 1))
            .shadow(color: focused ? OGTVTheme.accent.opacity(0.32) : .clear, radius: 22, y: 10)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .offset(y: focused ? -4 : 0)
            .animation(.spring(response: 0.26, dampingFraction: 0.78), value: focused)
    }
}

// MARK: - Ambient mode

private struct AmbientCinemaView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let items: [MediaItem]
    let close: () -> Void
    @State private var index = 0

    private var usable: [MediaItem] {
        items.filter { !($0.backdrop.isEmpty && $0.poster.isEmpty) }
    }

    private var item: MediaItem? {
        usable.isEmpty ? nil : usable[index % usable.count]
    }

    private var art: [String] {
        guard let item else { return [] }
        return [item.backdrop, item.poster] + item.metadata.backdrops + item.metadata.images
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CinematicBackground(
                urls: art,
                title: item?.title ?? "OGTV Ambient",
                style: .screening,
                active: true
            )
            LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 22) {
                Spacer()
                HStack(alignment: .bottom, spacing: 30) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("OGTV AMBIENT")
                            .font(.system(size: 13, weight: .black))
                            .tracking(3)
                            .foregroundStyle(OGTVTheme.accent)
                        Text(item?.title ?? "Your cinema, in motion.")
                            .font(.system(size: 68, weight: .medium, design: .serif))
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                        if let item {
                            HStack(spacing: 10) {
                                if let year = item.year { MetadataPill(text: String(year)) }
                                if let rating = item.rating {
                                    MetadataPill(text: String(format: "%.1f", rating), tint: OGTVTheme.gold, systemImage: "star.fill")
                                }
                                if !item.genres.isEmpty { MetadataPill(text: splitGenres(item.genres).prefix(2).joined(separator: " · ")) }
                            }
                            if !item.overview.isEmpty {
                                Text(item.overview)
                                    .font(.system(size: 20))
                                    .foregroundStyle(.white.opacity(0.76))
                                    .lineLimit(2)
                                    .frame(maxWidth: 900, alignment: .leading)
                            }
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(context.date, style: .time)
                                .font(.system(size: 58, weight: .light, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                        }
                        Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.70))
                    }
                }
                HStack(spacing: 14) {
                    if usable.count > 1 {
                        Button { advance() } label: {
                            Label("Next backdrop", systemImage: "arrow.right")
                        }
                        .buttonStyle(OGTVFocusStyle())
                        .focusEffectDisabled()
                    }
                    Button("Exit ambient") { close() }
                        .buttonStyle(OGTVFocusStyle(prominent: true))
                        .focusEffectDisabled()
                    Spacer()
                    Text("Press Menu to leave ambient mode")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .padding(.horizontal, 72)
            .padding(.bottom, 60)
        }
        .ignoresSafeArea()
        .onExitCommand(perform: close)
        .task(id: usable.count) {
            guard usable.count > 1, !reduceMotion else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(14))
                } catch {
                    return
                }
                advance()
            }
        }
    }

    private func advance() {
        guard usable.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.9)) {
            index = (index + 1) % usable.count
        }
    }
}

private func splitGenres(_ raw: String) -> [String] {
    raw.split(whereSeparator: { $0 == "," || $0 == "|" || $0 == "/" })
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}
