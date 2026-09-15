import SwiftUI
import AVKit
import OSLog
import UIKit

private let cyan = Color(red: 54/255, green: 208/255, blue: 236/255)
private let libraryCardWidth: CGFloat = 280
private let libraryPosterHeight: CGFloat = 395
private let playbackLogger = Logger(subsystem: "com.lost896.OGTVAppleTV.v11", category: "Playback")
private let artworkLogger = Logger(subsystem: "com.lost896.OGTVAppleTV.v11", category: "Artwork")

@MainActor
private final class ArtworkLoader: ObservableObject {
    private static let imageCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 600
        cache.totalCostLimit = 180 * 1024 * 1024
        return cache
    }()
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 512 * 1024 * 1024,
            diskPath: "ogtv-artwork"
        )
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 25
        return URLSession(configuration: configuration)
    }()

    @Published private(set) var image: UIImage?
    @Published private(set) var failureMessage: String?
    private var requestedURL: URL?

    func load(_ url: URL?) async {
        guard let url else {
            image = nil
            failureMessage = "Invalid artwork URL"
            return
        }
        if requestedURL == url, image != nil { return }
        requestedURL = url
        failureMessage = nil

        let cacheKey = url as NSURL
        if let cachedImage = Self.imageCache.object(forKey: cacheKey) {
            image = cachedImage
            return
        }

        image = nil
        var lastError = "Unable to load image"
        for attempt in 0..<3 {
            guard !Task.isCancelled else { return }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 25
                request.cachePolicy = attempt == 0 ? .returnCacheDataElseLoad : .reloadIgnoringLocalCacheData
                let (data, response) = try await Self.session.data(for: request)
                guard !Task.isCancelled, requestedURL == url else { return }
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(statusCode) else {
                    throw URLError(.badServerResponse)
                }
                guard let decoded = UIImage(data: data) else {
                    throw URLError(.cannotDecodeContentData)
                }
                Self.imageCache.setObject(decoded, forKey: cacheKey, cost: data.count)
                image = decoded
                failureMessage = nil
                return
            } catch {
                lastError = error.localizedDescription
                if attempt < 2 {
                    try? await Task.sleep(for: .milliseconds(220 * (attempt + 1)))
                }
            }
        }
        guard !Task.isCancelled, requestedURL == url else { return }
        failureMessage = lastError
    }
}

private struct ReliableArtwork: View {
    @EnvironmentObject private var api: APIClient
    @StateObject private var loader = ArtworkLoader()
    let url: String
    let title: String

    var body: some View {
        Group {
            if let image = loader.image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let failureMessage = loader.failureMessage {
                ArtworkFailurePlaceholder(title: title, url: url, failureMessage: failureMessage)
            } else {
                ZStack {
                    Color(red: 17/255, green: 24/255, blue: 33/255)
                    ProgressView().tint(cyan)
                }
            }
        }
        .task(id: api.artworkURL(url)) {
            await loader.load(api.artworkURL(url))
        }
    }
}

private struct ArtworkFailurePlaceholder: View {
    let title: String
    let url: String
    let failureMessage: String

    var body: some View {
        ZStack {
            Color(red: 17/255, green: 24/255, blue: 33/255)
            VStack(spacing: 10) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(cyan)
                Text("ARTWORK UNAVAILABLE")
                    .font(.system(size: 13, weight: .black))
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.82))
                    .multilineTextAlignment(.center)
            }
            .padding(14)
        }
        .task(id: url) {
            artworkLogger.error("Poster failed for \(title, privacy: .public): \(url, privacy: .public) — \(failureMessage, privacy: .public)")
        }
    }
}

private func makePlaybackPlayer(response: PlaybackResponse) throws -> AVPlayer {
    guard let url = URL(string: response.streamURL) else { throw URLError(.badURL) }
    // The player item must only use the freshly returned stream_url.
    let item = AVPlayerItem(url: url)
    // The API exposes only the highest-bandwidth HLS rendition on this URL.
    // Keep AVPlayer uncapped and advertise the largest useful tvOS output so
    // it never applies an additional client-side quality ceiling.
    item.preferredPeakBitRate = 0
    item.preferredMaximumResolution = CGSize(width: 7680, height: 4320)
    // Keep several HLS segments ahead of the playhead. The default adaptive
    // buffer was occasionally running dry through the PC proxy, which makes
    // AVPlayer pause and resume from the previous decodable keyframe.
    item.preferredForwardBufferDuration = 60
    let player = AVPlayer(playerItem: item)
    player.automaticallyWaitsToMinimizeStalling = true
    return player
}

@MainActor
private func destroyPlaybackPlayer(_ player: inout AVPlayer?) {
    guard let oldPlayer = player else { return }
    player = nil
    oldPlayer.pause()
    oldPlayer.replaceCurrentItem(with: nil)
}

private func reliablePlaybackDuration(for player: AVPlayer) -> Double {
    if let duration = player.currentItem?.duration.seconds,
       duration.isFinite, duration > 0 {
        return duration
    }
    if let range = player.currentItem?.seekableTimeRanges.last?.timeRangeValue {
        let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
        if end.isFinite, end > 0 { return end }
    }
    if let range = player.currentItem?.loadedTimeRanges.last?.timeRangeValue {
        let end = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
        if end.isFinite, end > 0 { return end }
    }
    return 0
}

struct PortRootView: View {
    @EnvironmentObject private var api: APIClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var nav = 0
    @State private var selectedShow: MediaItem?
    @State private var selectedMovie: MediaItem?
    @State private var resumePlayer: AVPlayer?
    @State private var resumeKey: String?
    @State private var resumeSubtitles: [PlaybackSubtitle] = []
    @State private var resumeError: String?
    @State private var topNavigationFocusRequest = 0
    private let navigation = ["HOME", "MOVIES", "TV", "COLLECTIONS", "SEARCH"]

    var body: some View {
        ZStack {
            Color(red: 5/255, green: 7/255, blue: 10/255).ignoresSafeArea()
            VStack(spacing: 0) {
                TopBar(labels: navigation, selection: $nav, focusRequest: topNavigationFocusRequest)
                if let home = api.home {
                    switch nav {
                    case 1: TVShowsScreen(items: api.movieItems, heading: "Movies", select: openMovie)
                        .onExitCommand { nav = 0 }
                    case 2: TVShowsScreen(items: api.tvItems, select: openShow)
                        .onExitCommand { nav = 0 }
                    case 3: CollectionsScreen()
                        .onExitCommand { nav = 0 }
                    case 4: ProviderSearchScreen(open: openImportedTitle)
                        .onExitCommand { nav = 0 }
                    default: HomeScreen(home: home, select: { item in
                        if item.kind == "tv" { openShow(item) }
                        else { openMovie(item) }
                    }, resume: resumeFromHero, focusTopNavigation: { topNavigationFocusRequest += 1 })
                    }
                }
                else if let error = api.error { ErrorScreen(message: error) { Task { await api.loadHome() } } }
                else { ProgressView("LOADING OGTV").controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .ignoresSafeArea(.container, edges: .horizontal)
        }
        .onExitCommand {
            // Keep the root app session alive. Back/Menu always returns to the
            // Home destination and restores focus to the top navigation.
            nav = 0
            topNavigationFocusRequest += 1
        }
        .task {
            await api.loadHome()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled else { break }
                await api.refreshLibrary()
            }
        }
        .onOpenURL(perform: openTopShelfURL)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, resumePlayer != nil else { return }
            saveResumeProgress()
            closeResumePlayer()
            selectedShow = nil
            selectedMovie = nil
            nav = 0
            topNavigationFocusRequest += 1
        }
        .fullScreenCover(item: $selectedShow) { show in
            TVShowDetailScreen(
                show: show,
                episodes: show.metadata.episodes,
                close: { selectedShow = nil }
            )
        }
        .fullScreenCover(item: $selectedMovie) { movie in
            MovieDetailScreen(movie: movie, close: { selectedMovie = nil })
        }
        .fullScreenCover(isPresented: Binding(
            get: { resumePlayer != nil },
            set: { if !$0 { closeResumePlayer() } }
        )) {
            if let resumePlayer, let resumeKey {
                SystemPlayer(player: resumePlayer, contentKey: resumeKey, subtitles: resumeSubtitles)
                    .environmentObject(api).ignoresSafeArea()
            }
        }
        .alert("Unable to Resume", isPresented: Binding(
            get: { resumeError != nil },
            set: { if !$0 { resumeError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(resumeError ?? "Playback failed.") }
    }

    private func openShow(_ item: MediaItem) {
        Task {
            do { selectedShow = try await api.loadTitle(item.parentContentKey ?? item.contentKey) }
            catch { api.reportTitleError(error) }
        }
    }

    private func openMovie(_ item: MediaItem) {
        Task {
            do { selectedMovie = try await api.loadTitle(item.contentKey) }
            catch { api.reportTitleError(error) }
        }
    }

    private func openImportedTitle(_ item: MediaItem) {
        if item.kind == "tv" { selectedShow = item }
        else { selectedMovie = item }
    }

    private func resumeFromHero(_ item: MediaItem) {
        guard let entry = api.latestWatchEntry else {
            if item.kind == "tv" { openShow(item) } else { openMovie(item) }
            return
        }
        Task {
            do {
                var contentKey = entry.lastEpisodeKey ?? item.contentKey
                var resumePosition = entry.historyCompleted ? 0 : entry.positionSeconds

                if item.kind == "tv" {
                    let show = try await api.loadTitle(item.parentContentKey ?? item.contentKey)
                    let ordered = show.metadata.episodes.sorted {
                        ($0.season, $0.episode) < ($1.season, $1.episode)
                    }
                    if entry.historyCompleted,
                       let season = entry.lastSeason,
                       let episode = entry.lastEpisode,
                       let current = ordered.firstIndex(where: {
                           $0.season == season && $0.episode == episode
                       }),
                       let next = ordered.dropFirst(current + 1).first(where: \.isPlaybackAvailable) {
                        contentKey = next.episodeKey
                            ?? "\(show.contentKey):s\(next.season):e\(next.episode)"
                        resumePosition = 0
                    } else if entry.lastEpisodeKey == nil,
                              let first = ordered.first(where: \.isPlaybackAvailable) {
                        contentKey = first.episodeKey
                            ?? "\(show.contentKey):s\(first.season):e\(first.episode)"
                        resumePosition = 0
                    }
                }
                startDirectPlayback(contentKey, position: resumePosition)
            } catch {
                resumeError = error.localizedDescription
            }
        }
    }

    private func startDirectPlayback(_ contentKey: String, position: Double) {
        destroyPlaybackPlayer(&resumePlayer)
        resumeKey = nil
        Task {
            do {
                let playback = try await api.loadPlayback(contentKey)
                let player = try makePlaybackPlayer(response: playback)
                resumeKey = contentKey
                resumeSubtitles = playback.subtitles
                resumePlayer = player
                if position > 5 {
                    await player.seek(
                        to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                }
                player.play()
            } catch {
                resumeError = error.localizedDescription
            }
        }
    }

    private func openTopShelfURL(_ url: URL) {
        guard url.scheme == "ogtv", url.host == "resume",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let key = components.queryItems?.first(where: { $0.name == "key" })?.value,
              !key.isEmpty else { return }
        destroyPlaybackPlayer(&resumePlayer)
        resumeKey = nil
        Task {
            do {
                let playback = try await api.loadPlayback(key)
                let progress = try await api.loadWatchProgress(key)
                let player = try makePlaybackPlayer(response: playback)
                resumeKey = key
                resumeSubtitles = playback.subtitles
                resumePlayer = player
                if let progress, progress.positionSeconds > 5 {
                    await player.seek(to: CMTime(seconds: progress.positionSeconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                player.play()
            } catch { resumeError = error.localizedDescription }
        }
    }

    private func closeResumePlayer() {
        destroyPlaybackPlayer(&resumePlayer)
        resumeKey = nil
        resumeSubtitles = []
    }

    private func saveResumeProgress() {
        guard let resumePlayer, let resumeKey else { return }
        let position = resumePlayer.currentTime().seconds
        let duration = reliablePlaybackDuration(for: resumePlayer)
        Task {
            await api.saveWatchProgress(
                resumeKey,
                position: position.isFinite ? position : 0,
                duration: duration.isFinite ? duration : 0
            )
        }
    }
}

private struct CollectionsScreen: View {
    @EnvironmentObject private var api: APIClient
    @State private var groups: [MovieGroup] = []
    @State private var selectedGroup: MovieGroup?
    @State private var loadError: String?
    @FocusState private var focusedGroupID: String?

    private var collectionShelves: [[MovieGroup]] {
        stride(from: 0, to: groups.count, by: 10).map { start in
            Array(groups[start..<min(start + 10, groups.count)])
        }
    }

    var body: some View {
        ZStack {
            if let focused = groups.first(where: { $0.id == focusedGroupID }) ?? groups.first,
               let backdrop = focused.members.first(where: \.isCurrent)?.backdrop ?? focused.members.first?.backdrop {
                AsyncImage(url: URL(string: backdrop)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Color.clear }
                }
                .ignoresSafeArea().transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.36), Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.98)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            if groups.isEmpty {
                if let loadError {
                    Text(loadError)
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(80)
                } else {
                    ProgressView().controlSize(.large)
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        Text("COLLECTIONS")
                            .font(.system(size: 54, weight: .black))
                            .padding(.horizontal, 70)

                        ForEach(Array(collectionShelves.enumerated()), id: \.offset) { shelfIndex, shelf in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("SHELF \(shelfIndex + 1)")
                                    .font(.system(size: 21, weight: .black))
                                    .tracking(1.8)
                                    .foregroundStyle(cyan)
                                    .padding(.horizontal, 70)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 34) {
                                        ForEach(shelf) { group in
                                            GroupShelfCard(
                                                group: group,
                                                select: { selectedGroup = group }
                                            )
                                            .focused($focusedGroupID, equals: group.id)
                                        }
                                    }
                                    .focusSection()
                                    .padding(.horizontal, 70)
                                    .padding(.vertical, 55)
                                }
                            }
                        }
                    }
                    .padding(.top, 45)
                    .padding(.bottom, 100)
                }
            }
        }
        .task {
            guard groups.isEmpty else { return }
            do {
                let collections = try await api.loadCollections()
                groups = collections
                if let firstID = collections.first?.id {
                    Task { @MainActor in
                        await Task.yield()
                        focusedGroupID = firstID
                    }
                }
            } catch {
                loadError = error.localizedDescription
            }
        }
        .fullScreenCover(item: $selectedGroup) { group in
            if let seedContentKey = group.members.first(where: { $0.isCurrent && $0.contentKey != nil })?.contentKey
                ?? group.members.first(where: { $0.contentKey != nil })?.contentKey {
                GroupTimelineScreen(seedContentKey: seedContentKey, initialGroup: group, close: { selectedGroup = nil })
                    .environmentObject(api)
            }
        }
        .onChange(of: selectedGroup) { _, selection in
            guard selection == nil else { return }
            Task {
                if let refreshed = try? await api.loadCollections() {
                    groups = refreshed
                }
            }
        }
    }
}

private struct GroupShelfCard: View {
    let group: MovieGroup
    let select: () -> Void
    @Environment(\.isFocused) private var focused

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                AsyncImage(url: URL(string: group.poster)) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Color(red: 17/255, green: 24/255, blue: 33/255) }
                }
                .frame(width: 330, height: 465).clipped()
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.name).font(.system(size: 25, weight: .black)).lineLimit(2)
                        .minimumScaleFactor(0.82).frame(height: 62, alignment: .topLeading)
                    Text("\(group.memberCount) MOVIES").font(.system(size: 16, weight: .black)).foregroundStyle(cyan)
                }
                .padding(22).frame(width: 330, alignment: .leading)
                .background(Color(red: 14/255, green: 21/255, blue: 30/255))
            }
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(focused ? cyan : .white.opacity(0.15), lineWidth: focused ? 4 : 1))
        .scaleEffect(focused ? 1.055 : 1).offset(y: focused ? -12 : 0)
        .shadow(color: focused ? cyan.opacity(0.42) : .black.opacity(0.55), radius: focused ? 32 : 16, y: 15)
        .animation(.spring(response: 0.3, dampingFraction: 0.76), value: focused)
        .accessibilityLabel("\(group.name), \(group.memberCount) movies")
    }
}

private struct GroupTimelineScreen: View {
    @EnvironmentObject private var api: APIClient
    let seedContentKey: String
    let initialGroup: MovieGroup
    let close: () -> Void
    @State private var group: MovieGroup
    @State private var selectedSort = "release"
    @State private var openedMovie: MediaItem?
    @State private var pickerResults: [MediaItem] = []
    @State private var pickerMember: MovieGroupMember?
    @State private var importingMemberID: String?
    @State private var importProgress = 0.0
    @State private var importStatus = "QUEUED"
    @FocusState private var focusedMemberID: String?

    init(seedContentKey: String, initialGroup: MovieGroup, close: @escaping () -> Void) {
        self.seedContentKey = seedContentKey
        self.initialGroup = initialGroup
        self.close = close
        _group = State(initialValue: initialGroup)
    }

    private var focusedMember: MovieGroupMember {
        group.members.first(where: { $0.id == focusedMemberID })
            ?? group.members[safe: group.currentMemberIndex]
            ?? group.members.first!
    }

    var body: some View {
        ZStack {
            AsyncImage(url: URL(string: focusedMember.backdrop)) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { Color(red: 5/255, green: 7/255, blue: 10/255) }
            }
            .id(focusedMember.id).ignoresSafeArea().transition(.opacity)
            LinearGradient(colors: [.black.opacity(0.2), Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.96)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                Text(group.name).font(.system(size: 54, weight: .black))
                HStack(spacing: 14) {
                    Button("RELEASE ORDER") { changeSort("release") }
                        .buttonStyle(FilterButton(active: selectedSort == "release")).focusEffectDisabled()
                    Button("STORY ORDER") { changeSort("story") }
                        .buttonStyle(FilterButton(active: selectedSort == "story")).focusEffectDisabled()
                }
                groupTimeline
            }
            .padding(.top, 42)
        }
        .onExitCommand(perform: close)
        .fullScreenCover(item: $openedMovie) { movie in
            MovieDetailScreen(movie: movie, close: { openedMovie = nil }).environmentObject(api)
        }
        .overlay {
            if let member = pickerMember {
                CollectionProviderPicker(
                    title: member.title,
                    results: pickerResults,
                    cancel: { pickerMember = nil; pickerResults = [] },
                    select: { result in
                        pickerMember = nil; pickerResults = []
                        importResult(result, for: member)
                    }
                )
            }
        }
    }

    private var groupTimeline: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 38) {
                    ForEach(group.members) { member in
                        GroupMovieCard(
                            member: member,
                            importing: importingMemberID == member.id,
                            progress: importProgress,
                            status: importStatus,
                            focused: focusedMemberID == member.id,
                            select: { selectMember(member) }
                        )
                        .id(member.id)
                        .focused($focusedMemberID, equals: member.id)
                    }
                }
                .padding(.horizontal, 155).padding(.top, 75).padding(.bottom, 55)
                .background(alignment: .bottom) {
                    Rectangle().fill(cyan.opacity(0.42)).frame(height: 2).shadow(color: cyan, radius: 10).offset(y: -72)
                }
            }
            .onAppear {
                guard !group.members.isEmpty else { return }
                let id = group.members[0].id
                focusedMemberID = id
                Task { @MainActor in await Task.yield(); proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: focusedMemberID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func changeSort(_ sort: String) {
        guard selectedSort != sort else { return }
        Task {
            if let response = try? await api.loadTitleGroups(seedContentKey, sort: sort),
               let refreshed = response.groups.first(where: { $0.groupKey == group.groupKey }) {
                selectedSort = sort
                group = refreshed
                focusedMemberID = refreshed.members.first?.id
            }
        }
    }

    private func selectMember(_ member: MovieGroupMember) {
        guard importingMemberID == nil else { return }
        if member.inDatabase, member.playable, let key = member.contentKey {
            Task { if let title = try? await api.loadTitle(key) { openedMovie = title } }
            return
        }
        Task {
            importingMemberID = member.id
            importProgress = 3
            importStatus = "LOADING DETAILS"
            let metadata: MediaItem?
            if let key = member.contentKey {
                metadata = try? await api.loadTitle(key, refresh: true)
            } else {
                metadata = nil
            }
            if let metadata, metadata.playable {
                importingMemberID = nil
                openedMovie = metadata
                return
            }
            let resolvedQuery = metadata?.providerSearchQuery ?? ""
            let query = resolvedQuery.isEmpty ? member.providerSearchQuery : resolvedQuery
            importProgress = 7
            importStatus = "SEARCHING PROVIDER"
            guard let search = try? await api.searchProvider(query),
                  let match = exactProviderMatch(in: search.results, title: member.title, year: member.year) else {
                importStatus = "NO EXACT MATCH"
                try? await Task.sleep(for: .seconds(2))
                importingMemberID = nil
                importProgress = 0
                return
            }
            importResult(match, for: member)
        }
    }

    private func exactProviderMatch(in results: [MediaItem], title: String, year: Int?) -> MediaItem? {
        let normalized = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return results.first {
            $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .trimmingCharacters(in: .whitespacesAndNewlines) == normalized
        }
    }

    private func importResult(_ result: MediaItem, for member: MovieGroupMember) {
        Task {
            importingMemberID = member.id
            importProgress = 0
            importStatus = "QUEUED"
            defer { importingMemberID = nil; importProgress = 0; importStatus = "QUEUED" }
            do {
                try await api.importCollectionCard(providerContentKey: result.contentKey) { percent, status, message in
                    importProgress = max(importProgress, percent)
                    importStatus = (message?.isEmpty == false ? message! : status.replacingOccurrences(of: "_", with: " ")).uppercased()
                }
                for _ in 0..<20 {
                    let collections = try await api.loadCollections()
                    if let refreshed = collections.first(where: { $0.groupKey == group.groupKey }) {
                        group = refreshed
                        if refreshed.members.contains(where: {
                            $0.tmdbID == member.tmdbID && $0.inDatabase && $0.playable
                        }) {
                            if let key = refreshed.members.first(where: {
                                $0.tmdbID == member.tmdbID && $0.playable
                            })?.contentKey,
                               let imported = try? await api.loadTitle(key, refresh: true) {
                                api.promoteImportedTitle(imported)
                            }
                            importProgress = 100
                            importStatus = "READY"
                            break
                        }
                    }
                    importStatus = "UPDATING COLLECTION"
                    try await Task.sleep(for: .seconds(1))
                }
            } catch { }
        }
    }
}

private struct GroupMovieCard: View {
    let member: MovieGroupMember
    let importing: Bool
    let progress: Double
    let status: String
    let focused: Bool
    let select: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 9) {
                ZStack {
                    AsyncImage(url: URL(string: member.poster)) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { Color(red: 17/255, green: 24/255, blue: 33/255) }
                    }
                    .frame(width: 245, height: 365).clipped().opacity(member.playable ? 1 : 0.64)
                    if importing {
                        Color.black.opacity(0.72)
                        VStack(spacing: 12) {
                            if progress < 10 {
                                ProgressView().controlSize(.large).tint(cyan)
                            }
                            ProgressView(value: progress, total: 100).tint(cyan).frame(width: 180)
                            Text("\(Int(progress.rounded()))%")
                            Text(status).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .font(.system(size: 13, weight: .black)).foregroundStyle(.white)
                        .padding(.horizontal, 12)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(focused ? cyan : .white.opacity(0.16), lineWidth: focused ? 5 : 1)
                )
                Text(member.title).font(.system(size: 18, weight: .black)).lineLimit(1).frame(width: 260)
                HStack(spacing: 9) {
                    if let year = member.year { Text(String(year)) }
                    if let phase = member.phase { Text("PHASE \(phase)") }
                }
                .font(.system(size: 14, weight: .black)).foregroundStyle(.white.opacity(0.7))
                Text(member.playable ? "PLAY" : "FIND ON PROVIDER")
                    .font(.system(size: 12, weight: .black)).foregroundStyle(cyan)
                Circle().fill(cyan).frame(width: 17, height: 17)
                    .shadow(color: cyan, radius: focused ? 13 : 8)
            }
        }
        .focusable(true)
        .focusEffectDisabled()
        .onTapGesture(perform: select)
        .scaleEffect(focused ? 1.075 : 1)
        .offset(y: focused ? -18 : 0)
        .zIndex(focused ? 20 : 0)
        .shadow(color: focused ? cyan.opacity(0.72) : .clear, radius: 34, y: 18)
        .animation(.spring(response: 0.3, dampingFraction: 0.76), value: focused)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("\(member.title), \(member.year.map(String.init) ?? "year unavailable"), phase \(member.phase ?? 0), \(member.playable ? "available" : "not available"), collection movie")
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

private enum SearchFilterKind: String, Identifiable {
    case score, year, genre
    var id: String { rawValue }
}

private struct FilterChoice: Identifiable {
    let value: String
    let label: String
    var id: String { value }
}

private struct SearchFilterPicker: View {
    let title: String
    let choices: [FilterChoice]
    let cancel: () -> Void
    let select: (FilterChoice) -> Void
    private let columns = Array(repeating: GridItem(.fixed(210), spacing: 18), count: 6)

    var body: some View {
        ZStack {
            Color(red: 5/255, green: 7/255, blue: 10/255).ignoresSafeArea()
            ScrollView(.vertical) {
                LazyVStack(spacing: 34) {
                    Text(title).font(.system(size: 52, weight: .black)).padding(.top, 70)
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(choices) { choice in
                            Button(choice.label) { select(choice) }
                                .buttonStyle(FilterButton(active: false)).focusEffectDisabled()
                        }
                    }
                    Button("BACK", action: cancel).buttonStyle(FilterButton(active: false)).focusEffectDisabled()
                }
                .padding(.horizontal, 60).padding(.bottom, 80)
            }
        }
        .onExitCommand(perform: cancel)
    }
}

private struct ProviderSearchScreen: View {
    @EnvironmentObject private var api: APIClient
    let open: (MediaItem) -> Void
    @State private var query = ""
    @State private var results: [MediaItem] = []
    @State private var providerResults: [MediaItem] = []
    @State private var searching = false
    @State private var importingKey: String?
    @State private var importProgress: Double = 0
    @State private var importStatus = "QUEUED"
    @State private var importResponses: [String] = []
    @State private var importingTitle = ""
    @State private var readyKeys: Set<String> = []
    @State private var message: String?
    @FocusState private var searchFocused: Bool
    @State private var requestedFocusKey: String?
    private let columns = Array(repeating: GridItem(.fixed(libraryCardWidth), spacing: 20), count: 6)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 5/255, green: 7/255, blue: 10/255).ignoresSafeArea()

            ScrollView(.vertical) {
            LazyVStack(spacing: 28) {
                TextField("Search movies and TV", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 30, weight: .bold))
                    .multilineTextAlignment(.center)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                    .frame(width: 1120, height: 64)
                    .padding(.top, 30)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(searchFocused ? cyan : .white.opacity(0.28))
                            .frame(height: 3)
                    }

                if searching { ProgressView().controlSize(.large).padding(.top, 60) }

                if let message, importingKey == nil {
                    Text(message)
                        .font(.system(size: 18, weight: .black))
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                if !results.isEmpty {
                    LazyVGrid(columns: columns, alignment: .center, spacing: 28) {
                        ForEach(results) { item in
                            ZStack {
                                FireCard(
                                    item: item,
                                    statusDot: isReady(item) ? .green : .orange,
                                    onSelect: { selectResult(item) },
                                    requestFocus: requestedFocusKey == item.contentKey
                                )
                                    .opacity(importingKey == nil || importingKey == item.contentKey ? 1 : 0.42)
                                if importingKey == item.contentKey {
                                    RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.68))
                                    VStack(spacing: 12) {
                                        ProgressView(value: importProgress, total: 100)
                                            .tint(cyan).frame(width: 180)
                                        Text("\(Int(importProgress.rounded()))%")
                                            .font(.system(size: 15, weight: .black)).foregroundStyle(.white.opacity(0.72))
                                    }
                                }
                            }
                            .frame(width: libraryCardWidth)
                        }
                    }
                    .padding(.top, 8).padding(.bottom, 100)
                }
            }
            .padding(.horizontal, 8)
            }
        }
        .task {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(250))
            searchFocused = true
        }
        .overlay {
            if importingKey != nil {
                ZStack {
                    Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.94).ignoresSafeArea()
                    VStack(spacing: 26) {
                        Text(importingTitle).font(.system(size: 44, weight: .black)).lineLimit(2)
                        ProgressView(value: importProgress, total: 100)
                            .tint(cyan).frame(width: 760).scaleEffect(y: 2.2)
                        Text("\(Int(importProgress.rounded()))%")
                            .font(.system(size: 34, weight: .black))
                        Text(importStatus)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white.opacity(0.78))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .padding(60)
                }
            }
        }
    }

    private func runSearch() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !searching else { return }
        searchFocused = false
        Task {
            searching = true
            message = nil
            results = []
            providerResults = []
            readyKeys = []
            defer { searching = false }
            let local = try? await api.searchDatabase(term)
            let localResults = local?.results ?? []
            results = localResults
            readyKeys = Set(localResults.map(\.contentKey))
            focusFirstResult()

            do {
                let provider = try await api.searchProvider(term)
                providerResults = provider.results
                var seen = Set(localResults.map(searchIdentity))
                var merged = localResults
                for item in provider.results where !seen.contains(searchIdentity(item)) {
                    merged.append(item)
                    seen.insert(searchIdentity(item))
                }
                results = merged
                for item in provider.results where item.isCurrent { readyKeys.insert(item.contentKey) }
                message = results.isEmpty ? (provider.message ?? local?.message ?? "NO RESULTS FOUND") : nil
                focusFirstResult()
            } catch {
                // A local miss is normal. Only surface a provider failure when
                // there are no usable database results to show.
                message = localResults.isEmpty ? "SEARCH FAILED: \(error.localizedDescription)" : nil
            }
        }
    }

    private func focusFirstResult() {
        guard let first = results.first else { return }
        requestedFocusKey = nil
        Task { @MainActor in
            await Task.yield()
            requestedFocusKey = first.contentKey
        }
    }

    private func isReady(_ item: MediaItem) -> Bool {
        readyKeys.contains(item.contentKey) || item.isCurrent
    }

    private func searchIdentity(_ item: MediaItem) -> String {
        let title = item.title.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(item.kind.lowercased())|\(title)|\(item.year.map(String.init) ?? "")"
    }

    private func selectResult(_ result: MediaItem) {
        if isReady(result) { openReadyTitle(result) }
        else { importTitle(result) }
    }

    private func openReadyTitle(_ result: MediaItem) {
        guard importingKey == nil else { return }
        Task {
            importingKey = result.contentKey
            message = "LOADING \(result.title.uppercased())…"
            defer { importingKey = nil }
            do {
                // Search results are intentionally lightweight and may point
                // at a title that completed fetching after this grid loaded.
                // Always bypass the detail cache when the user selects one.
                let title = try await api.loadTitle(result.contentKey, refresh: true)
                guard title.playable, !title.poster.isEmpty || !title.backdrop.isEmpty else {
                    if let provider = matchingProviderResult(for: result) {
                        importingKey = nil
                        importTitle(provider)
                        return
                    }
                    throw NSError(domain: "OGTVSearch", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "The title is still missing its fetched details. Search again to finish loading it."
                    ])
                }
                message = nil
                open(title)
            } catch { message = "TITLE LOAD FAILED: \(error.localizedDescription)" }
        }
    }

    private func matchingProviderResult(for item: MediaItem) -> MediaItem? {
        if let exact = providerResults.first(where: { $0.contentKey == item.contentKey }) {
            return exact
        }
        let identity = searchIdentity(item)
        return providerResults.first(where: { searchIdentity($0) == identity })
            ?? providerResults.first(where: {
                $0.kind.caseInsensitiveCompare(item.kind) == .orderedSame
                    && $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    == item.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
            })
    }

    private func importTitle(_ result: MediaItem) {
        guard importingKey == nil else { return }
        Task {
            importingKey = result.contentKey
            importProgress = 5
            importStatus = "IMPORTING"
            importingTitle = result.title
            importResponses = ["IMPORTING"]
            message = nil
            defer {
                importingKey = nil
                importProgress = 0
                importStatus = "QUEUED"
                importingTitle = ""
            }
            do {
                let title = try await api.importProviderTitle(result.contentKey, expectedTitle: result.title) { percent, status, serverMessage in
                    importProgress = max(importProgress, percent)
                    let phase = status.replacingOccurrences(of: "_", with: " ").uppercased()
                    importStatus = serverMessage?.isEmpty == false ? serverMessage! : phase
                    var response = "\(phase) \(Int(percent.rounded()))%"
                    if let serverMessage, !serverMessage.isEmpty { response += " — \(serverMessage)" }
                    if importResponses.last != response { importResponses.append(response) }
                }
                importProgress = 100
                importStatus = "READY"
                api.promoteImportedTitle(title)
                readyKeys.insert(result.contentKey)
                readyKeys.insert(title.contentKey)
                if let index = results.firstIndex(where: { $0.contentKey == result.contentKey }) {
                    results[index] = title
                }
                requestedFocusKey = title.contentKey
                message = nil
                open(title)
            } catch { message = "IMPORT FAILED: \(error.localizedDescription)" }
        }
    }
}

private struct TVShowsScreen: View {
    @EnvironmentObject private var api: APIClient
    let items: [MediaItem]
    var heading = "TV Shows"
    let select: (MediaItem) -> Void
    @State private var minimumScore: Double?
    @State private var selectedYear: Int?
    @State private var selectedGenre: String?
    @State private var bestRated = false
    @State private var catalogResetRequest = 0
    @State private var requestedFocusID: String?
    private let columns = Array(repeating: GridItem(.fixed(libraryCardWidth), spacing: 20), count: 6)
    private var catalogKind: String { heading == "Movies" ? "movie" : "tv" }
    private var orderedItems: [MediaItem] {
        let matching = items.filter { item in
            (minimumScore == nil || (item.rating ?? -1) >= minimumScore!)
                && (selectedYear == nil || item.year == selectedYear)
                && (selectedGenre == nil || item.genres.localizedCaseInsensitiveContains(selectedGenre!))
        }
        guard bestRated else { return matching }
        return matching.enumerated().sorted { lhs, rhs in
            let left = lhs.element.rating ?? -1
            let right = rhs.element.rating ?? -1
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
    private var browsableItems: [MediaItem] {
        orderedItems
    }
    private var availableYears: [Int] { Array(Set(items.compactMap(\.year))).sorted(by: >) }
    private var availableGenres: [String] {
        Array(Set(items.flatMap { item in
            item.genres.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        })).sorted()
    }
    private var filterSummary: String {
        var parts: [String] = []
        if let minimumScore { parts.append("SCORE \(Int(minimumScore))+") }
        if let selectedYear { parts.append(String(selectedYear)) }
        if let selectedGenre { parts.append(selectedGenre.uppercased()) }
        if bestRated { parts.append("BEST RATED") }
        return parts.isEmpty ? "ALL TITLES" : parts.joined(separator: "  •  ")
    }
    private var filterMenuOptions: [ShelfContextOption] {
        var options = [
            ShelfContextOption(
                title: minimumScore == nil ? "Score" : "Score: \(Int(minimumScore!))+",
                selected: minimumScore != nil,
                children: filterChoices(for: .score).map { choice in
                    ShelfContextOption(
                        title: choice.label,
                        selected: choice.value.isEmpty ? minimumScore == nil : minimumScore == Double(choice.value)
                    ) {
                        minimumScore = choice.value.isEmpty ? nil : Double(choice.value)
                        applyCatalogQueryAndReset()
                    }
                }
            ) {},
            ShelfContextOption(
                title: selectedYear == nil ? "Year" : "Year: \(selectedYear!)",
                selected: selectedYear != nil,
                children: filterChoices(for: .year).map { choice in
                    ShelfContextOption(
                        title: choice.label,
                        selected: choice.value.isEmpty ? selectedYear == nil : selectedYear == Int(choice.value)
                    ) {
                        selectedYear = choice.value.isEmpty ? nil : Int(choice.value)
                        applyCatalogQueryAndReset()
                    }
                }
            ) {},
            ShelfContextOption(
                title: selectedGenre == nil ? "Genre" : "Genre: \(selectedGenre!)",
                selected: selectedGenre != nil,
                children: filterChoices(for: .genre).map { choice in
                    ShelfContextOption(
                        title: choice.label,
                        selected: choice.value.isEmpty ? selectedGenre == nil : selectedGenre == choice.value
                    ) {
                        selectedGenre = choice.value.isEmpty ? nil : choice.value
                        applyCatalogQueryAndReset()
                    }
                }
            ) {},
            ShelfContextOption(title: "Best rated first", selected: bestRated) {
                bestRated.toggle()
                applyCatalogQueryAndReset()
            }
        ]
        if minimumScore != nil || selectedYear != nil || selectedGenre != nil || bestRated {
            options.append(ShelfContextOption(title: "Clear filters", selected: false, action: clearFilters))
        }
        return options
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("LIBRARY")
                        .foregroundStyle(.white.opacity(0.48))
                        .font(.system(size: 14, weight: .bold))
                        .tracking(2.2)
                    Text(heading)
                        .font(.system(size: 46, weight: .semibold, design: .rounded))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Text(filterSummary)
                        .font(.system(size: 13, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.62))
                    Text("HOLD SELECT ON A TITLE TO FILTER")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.34))
                }
            }
            .padding(.horizontal, 58)
            .padding(.vertical, 24)
            .background(Color.black.opacity(0.22))
            .overlay(alignment: .bottom) {
                Rectangle().fill(.white.opacity(0.055)).frame(height: 1)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 22) {
                        Text("\(api.catalogTotal(kind: catalogKind)) TITLES")
                            .font(.system(size: 14, weight: .bold))
                            .tracking(1.6)
                            .foregroundStyle(.white.opacity(0.46))
                            .padding(.top, 24)
                            .id("catalog-top")

                        LazyVGrid(columns: columns, alignment: .center, spacing: 28) {
                            ForEach(browsableItems) { item in
                                FireCard(
                                    item: item,
                                    onSelect: { select(item) },
                                    requestFocus: requestedFocusID == item.id,
                                    contextOptions: filterMenuOptions
                                )
                                .id(item.id)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                        .padding(.bottom, 100)
                        .animation(.easeInOut(duration: 0.28), value: browsableItems.map(\.id))

                        if api.canLoadMoreCatalog(kind: catalogKind) {
                            ProgressView("LOADING MORE")
                                .controlSize(.large)
                                .padding(.vertical, 50)
                                .onAppear {
                                    Task { await api.loadMoreCatalog(kind: catalogKind) }
                                }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                .onChange(of: catalogResetRequest) { _, _ in
                    let firstID = browsableItems.first?.id
                    requestedFocusID = nil
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo("catalog-top", anchor: .top)
                        await Task.yield()
                        requestedFocusID = firstID
                    }
                }
            }
        }
        .task(id: catalogKind) {
            await api.applyCatalogQuery(
                kind: catalogKind,
                bestRated: bestRated,
                minimumRating: minimumScore,
                year: selectedYear,
                genre: selectedGenre
            )
        }
    }

    private func filterChoices(for filter: SearchFilterKind) -> [FilterChoice] {
        switch filter {
        case .score:
            return ["", "5", "6", "7", "8", "9"].map {
                FilterChoice(value: $0, label: $0.isEmpty ? "ANY" : "\($0)+")
            }
        case .year:
            return [FilterChoice(value: "", label: "ANY")] + availableYears.map {
                FilterChoice(value: String($0), label: String($0))
            }
        case .genre:
            return [FilterChoice(value: "", label: "ANY")] + availableGenres.map {
                FilterChoice(value: $0, label: $0.uppercased())
            }
        }
    }

    private func clearFilters() {
        minimumScore = nil
        selectedYear = nil
        selectedGenre = nil
        bestRated = false
        applyCatalogQueryAndReset()
    }

    private func applyCatalogQueryAndReset() {
        let queryBestRated = bestRated
        let queryMinimumScore = minimumScore
        let queryYear = selectedYear
        let queryGenre = selectedGenre
        resetCatalogPosition()
        Task {
            await api.applyCatalogQuery(
                kind: catalogKind,
                bestRated: queryBestRated,
                minimumRating: queryMinimumScore,
                year: queryYear,
                genre: queryGenre
            )
        }
    }

    private func resetCatalogPosition() {
        catalogResetRequest &+= 1
    }
}

private struct TopBar: View {
    @EnvironmentObject private var api: APIClient
    let labels: [String]
    @Binding var selection: Int
    let focusRequest: Int
    @FocusState private var focusedIndex: Int?
    var body: some View {
        HStack(spacing: 12) {
                ForEach(labels.indices, id: \.self) { index in
                    Button(labels[index]) { selection = index }
                        .buttonStyle(NavigationButton(active: selection == index))
                        .focusEffectDisabled()
                        .focused($focusedIndex, equals: index)
                }
                Spacer(minLength: 18)
                DatabaseCount(value: api.databaseTotals.movies, label: "MOVIES")
                DatabaseCount(value: api.databaseTotals.tvShows, label: "TV")
                DatabaseCount(value: api.databaseTotals.all, label: "TOTAL")
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(context.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 23, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.leading, 18)
                        .accessibilityLabel("Current time, \(context.date.formatted(date: .omitted, time: .shortened))")
                }
                Button {
                    Task { await api.refreshAllHomeSnapshots() }
                } label: {
                    Label(api.feedLoading ? "REFRESHING" : "REFRESH HOME", systemImage: "arrow.clockwise")
                }
                .buttonStyle(NavigationButton(active: api.feedLoading))
                .focusEffectDisabled()
                .disabled(api.feedLoading)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 52).frame(height: 94)
        .background(Color.black.opacity(0.22))
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.055)).frame(height: 1) }
        .onChange(of: focusRequest) { _, _ in focusedIndex = selection }
    }
}

private struct HomeScreen: View {
    @EnvironmentObject private var api: APIClient
    let home: HomeResponse
    let select: (MediaItem) -> Void
    let resume: (MediaItem) -> Void
    let focusTopNavigation: () -> Void
    @State private var recommendationFilter = RecommendationFilter.popular
    @State private var episodeFilter = EpisodeFilter.new

    private var featuredItem: MediaItem? {
        api.resumeWatchingItem
            ?? api.recommendationItems.first
            ?? home.sections["recommendation"]?.first
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 46) {
                if let featuredItem {
                    HomeHero(
                        item: featuredItem,
                        isResumeItem: api.resumeWatchingItem != nil,
                        selectItem: {
                            if api.resumeWatchingItem == nil { select(featuredItem) }
                            else { resume(featuredItem) }
                        },
                        focusTopNavigation: focusTopNavigation
                    )
                        .padding(.horizontal, 52)
                        .padding(.top, 26)
                }
                if !api.previouslyWatchedItems.isEmpty {
                    PreviouslyWatchedShelf(
                        items: api.previouslyWatchedItems,
                        selectItem: select,
                        focusTopNavigation: focusTopNavigation
                    )
                }
                HomeGrid(
                    eyebrow: "",
                    title: recommendationFilter.title,
                    filters: RecommendationFilter.allCases.map(\.title),
                    selectedFilter: recommendationFilter.title,
                    selectFilter: { title in
                        if let filter = RecommendationFilter.allCases.first(where: { $0.title == title }) {
                            recommendationFilter = filter
                            Task { await api.loadRecommendationSnapshot(filter.apiValue) }
                        }
                    },
                    refreshSnapshot: {
                        Task { await api.refreshHomeSnapshot(recommendationFilter.apiValue) }
                    },
                    items: api.recommendationItems,
                    selectItem: select
                )
                if api.feedLoading {
                    ProgressView("UPDATING LIBRARY").font(.system(size: 18, weight: .semibold))
                        .padding(.horizontal, 58)
                } else if let message = api.feedMessage {
                    Text(message).font(.system(size: 15, weight: .semibold)).foregroundStyle(.orange)
                        .padding(.horizontal, 58)
                }
                HomeGrid(
                    eyebrow: "TV EPISODES",
                    title: episodeFilter.displayTitle,
                    filters: EpisodeFilter.allCases.map(\.title),
                    selectedFilter: episodeFilter.title,
                    selectFilter: { title in
                        if let filter = EpisodeFilter.allCases.first(where: { $0.title == title }) {
                            episodeFilter = filter
                            Task { await api.loadEpisodeSnapshot(filter.apiValue) }
                        }
                    },
                    items: api.episodeItems,
                    selectItem: select
                )
            }
            .padding(.top, 6)
            .padding(.bottom, 84)
        }
        .scrollIndicators(.hidden)
    }

}

private struct HomeHero: View {
    let item: MediaItem
    let isResumeItem: Bool
    let selectItem: () -> Void
    let focusTopNavigation: () -> Void
    @FocusState private var focused: Bool

    private var category: String {
        item.kind == "tv" ? "SERIES" : "FEATURE FILM"
    }

    private var metadata: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if !item.genres.isEmpty { parts.append(item.genres) }
        if !item.runtime.isEmpty { parts.append(item.runtime) }
        return parts.joined(separator: "  •  ")
    }

    var body: some View {
        Button(action: selectItem) {
            ZStack(alignment: .bottomLeading) {
                ReliableArtwork(url: item.backdrop.isEmpty ? item.poster : item.backdrop, title: item.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scaleEffect(focused ? 1.035 : 1)
                    .clipped()

                LinearGradient(
                    colors: [.black.opacity(0.92), .black.opacity(0.48), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                LinearGradient(
                    colors: [.clear, Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.92)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text(apiLabel)
                        .font(.system(size: 15, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(.white.opacity(0.64))
                    if !metadata.isEmpty {
                        Text(metadata.uppercased())
                            .font(.system(size: 16, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(2)
                    }
                    if !item.overview.isEmpty {
                        Text(item.overview)
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(3)
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                        Text(isResumeItem ? "RESUME NOW" : "OPEN DETAILS")
                    }
                    .font(.system(size: 16, weight: .bold))
                    .tracking(1)
                    .padding(.horizontal, 21)
                    .frame(height: 48)
                    .background(.white.opacity(focused ? 0.24 : 0.14), in: Capsule())
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(28)
                .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.08), lineWidth: 1))
                .padding(34)

            }
        }
        .buttonStyle(.plain)
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            if direction == .up { focusTopNavigation() }
        }
        .frame(height: 470)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.white.opacity(focused ? 0.075 : 0.025))
        }
        .overlay(alignment: .bottomTrailing) {
            Text(item.title)
                .font(.system(size: 66, weight: .bold, design: .serif))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.68)
                .frame(maxWidth: 780, alignment: .trailing)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.95), radius: 20, y: 8)
                .padding(42)
                .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(focused ? cyan : .clear, lineWidth: 3)
        }
        .scaleEffect(focused ? 1.012 : 1)
        .shadow(color: .black.opacity(focused ? 0.55 : 0.36), radius: focused ? 28 : 18, y: focused ? 16 : 9)
        .animation(.easeOut(duration: 0.18), value: focused)
    }

    private var apiLabel: String {
        isResumeItem ? "CONTINUE WATCHING  •  \(category)" : "FEATURED  •  \(category)"
    }
}

private struct PreviouslyWatchedShelf: View {
    @EnvironmentObject private var api: APIClient
    let items: [MediaItem]
    let selectItem: (MediaItem) -> Void
    let focusTopNavigation: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeading(eyebrow: "YOUR WATCHING", title: "Continue where you left off")
                .padding(.horizontal, 58)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 24) {
                    ForEach(Array(items.prefix(24))) { item in
                        FireCard(
                            item: item,
                            onSelect: { selectItem(item) },
                            onRemove: { api.hidePreviouslyWatched(item) },
                            contextOptions: []
                        )
                    }
                }
                .padding(.horizontal, 58)
                .padding(.vertical, 26)
            }
            .scrollClipDisabled()
        }
        .onMoveCommand { direction in
            if direction == .up { focusTopNavigation() }
        }
    }
}

private struct DatabaseCount: View {
    let value: Int
    let label: String
    var body: some View {
        HStack(spacing: 7) {
            Text(value.formatted()).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            Text(label).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 12).frame(height: 34)
        .background(.white.opacity(0.06), in: Capsule())
    }
}

private enum RecommendationFilter: CaseIterable {
    case popular, theaters
    var title: String {
        switch self {
        case .popular: return "Most Popular Today"
        case .theaters: return "Now Playing in Theaters"
        }
    }
    var apiValue: String {
        switch self {
        case .popular: return "popular"
        case .theaters: return "theaters"
        }
    }
}

private enum EpisodeFilter: CaseIterable {
    case new, airdate
    var title: String {
        switch self {
        case .new: return "Newly Added Episodes"
        case .airdate: return "Latest Air Dates"
        }
    }
    var displayTitle: String { title }
    var apiValue: String {
        switch self {
        case .new: return "new"
        case .airdate: return "airdate"
        }
    }
}

private struct HomeGrid: View {
    let eyebrow: String
    let title: String
    let filters: [String]
    let selectedFilter: String
    let selectFilter: (String) -> Void
    var refreshSnapshot: (() -> Void)? = nil
    let items: [MediaItem]
    let selectItem: (MediaItem) -> Void
    private var visibleItems: [MediaItem] { Array(items.prefix(24)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeading(eyebrow: eyebrow, title: title, filterName: selectedFilter)
                .padding(.horizontal, 58)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                ForEach(visibleItems) { item in
                        FireCard(
                            item: item,
                            onSelect: { selectItem(item) },
                            contextOptions: filters.map { filter in
                                ShelfContextOption(title: filter, selected: filter == selectedFilter) {
                                    selectFilter(filter)
                                }
                            } + (refreshSnapshot.map {
                                [ShelfContextOption(title: "Refresh this shelf", selected: false, action: $0)]
                            } ?? [])
                        )
                    }
                }
                .padding(.horizontal, 58)
                .padding(.vertical, 26)
            }
            .scrollClipDisabled()
        }
    }
}

private struct ShelfHeading: View {
    let eyebrow: String
    let title: String
    var filterName: String? = nil

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                if !eyebrow.isEmpty {
                    Text(eyebrow)
                        .font(.system(size: 13, weight: .bold))
                        .tracking(2.1)
                        .foregroundStyle(.white.opacity(0.46))
                }
                Text(title)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            Spacer(minLength: 24)
            if let filterName {
                Text(filterName.uppercased())
                    .font(.system(size: 13, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(.white.opacity(0.52))
                    .padding(.horizontal, 15)
                    .frame(height: 34)
                    .background(.white.opacity(0.065), in: Capsule())
            }
        }
    }
}

private struct ShelfContextOption: Identifiable {
    let title: String
    let selected: Bool
    var children: [ShelfContextOption] = []
    let action: () -> Void
    var id: String { title }
}

private struct FilterButton: ButtonStyle {
    let active: Bool
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 24, weight: .bold))
            .foregroundStyle(focused || active ? .white : cyan)
            .padding(.horizontal, 25)
            .frame(height: 64)
            .background(
                focused ? Color.black.opacity(0.34) : active ? cyan.opacity(0.24) : .clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(cyan, lineWidth: focused ? 3 : active ? 1 : 2))
            .scaleEffect(focused ? 1.025 : 1)
            .shadow(color: focused ? cyan.opacity(0.48) : .clear, radius: 18)
            .brightness(configuration.isPressed ? -0.12 : 0)
            .animation(.easeOut(duration: 0.16), value: focused)
    }
}

private struct FireCard: View {
    let item: MediaItem
    var statusDot: Color? = nil
    var onSelect: () -> Void = {}
    var onRemove: (() -> Void)? = nil
    var requestFocus = false
    var contextOptions: [ShelfContextOption] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                ReliableArtwork(url: item.poster, title: item.title)
                    .frame(width: libraryCardWidth, height: libraryPosterHeight)
                    .scaleEffect(focused ? 1.025 : 1)
                    .saturation(focused ? 1.04 : 0.96)
                    .clipped()

                LinearGradient(
                    colors: [.clear, .clear, .black.opacity(0.28)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                HStack(spacing: 7) {
                    Text(item.kind == "tv" ? "SERIES" : "FILM")
                    if let year = item.year {
                        Text(String(year))
                    }
                }
                .font(.system(size: 11, weight: .bold))
                .tracking(1.15)
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(.black.opacity(0.28), in: Capsule())
                .padding(12)
            }
            .frame(width: libraryCardWidth, height: libraryPosterHeight)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if let statusDot {
                        Circle()
                            .fill(statusDot)
                            .frame(width: 8, height: 8)
                            .shadow(color: statusDot.opacity(0.65), radius: 4)
                    }
                    Text(item.title)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.96))

                HStack(spacing: 8) {
                    if item.kind == "tv", episodeLabel != "TV" {
                        Text(episodeLabel)
                    }
                    if let rating = item.rating {
                        Text(String(format: "★ %.1f", rating))
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
            }
            .frame(width: libraryCardWidth - 30, height: 66, alignment: .leading)
            .padding(.horizontal, 15)
            .background(Color.black.opacity(0.28))
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(focused ? cyan : .clear, lineWidth: 3)
        }
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .focusable(true)
        .focused($focused)
        .focusEffectDisabled()
        .onTapGesture(perform: onSelect)
        .contextMenu {
            ForEach(contextOptions) { option in
                if option.children.isEmpty {
                    Button(action: option.action) {
                        Label(option.title, systemImage: option.selected ? "checkmark.circle.fill" : "circle")
                    }
                } else {
                    Menu {
                        ForEach(option.children) { child in
                            Button(action: child.action) {
                                Label(child.title, systemImage: child.selected ? "checkmark.circle.fill" : "circle")
                            }
                        }
                    } label: {
                        Label(option.title, systemImage: option.selected ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                }
            }
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove from Previously Watched", systemImage: "trash")
                }
            }
        }
        .scaleEffect(focused ? 1.055 : 1)
        .offset(y: focused ? -12 : 0)
        .zIndex(focused ? 10 : 0)
        .shadow(color: .black.opacity(focused ? 0.62 : 0.4), radius: focused ? 30 : 12, y: focused ? 20 : 8)
        .animation(.spring(response: 0.3, dampingFraction: 0.78), value: focused)
        .onAppear { if requestFocus { focused = true } }
        .onChange(of: requestFocus) { _, shouldFocus in
            if shouldFocus { focused = true }
        }
    }
    private var episodeLabel: String { item.episode > 0 ? "S\(item.season) E\(item.episode)" : "TV" }
}

private struct CinematicBackdrop: View {
    let urls: [String]
    @State private var index = 0
    @State private var drift = false

    private var currentURL: String { urls.isEmpty ? "" : urls[index % urls.count] }

    var body: some View {
        ZStack {
            Color(red: 5/255, green: 7/255, blue: 10/255)
            AsyncImage(url: URL(string: currentURL)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Color.clear
                }
            }
            .id(currentURL)
            .scaleEffect(drift ? 1.12 : 1.02)
            .offset(x: drift ? -25 : 20, y: drift ? 8 : -10)
            .transition(.opacity)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 3.5), value: index)
        .task(id: urls) {
            drift = false
            withAnimation(.easeInOut(duration: 28).repeatForever(autoreverses: true)) { drift = true }
            guard urls.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(24))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 3.5)) { index = (index + 1) % urls.count }
            }
        }
    }
}

private struct CastStrip: View {
    let cast: [CastRecord]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Cast")
                .font(.system(size: 34, weight: .bold, design: .serif))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(cast) { person in
                        VStack(spacing: 10) {
                            ReliableArtwork(url: person.imageURL, title: person.name)
                                .frame(width: 104, height: 104)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(.white.opacity(0.2), lineWidth: 1))
                            VStack(spacing: 3) {
                                Text(person.name)
                                    .font(.system(size: 16, weight: .semibold))
                                    .lineLimit(1)
                                if !person.character.isEmpty {
                                    Text(person.character)
                                        .font(.system(size: 14, weight: .regular))
                                        .foregroundStyle(.white.opacity(0.56))
                                        .lineLimit(1)
                                }
                                if let count = person.episodeCount, count > 0 {
                                    Text("\(count) \(count == 1 ? "EPISODE" : "EPISODES")")
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(0.9)
                                        .foregroundStyle(cyan.opacity(0.82))
                                        .lineLimit(1)
                                }
                            }
                            .multilineTextAlignment(.center)
                        }
                        .frame(width: 142, height: 188)
                    }
                }
            }
        }
    }
}

private struct MovieDetailScreen: View {
    @EnvironmentObject private var api: APIClient
    @Environment(\.scenePhase) private var scenePhase
    let movie: MediaItem
    let close: () -> Void
    @State private var player: AVPlayer?
    @State private var trailerPlayer: AVPlayer?
    @State private var trailerURL: String
    @State private var playbackKey: String?
    @State private var playbackSubtitles: [PlaybackSubtitle] = []
    @State private var savedProgress: WatchProgress?
    @State private var loading = false
    @State private var playbackError: String?
    @State private var collection: MovieCollectionResponse?
    @State private var collectionLoading = true
    @State private var openedMovie: MediaItem?
    @State private var pickerResults: [MediaItem] = []
    @State private var pickerMember: MovieCollectionMember?
    @State private var importingMemberID: String?
    @State private var importProgress = 0.0
    @State private var importStatus = "QUEUED"
    @FocusState private var focusedMemberID: String?

    init(movie: MediaItem, close: @escaping () -> Void) {
        self.movie = movie
        self.close = close
        _trailerURL = State(initialValue: movie.trailerURL)
    }

    private var canResume: Bool {
        guard let progress = savedProgress else { return false }
        return progress.positionSeconds >= 10
            && (progress.durationSeconds <= 0 || progress.positionSeconds < progress.durationSeconds * 0.9)
    }
    private var artwork: [String] {
        Array(Set(([movie.backdrop] + movie.metadata.backdrops + movie.metadata.images).filter { !$0.isEmpty }))
    }
    private var timelineMembers: [MovieCollectionMember] {
        guard collection?.collection != nil, let members = collection?.members, members.count >= 2 else { return [] }
        return members.sorted {
            if $0.releaseDate == $1.releaseDate { return $0.tmdbID < $1.tmdbID }
            return $0.releaseDate < $1.releaseDate
        }
    }

    var body: some View {
        ZStack {
            CinematicBackdrop(urls: artwork.isEmpty ? [movie.poster] : artwork)
            LinearGradient(
                colors: [.black.opacity(0.08), Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.72), Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.98)],
                startPoint: .top,
                endPoint: .bottom
            ).ignoresSafeArea()

            GeometryReader { geometry in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 20) {
                        movieHero
                        if collectionLoading { CollectionTimelineSkeleton() }
                        else if !timelineMembers.isEmpty { collectionTimeline }
                    }
                    .frame(minHeight: geometry.size.height, alignment: .bottom)
                    .padding(.bottom, 44)
                }
                .scrollIndicators(.hidden)
            }
        }
        .ignoresSafeArea()
        .onExitCommand(perform: close)
        .onPlayPauseCommand { playFocusedTimelineMember() }
        .task(id: movie.contentKey) {
            async let progress = try? api.loadWatchProgress(movie.contentKey)
            async let fullTitle = try? api.loadTitle(movie.contentKey, refresh: true)
            do { collection = try await api.loadMovieCollection(movie.contentKey) }
            catch is CancellationError { return }
            catch { collection = nil }
            collectionLoading = false
            savedProgress = await progress
            if let refreshed = await fullTitle, !refreshed.trailerURL.isEmpty {
                trailerURL = refreshed.trailerURL
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            saveCurrentProgress()
            guard phase == .background, player != nil else { return }
            closePlayer()
            close()
        }
        .fullScreenCover(item: $openedMovie) { selected in
            MovieDetailScreen(movie: selected, close: { openedMovie = nil })
                .environmentObject(api)
        }
        .fullScreenCover(isPresented: Binding(
            get: { player != nil },
            set: { if !$0 { closePlayer() } }
        )) {
            if let player, let playbackKey {
                SystemPlayer(
                    player: player,
                    contentKey: playbackKey,
                    subtitles: playbackSubtitles,
                    mediaTitle: movie.year.map { "\(movie.title) (\($0))" } ?? movie.title,
                    mediaDescription: movie.overview,
                    mediaArtworkURL: movie.poster
                )
                    .environmentObject(api)
                    .ignoresSafeArea()
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { trailerPlayer != nil },
            set: { if !$0 { closeTrailer() } }
        )) {
            if let trailerPlayer {
                NativeTrailerPlayer(player: trailerPlayer)
                    .ignoresSafeArea()
            }
        }
        .overlay {
            if let member = pickerMember {
                CollectionProviderPicker(
                    title: member.title,
                    results: pickerResults,
                    cancel: { pickerMember = nil; pickerResults = [] },
                    select: { selected in
                        pickerMember = nil
                        pickerResults = []
                        importProviderResult(selected, for: member)
                    }
                )
            }
        }
    }

    private var movieHero: some View {
        HStack(alignment: .bottom, spacing: 38) {
            ReliableArtwork(url: movie.poster, title: movie.title)
                .frame(width: 278, height: 410)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.18), lineWidth: 1))
                .shadow(color: .black.opacity(0.7), radius: 28, y: 18)

            VStack(alignment: .leading, spacing: 14) {
                Text("FEATURE FILM")
                    .font(.system(size: 14, weight: .bold))
                    .tracking(2.4)
                    .foregroundStyle(cyan.opacity(0.9))
                Text(movie.title)
                    .font(.system(size: 58, weight: .bold, design: .serif))
                    .lineLimit(2)
                HStack(spacing: 18) {
                    if !movie.genres.isEmpty { Text(movie.genres.uppercased()) }
                    if let rating = movie.rating { Text(String(format: "★ %.1f", rating)).foregroundStyle(.yellow) }
                    if let year = movie.year { Text(String(year)) }
                    if !movie.runtime.isEmpty { Text(movie.runtime.uppercased()) }
                }
                .font(.system(size: 15, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(.white.opacity(0.68))
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(Color.black.opacity(0.26), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 1))

                VStack(alignment: .leading, spacing: 16) {
                    Text(movie.overview.isEmpty ? "No description is stored for this movie." : movie.overview)
                        .font(.system(size: 21, weight: .regular))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(4)
                        .frame(maxWidth: 900, alignment: .leading)
                    if let progress = savedProgress, canResume, progress.durationSeconds > 0 {
                        ProgressView(value: min(progress.positionSeconds / progress.durationSeconds, 1))
                            .tint(cyan)
                            .frame(maxWidth: 620)
                    }
                    HStack(spacing: 14) {
                        Button(loading ? "LOADING…" : canResume ? "RESUME" : "PLAY") { play(movie.contentKey, resume: true) }
                            .buttonStyle(FilterButton(active: true)).focusEffectDisabled().disabled(loading)
                        if !trailerURL.isEmpty {
                            Button("TRAILER") { playTrailer() }
                                .buttonStyle(FilterButton(active: false)).focusEffectDisabled()
                        }
                    }
                }
                .padding(22)
                .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.09), lineWidth: 1))
            }
            .frame(maxWidth: 1_020, alignment: .leading)
            Spacer()
        }
        .frame(minHeight: 470, alignment: .bottom)
        .padding(.horizontal, 64)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private var collectionTimeline: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(collection?.collection?.name.uppercased() ?? "COLLECTION")
                    .font(.system(size: 24, weight: .bold, design: .serif))
                Text("TIMELINE")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.8)
                    .foregroundStyle(cyan)
            }
            .padding(.horizontal, 64)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 64) {
                        ForEach(timelineMembers) { member in
                            CollectionTimelineCard(
                                member: member,
                                current: member.contentKey == movie.contentKey,
                                focused: focusedMemberID == member.id,
                                importing: importingMemberID == member.id,
                                progress: importProgress,
                                status: importStatus,
                                select: { selectCollectionMember(member) }
                            )
                            .id(member.id)
                            .focused($focusedMemberID, equals: member.id)
                        }
                    }
                    .padding(.horizontal, 108)
                    .padding(.top, 34)
                    .padding(.bottom, 24)
                    .background(alignment: .bottom) {
                        Rectangle().fill(cyan.opacity(0.32)).frame(height: 2)
                            .shadow(color: cyan.opacity(0.6), radius: 8).offset(y: -42)
                    }
                }
                .onAppear {
                    let current = timelineMembers.first(where: { $0.contentKey == movie.contentKey })?.id
                        ?? timelineMembers.first?.id
                    guard let current else { return }
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(current, anchor: .center)
                    }
                }
            }
        }
    }

    private func selectCollectionMember(_ member: MovieCollectionMember) {
        guard importingMemberID == nil else { return }
        if member.contentKey == movie.contentKey { return }
        if member.inDatabase, member.playable, let key = member.contentKey {
            Task { if let title = try? await api.loadTitle(key) { openedMovie = title } }
        } else {
            Task {
                importingMemberID = member.id
                importProgress = 3
                importStatus = "LOADING DETAILS"
                let metadata: MediaItem?
                if let key = member.contentKey {
                    metadata = try? await api.loadTitle(key, refresh: true)
                } else {
                    metadata = nil
                }
                if let metadata, metadata.playable {
                    importingMemberID = nil
                    openedMovie = metadata
                    return
                }
                let resolvedQuery = metadata?.providerSearchQuery ?? ""
                let query = resolvedQuery.isEmpty ? member.providerSearchQuery : resolvedQuery
                importProgress = 7
                importStatus = "SEARCHING PROVIDER"
                guard let search = try? await api.searchProvider(query),
                      let match = exactCollectionProviderMatch(in: search.results, member: member) else {
                    importStatus = "NO EXACT MATCH"
                    try? await Task.sleep(for: .seconds(2))
                    importingMemberID = nil
                    importProgress = 0
                    return
                }
                importProviderResult(match, for: member)
            }
        }
    }

    private func exactCollectionProviderMatch(in results: [MediaItem], member: MovieCollectionMember) -> MediaItem? {
        let normalized = member.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return results.first {
            $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .trimmingCharacters(in: .whitespacesAndNewlines) == normalized
        }
    }

    private func importProviderResult(_ selected: MediaItem, for member: MovieCollectionMember) {
        Task {
            importingMemberID = member.id
            importProgress = 0
            importStatus = "QUEUED"
            defer { importingMemberID = nil; importProgress = 0; importStatus = "QUEUED" }
            do {
                try await api.importCollectionCard(providerContentKey: selected.contentKey) { percent, status, message in
                    importProgress = max(importProgress, percent)
                    importStatus = (message?.isEmpty == false ? message! : status.replacingOccurrences(of: "_", with: " ")).uppercased()
                }
                for _ in 0..<20 {
                    let collections = try await api.loadCollections()
                    let collectionMemberReady = collections
                        .flatMap(\.members)
                        .contains(where: {
                            $0.tmdbID == member.tmdbID && $0.inDatabase && $0.playable
                        })
                    collection = try await api.loadMovieCollection(movie.contentKey)
                    if collectionMemberReady {
                        if let importedKey = collections
                            .flatMap(\.members)
                            .first(where: { $0.tmdbID == member.tmdbID && $0.playable })?.contentKey,
                           let imported = try? await api.loadTitle(importedKey, refresh: true) {
                            api.promoteImportedTitle(imported)
                        }
                        importProgress = 100
                        importStatus = "READY"
                        break
                    }
                    importStatus = "UPDATING COLLECTION"
                    try await Task.sleep(for: .seconds(1))
                }
            } catch { }
        }
    }

    private func playFocusedTimelineMember() {
        guard let id = focusedMemberID,
              let member = timelineMembers.first(where: { $0.id == id }),
              member.playable, let key = member.contentKey else { return }
        play(key, resume: key == movie.contentKey)
    }

    private func play(_ key: String, resume: Bool) {
        saveCurrentProgress()
        destroyPlaybackPlayer(&player)
        playbackKey = nil
        Task {
            loading = true
            playbackError = nil
            defer { loading = false }
            do {
                let playback = try await api.loadPlayback(key)
                let progress = resume ? try await api.loadWatchProgress(key) : nil
                let newPlayer = try makePlaybackPlayer(response: playback)
                playbackKey = key
                playbackSubtitles = playback.subtitles
                player = newPlayer
                if let progress, progress.positionSeconds > 5 {
                    await newPlayer.seek(to: CMTime(seconds: progress.positionSeconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
                newPlayer.play()
            } catch { playbackError = error.localizedDescription }
        }
    }

    private func saveCurrentProgress() {
        guard let player, let playbackKey else { return }
        let position = player.currentTime().seconds
        let duration = reliablePlaybackDuration(for: player)
        Task { await api.saveWatchProgress(playbackKey, position: position, duration: duration) }
    }

    private func closePlayer() {
        saveCurrentProgress()
        destroyPlaybackPlayer(&player)
        playbackKey = nil
        playbackSubtitles = []
        Task { savedProgress = try? await api.loadWatchProgress(movie.contentKey) }
    }

    private func playTrailer() {
        guard let url = URL(string: trailerURL),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            playbackError = "The trailer URL is invalid."
            return
        }
        trailerPlayer?.pause()
        trailerPlayer?.replaceCurrentItem(with: nil)
        let newPlayer = AVPlayer(playerItem: AVPlayerItem(url: url))
        trailerPlayer = newPlayer
        newPlayer.play()
    }

    private func closeTrailer() {
        trailerPlayer?.pause()
        trailerPlayer?.replaceCurrentItem(with: nil)
        trailerPlayer = nil
    }
}

private struct NativeTrailerPlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.player = player
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Void) {
        controller.player?.pause()
        controller.player = nil
    }
}

private struct CollectionTimelineCard: View {
    let member: MovieCollectionMember
    let current: Bool
    let focused: Bool
    let importing: Bool
    let progress: Double
    let status: String
    let select: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                ReliableArtwork(url: member.poster, title: member.title)
                    .frame(width: 176, height: 258)
                    .clipped()
                    .opacity(member.playable ? 1 : 0.58)
                if importing {
                    Color.black.opacity(0.64)
                    VStack(spacing: 10) {
                        if progress < 10 {
                            ProgressView().controlSize(.large).tint(cyan)
                        }
                        ProgressView(value: progress, total: 100).tint(cyan).frame(width: 132)
                        Text("\(Int(progress.rounded()))%")
                        Text(status).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                }
            }
            .frame(width: 176, height: 258)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(current ? Color.green : .white.opacity(0.14), lineWidth: current ? 3 : 1))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(focused ? cyan : .clear, lineWidth: 3))
            Text(member.title)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1)
                .frame(width: 204)
            HStack(spacing: 8) {
                Text(member.year.map(String.init) ?? "—")
                Text(member.playable ? (current ? "CURRENT" : "PLAY") : "FIND")
                    .foregroundStyle(current ? .green : cyan)
            }
            .font(.system(size: 11, weight: .bold))
            .tracking(0.8)
            Circle().fill(current ? Color.green : cyan).frame(width: 14, height: 14)
                .shadow(color: current ? .green : cyan, radius: focused ? 10 : 5)
        }
        .focusable(true)
        .focusEffectDisabled()
        .onTapGesture(perform: select)
        .offset(y: current ? -16 : 0)
        .scaleEffect((current ? 1.035 : 1) * (focused ? 1.045 : 1))
        .offset(y: focused ? -8 : 0)
        .zIndex(focused ? 50 : (current ? 20 : 0))
        .shadow(color: focused ? cyan.opacity(0.48) : .clear, radius: 24, y: 14)
        .animation(.spring(response: 0.3, dampingFraction: 0.76), value: focused)
        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .accessibilityLabel("\(member.title), \(member.year.map(String.init) ?? "year unavailable"), \(member.playable ? "available" : "not available"), \(current ? "current movie" : "collection movie")")
    }
}

private struct CollectionTimelineSkeleton: View {
    var body: some View {
        HStack(spacing: 64) {
            ForEach(0..<5, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 15).fill(.white.opacity(0.055)).frame(width: 176, height: 258)
            }
        }
        .redacted(reason: .placeholder).opacity(0.7).padding(.vertical, 42)
    }
}

private struct CollectionProviderPicker: View {
    let title: String
    let results: [MediaItem]
    let cancel: () -> Void
    let select: (MediaItem) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.94).ignoresSafeArea()
            VStack(spacing: 34) {
                Text(title).font(.system(size: 44, weight: .black))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 28) {
                        ForEach(results) { item in FireCard(item: item, onSelect: { select(item) }) }
                    }.padding(.horizontal, 100).padding(.vertical, 40)
                }
                Button("BACK", action: cancel).buttonStyle(FilterButton(active: false)).focusEffectDisabled()
            }
        }
        .onExitCommand(perform: cancel)
    }
}

private enum TVDetailFocus: Hashable {
    case season(Int)
    case episode(String)
    case completedEpisode(String)
    case completedRestart(String)
}

private struct TVShowDetailScreen: View {
    @EnvironmentObject private var api: APIClient
    @Environment(\.scenePhase) private var scenePhase
    let show: MediaItem
    let episodes: [EpisodeRecord]
    let close: () -> Void
    @State private var selectedSeason = 0
    @State private var player: AVPlayer?
    @State private var trailerPlayer: AVPlayer?
    @State private var playbackKey: String?
    @State private var playbackSubtitles: [PlaybackSubtitle] = []
    @State private var activeEpisode: EpisodeRecord?
    @State private var playbackError: String?
    @State private var loadingEpisode: String?
    @State private var localEpisodeProgress: [String: Double] = [:]
    @State private var locallyCompletedEpisodes: Set<String> = []
    @State private var locallyUnwatchedEpisodes: Set<String> = []
    @State private var choseInitialEpisode = false
    @FocusState private var focusedDetailControl: TVDetailFocus?

    private var seasons: [Int] { Array(Set(episodes.map(\.season))).sorted() }
    private var visibleEpisodes: [EpisodeRecord] {
        episodes.filter { $0.season == selectedSeason }.sorted { $0.episode < $1.episode }
    }
    private var artwork: [String] {
        // Set iteration has no stable order. Rebuilding it during focus changes made
        // the slideshow's task ID look new and restarted the background sequence.
        var seen = Set<String>()
        return ([show.backdrop] + show.metadata.backdrops + show.metadata.images)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    private func isCompleted(_ episode: EpisodeRecord) -> Bool {
        if locallyUnwatchedEpisodes.contains(episode.id) { return false }
        return locallyCompletedEpisodes.contains(episode.id)
            || episode.watched
            || (localEpisodeProgress[episode.id] ?? episode.progressPercent ?? 0) >= 90
    }
    private var completedSeasons: Set<Int> {
        Set(seasons.filter { season in
            let seasonEpisodes = episodes.filter { $0.season == season }
            return !seasonEpisodes.isEmpty
                && seasonEpisodes.allSatisfy { $0.isPlaybackAvailable && isCompleted($0) }
        })
    }
    private var firstEpisodeFocus: TVDetailFocus? {
        if let first = visibleEpisodes.first {
            return isCompleted(first) ? .completedEpisode(first.id) : .episode(first.id)
        }
        return nil
    }

    var body: some View {
        ZStack {
            CinematicBackdrop(urls: artwork.isEmpty ? [show.poster] : artwork)
            .overlay(Color(red: 5/255, green: 7/255, blue: 10/255).opacity(0.52).ignoresSafeArea())
            VStack(alignment: .leading, spacing: 18) {
                hero
                episodeSection
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .padding(.bottom, 28)
        }
        .ignoresSafeArea()
        .onExitCommand(perform: close)
        .onAppear { if selectedSeason == 0 { selectedSeason = seasons.first ?? 0 } }
        .task {
            await refreshAllWatchProgress()
            chooseInitialEpisode()
        }
        .fullScreenCover(isPresented: Binding(
            get: { player != nil },
            set: { if !$0 { closePlayer() } }
        )) {
            if let player, let playbackKey {
                SystemPlayer(
                    player: player,
                    contentKey: playbackKey,
                    subtitles: playbackSubtitles,
                    mediaTitle: {
                        let title = activeEpisode.map { "\(show.title) — \($0.title)" } ?? show.title
                        return show.year.map { "\(title) (\($0))" } ?? title
                    }(),
                    mediaDescription: activeEpisode?.description ?? show.overview,
                    mediaArtworkURL: activeEpisode.flatMap {
                        $0.thumbnailURL.isEmpty ? nil : $0.thumbnailURL
                    } ?? show.poster
                ) {
                    playNextEpisode()
                }
                    .environmentObject(api)
                    .ignoresSafeArea()
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { trailerPlayer != nil },
            set: { if !$0 { closeTrailer() } }
        )) {
            if let trailerPlayer {
                NativeTrailerPlayer(player: trailerPlayer)
                    .ignoresSafeArea()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            saveCurrentProgress()
            guard phase == .background, player != nil else { return }
            closePlayer()
            close()
        }
    }

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                Text("TV SERIES")
                    .font(.system(size: 16, weight: .bold))
                    .tracking(2.6)
                    .foregroundStyle(.white.opacity(0.62))
                Text(show.title)
                    .font(.system(size: 54, weight: .bold, design: .serif))
                    .lineLimit(1)
                HStack(spacing: 14) {
                    if let year = show.year { DetailFact(text: String(year)) }
                    if let rating = show.rating { DetailFact(text: String(format: "★ %.1f", rating), accent: .yellow, strongAccent: true) }
                    if !show.genres.isEmpty { DetailFact(text: show.genres) }
                }
                if !show.overview.isEmpty {
                    Text(show.overview)
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                        .frame(maxWidth: 1_180, alignment: .leading)
                }
            }
            .frame(maxWidth: 1_300, alignment: .leading)
            Spacer(minLength: 0)
            if !show.trailerURL.isEmpty {
                Button { playTrailer() } label: {
                    Label("Trailer", systemImage: "film")
                }
                .buttonStyle(DetailGlassButton(primary: false))
                .focusEffectDisabled()
            }
        }
        .padding(.horizontal, 72)
        .padding(.top, 46)
        .padding(.bottom, 4)
    }

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Episodes")
                        .font(.system(size: 34, weight: .bold, design: .serif))
                    Text("SEASON \(selectedSeason)  ·  \(visibleEpisodes.count) EPISODES")
                        .font(.system(size: 15, weight: .bold)).tracking(1.5).foregroundStyle(.white.opacity(0.56))
                }
                Spacer()
                Text("\(seasons.count) SEASONS")
                    .font(.system(size: 15, weight: .bold)).tracking(1.4).foregroundStyle(.white.opacity(0.46))
            }
            SeasonPosterRail(
                seasons: seasons,
                seasonMetadata: show.metadata.seasons,
                selectedSeason: $selectedSeason,
                completedSeasons: completedSeasons,
                focusedDetailControl: $focusedDetailControl,
                setSeasonWatched: setSeasonWatched,
                moveToEpisodes: {
                    if let firstEpisodeFocus { focusedDetailControl = firstEpisodeFocus }
                }
            )
            if episodes.isEmpty {
                Text("No episodes are stored for this show in the database.")
                    .font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                    .padding(.vertical, 30)
            } else {
                EpisodeTree(
                    episodes: visibleEpisodes,
                    progress: localEpisodeProgress,
                    completed: locallyCompletedEpisodes,
                    unwatched: locallyUnwatchedEpisodes,
                    loadingEpisodeID: loadingEpisode,
                    play: { play($0) },
                    restart: { play($0, resume: false) },
                    setWatched: setEpisodeWatched,
                    focusedDetailControl: $focusedDetailControl,
                    moveToSeason: { focusedDetailControl = .season(selectedSeason) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if let playbackError {
                Text(playbackError).font(.system(size: 20, weight: .bold)).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 72)
    }

    private func play(_ episode: EpisodeRecord, resume: Bool = true) {
        guard episode.isPlaybackAvailable else {
            playbackError = episode.availabilityMessage.isEmpty
                ? "NOT OUT YET"
                : episode.availabilityMessage.uppercased()
            return
        }
        saveCurrentProgress()
        destroyPlaybackPlayer(&player)
        playbackKey = nil
        activeEpisode = nil
        Task {
            loadingEpisode = episode.id
            playbackError = nil
            defer { loadingEpisode = nil }
            do {
                let contentKey = contentKey(for: episode)
                let playback = try await api.loadPlayback(contentKey)
                let savedProgress = resume ? try await api.loadWatchProgress(contentKey) : nil
                let newPlayer = try makePlaybackPlayer(response: playback)
                playbackKey = contentKey
                playbackSubtitles = playback.subtitles
                activeEpisode = episode
                player = newPlayer
                if let savedProgress, savedProgress.positionSeconds > 5 {
                    await newPlayer.seek(
                        to: CMTime(seconds: savedProgress.positionSeconds, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                }
                newPlayer.play()
            } catch {
                playbackError = "PLAYBACK FAILED: \(error.localizedDescription)"
            }
        }
    }

    private func contentKey(for episode: EpisodeRecord) -> String {
        episode.episodeKey ?? "\(show.contentKey):s\(episode.season):e\(episode.episode)"
    }

    private func refreshWatchProgress(for seasonEpisodes: [EpisodeRecord]) async {
        await withTaskGroup(of: (String, WatchProgress?).self) { group in
            for episode in seasonEpisodes {
                let id = episode.id
                let key = contentKey(for: episode)
                group.addTask { (id, try? await api.loadWatchProgress(key)) }
            }
            for await (id, saved) in group {
                guard let saved, saved.durationSeconds > 0 else { continue }
                let percent = min(max((saved.positionSeconds / saved.durationSeconds) * 100, 0), 100)
                localEpisodeProgress[id] = percent
                if percent >= 90 {
                    locallyCompletedEpisodes.insert(id)
                    locallyUnwatchedEpisodes.remove(id)
                } else {
                    locallyCompletedEpisodes.remove(id)
                    locallyUnwatchedEpisodes.insert(id)
                }
            }
        }
    }

    private func refreshAllWatchProgress() async {
        guard let history = try? await api.loadWatchHistory(for: show.contentKey) else {
            await refreshWatchProgress(for: episodes)
            return
        }
        for entry in history {
            guard let rawKey = entry.episodeKey, !rawKey.isEmpty else { continue }
            let parts = rawKey.split(separator: ":")
            guard parts.count == 3,
                  let season = Int(parts[1]),
                  let episodeNumber = Int(parts[2]),
                  let episode = episodes.first(where: {
                      $0.season == season && $0.episode == episodeNumber
                  }), entry.durationSeconds > 0 else { continue }
            let percent = min(max(
                (entry.positionSeconds / entry.durationSeconds) * 100,
                0
            ), 100)
            localEpisodeProgress[episode.id] = percent
            if entry.completed || percent >= 90 {
                locallyCompletedEpisodes.insert(episode.id)
                locallyUnwatchedEpisodes.remove(episode.id)
            } else {
                locallyCompletedEpisodes.remove(episode.id)
                locallyUnwatchedEpisodes.insert(episode.id)
            }
        }
    }

    private func chooseInitialEpisode() {
        guard !choseInitialEpisode else { return }
        choseInitialEpisode = true
        let regularEpisodes = episodes.contains(where: { $0.season > 0 })
            ? episodes.filter { $0.season > 0 }
            : episodes
        let ordered = regularEpisodes.sorted {
            ($0.season, $0.episode) < ($1.season, $1.episode)
        }
        guard let target = ordered.first(where: { !isCompleted($0) }) ?? ordered.last else {
            return
        }
        selectedSeason = target.season
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            focusedDetailControl = isCompleted(target)
                ? .completedEpisode(target.id)
                : .episode(target.id)
        }
    }

    private func setEpisodeWatched(_ episode: EpisodeRecord, watched: Bool) {
        applyWatchState(episode, watched: watched)
        Task {
            do {
                try await api.setWatched(contentKey(for: episode), watched: watched)
            } catch {
                playbackError = "WATCH STATUS FAILED: \(error.localizedDescription)"
                await refreshWatchProgress(for: [episode])
            }
        }
    }

    private func setSeasonWatched(_ season: Int, watched: Bool) {
        let seasonEpisodes = episodes.filter {
            $0.season == season && $0.isPlaybackAvailable
        }
        guard !seasonEpisodes.isEmpty else { return }
        seasonEpisodes.forEach { applyWatchState($0, watched: watched) }
        Task {
            do {
                for episode in seasonEpisodes {
                    try await api.setWatched(contentKey(for: episode), watched: watched)
                }
            } catch {
                playbackError = "SEASON WATCH STATUS FAILED: \(error.localizedDescription)"
                await refreshWatchProgress(for: seasonEpisodes)
            }
        }
    }

    private func applyWatchState(_ episode: EpisodeRecord, watched: Bool) {
        localEpisodeProgress[episode.id] = watched ? 100 : 0
        if watched {
            locallyCompletedEpisodes.insert(episode.id)
            locallyUnwatchedEpisodes.remove(episode.id)
        } else {
            locallyCompletedEpisodes.remove(episode.id)
            locallyUnwatchedEpisodes.insert(episode.id)
        }
    }

    private func saveCurrentProgress() {
        guard let player, let playbackKey else { return }
        let position = player.currentTime().seconds
        let duration = reliablePlaybackDuration(for: player)
        if let activeEpisode, duration.isFinite, duration > 0, position.isFinite {
            let percent = min(max((position / duration) * 100, 0), 100)
            localEpisodeProgress[activeEpisode.id] = percent
            if percent >= 90 {
                locallyCompletedEpisodes.insert(activeEpisode.id)
                locallyUnwatchedEpisodes.remove(activeEpisode.id)
            }
        }
        Task { await api.saveWatchProgress(playbackKey, position: position, duration: duration) }
    }

    private func closePlayer() {
        saveCurrentProgress()
        destroyPlaybackPlayer(&player)
        playbackKey = nil
        playbackSubtitles = []
        activeEpisode = nil
    }

    private func playTrailer() {
        guard let url = URL(string: show.trailerURL),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            playbackError = "The trailer URL is invalid."
            return
        }
        trailerPlayer?.pause()
        trailerPlayer?.replaceCurrentItem(with: nil)
        let newPlayer = AVPlayer(playerItem: AVPlayerItem(url: url))
        trailerPlayer = newPlayer
        newPlayer.play()
    }

    private func closeTrailer() {
        trailerPlayer?.pause()
        trailerPlayer?.replaceCurrentItem(with: nil)
        trailerPlayer = nil
    }

    private func playNextEpisode() {
        guard let activeEpisode else { return }
        let ordered = episodes.sorted {
            ($0.season, $0.episode) < ($1.season, $1.episode)
        }
        guard let index = ordered.firstIndex(where: { $0.id == activeEpisode.id }), index + 1 < ordered.count else {
            closePlayer()
            return
        }
        let next = ordered[index + 1]
        closePlayer()
        selectedSeason = next.season
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            play(next)
        }
    }
}

private struct DetailFact: View {
    let text: String
    var accent: Color = .white
    var strongAccent = false

    var body: some View {
        Text(text)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(accent.opacity(strongAccent ? 1 : 0.78))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(.white.opacity(0.1), in: Capsule())
    }
}

private struct DetailGlassButton: ButtonStyle {
    let primary: Bool
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(primary ? Color.black : Color.white)
            .padding(.horizontal, 24)
            .frame(height: 58)
            .background(
                primary ? cyan.opacity(focused ? 1 : 0.86) : cyan.opacity(focused ? 0.32 : 0.12),
                in: Capsule()
            )
            .overlay(Capsule().stroke(focused ? cyan : .clear, lineWidth: 2))
            .scaleEffect(focused ? 1.025 : 1)
            .shadow(color: focused ? cyan.opacity(0.25) : .clear, radius: 10)
            .brightness(configuration.isPressed ? -0.1 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: focused)
    }
}

private struct SeasonPosterRail: View {
    let seasons: [Int]
    let seasonMetadata: [SeasonRecord]
    @Binding var selectedSeason: Int
    let completedSeasons: Set<Int>
    @FocusState.Binding var focusedDetailControl: TVDetailFocus?
    let setSeasonWatched: (Int, Bool) -> Void
    let moveToEpisodes: () -> Void
    @State private var activeCardFlipping = false

    private func poster(for season: Int) -> String {
        seasonMetadata.first(where: { $0.season == season })?.poster ?? ""
    }

    private func selectSeason(_ season: Int) {
        guard season != selectedSeason else { return }
        selectedSeason = season
        withAnimation(.easeOut(duration: 0.13)) { activeCardFlipping = true }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.7)) { activeCardFlipping = false }
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(seasons, id: \.self) { season in
                    let active = selectedSeason == season
                    let focused = focusedDetailControl == .season(season)
                    SeasonDeckCard(
                        season: season,
                        poster: poster(for: season),
                        active: active,
                        focused: focused,
                        completed: completedSeasons.contains(season)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .focusable(true)
                    .focused($focusedDetailControl, equals: .season(season))
                    .focusEffectDisabled()
                    .onTapGesture { selectSeason(season) }
                    .contextMenu {
                        Button {
                            setSeasonWatched(season, !completedSeasons.contains(season))
                        } label: {
                            Label(
                                completedSeasons.contains(season)
                                    ? "Mark Season Unwatched"
                                    : "Mark Season Watched",
                                systemImage: completedSeasons.contains(season)
                                    ? "arrow.counterclockwise"
                                    : "checkmark.circle.fill"
                            )
                        }
                    }
                    .scaleEffect(focused ? 1.04 : (active ? 1.02 : 0.94))
                    .offset(y: active ? -4 : 0)
                    .rotation3DEffect(
                        .degrees(active && activeCardFlipping ? -18 : 0),
                        axis: (x: 0, y: 1, z: 0),
                        perspective: 0.72
                    )
                    .zIndex(focused ? 10 : (active ? 5 : 0))
                    .opacity(active || focused ? 1 : 0.72)
                    .shadow(color: focused ? cyan.opacity(0.38) : .black.opacity(0.25), radius: focused ? 14 : 8, y: 8)
                    .animation(.spring(response: 0.32, dampingFraction: 0.75), value: selectedSeason)
                    .onMoveCommand { direction in
                        if direction == .down { moveToEpisodes() }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
        }
        .frame(height: 216)
        .onChange(of: focusedDetailControl) { _, target in
            if let target, case let .season(season) = target { selectSeason(season) }
        }
    }
}

private struct SeasonDeckCard: View {
    let season: Int
    let poster: String
    let active: Bool
    let focused: Bool
    let completed: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ReliableArtwork(url: poster, title: "Season \(season)")
            LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
            Text("S\(season)")
                .font(.system(size: 20, weight: .bold))
                .padding(13)
        }
        .frame(width: 132, height: 180)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(focused ? cyan.opacity(0.10) : .clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(focused ? cyan : .clear, lineWidth: 2)
        }
        .overlay(alignment: .topTrailing) {
            if completed {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .black))
                    .foregroundStyle(.black)
                    .frame(width: 32, height: 32)
                    .background(Color(red: 0.28, green: 0.88, blue: 0.56), in: Circle())
                    .shadow(color: .black.opacity(0.55), radius: 8, y: 3)
                    .padding(10)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .shadow(
            color: focused ? cyan.opacity(0.34) : .black.opacity(active ? 0.34 : 0.18),
            radius: focused ? 16 : (active ? 12 : 7),
            y: focused ? 9 : (active ? 8 : 4)
        )
    }
}

private struct EpisodeTree: View {
    let episodes: [EpisodeRecord]
    let progress: [String: Double]
    let completed: Set<String>
    let unwatched: Set<String>
    let loadingEpisodeID: String?
    let play: (EpisodeRecord) -> Void
    let restart: (EpisodeRecord) -> Void
    let setWatched: (EpisodeRecord, Bool) -> Void
    @FocusState.Binding var focusedDetailControl: TVDetailFocus?
    let moveToSeason: () -> Void
    @State private var expandedCompletedEpisodes: Set<String> = []

    private func isCompleted(_ episode: EpisodeRecord) -> Bool {
        if unwatched.contains(episode.id) { return false }
        return completed.contains(episode.id)
            || episode.watched
            || (progress[episode.id] ?? episode.progressPercent ?? 0) >= 90
    }
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 8) {
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    if isCompleted(episode) {
                        CompletedEpisodeRow(
                            episode: episode,
                            expanded: expandedCompletedEpisodes.contains(episode.id),
                            restart: { restart(episode) },
                            markUnwatched: { setWatched(episode, false) },
                            focusedDetailControl: $focusedDetailControl,
                            movesUpToSeason: index == 0,
                            moveToSeason: moveToSeason,
                            toggleExpanded: {
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
                                    if expandedCompletedEpisodes.contains(episode.id) {
                                        expandedCompletedEpisodes.remove(episode.id)
                                    } else {
                                        expandedCompletedEpisodes.insert(episode.id)
                                    }
                                }
                            }
                        )
                    } else if !episode.isPlaybackAvailable {
                        LockedEpisodeRow(
                            episode: episode,
                            focusedDetailControl: $focusedDetailControl,
                            movesUpToSeason: index == 0,
                            moveToSeason: moveToSeason
                        )
                    } else {
                        EpisodeTreeLeaf(
                            episode: episode,
                            progressPercent: progress[episode.id] ?? episode.progressPercent ?? 0,
                            loading: loadingEpisodeID == episode.id,
                            play: { play(episode) },
                            markWatched: { setWatched(episode, true) },
                            focusedDetailControl: $focusedDetailControl,
                            movesUpToSeason: index == 0,
                            moveToSeason: moveToSeason
                        )
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .focusSection()
        .background(Color.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

}

private struct CompletedEpisodeRow: View {
    @EnvironmentObject private var api: APIClient
    let episode: EpisodeRecord
    let expanded: Bool
    let restart: () -> Void
    let markUnwatched: () -> Void
    @FocusState.Binding var focusedDetailControl: TVDetailFocus?
    let movesUpToSeason: Bool
    let moveToSeason: () -> Void
    let toggleExpanded: () -> Void

    private var focused: Bool { focusedDetailControl == .completedEpisode(episode.id) }
    private var restartFocused: Bool { focusedDetailControl == .completedRestart(episode.id) }
    private let completedGreen = Color(red: 0.28, green: 0.88, blue: 0.56)
    private var releaseText: String {
        guard let source = episode.airDate, source.count >= 10 else { return "RELEASE DATE TBA" }
        let parts = source.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return source }
        let month = DateFormatter().monthSymbols[parts[1] - 1].uppercased()
        return "RELEASED \(month) \(parts[2]), \(parts[0])"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .black))
                    .foregroundStyle(.black)
                    .frame(width: 30, height: 30)
                    .background(completedGreen, in: Circle())
                Text("COMPLETED")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(completedGreen)
                Text("E\(episode.episode)")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white.opacity(0.62))
                Text(episode.title)
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(expanded ? "COLLAPSE" : "EXPAND")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.3)
                    .foregroundStyle(focused ? cyan : .white.opacity(0.48))
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(focused ? cyan : .white.opacity(0.52))
            }
            .padding(.horizontal, 16)
            .frame(height: 58)
            .contentShape(Rectangle())
            .focusable(true)
            .focused($focusedDetailControl, equals: .completedEpisode(episode.id))
            .focusEffectDisabled()
            .onTapGesture(perform: toggleExpanded)
            .onMoveCommand { direction in
                if direction == .up, movesUpToSeason { moveToSeason() }
            }

            if expanded {
                HStack(spacing: 18) {
                    ZStack(alignment: .bottomLeading) {
                        ReliableArtwork(url: episode.thumbnailURL, title: episode.title)
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                        Text("E\(episode.episode)")
                            .font(.system(size: 15, weight: .bold))
                            .padding(9)
                    }
                    .frame(width: 194, height: 110)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 7) {
                        Text(episode.description.isEmpty ? "No episode description available." : episode.description)
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(3)
                        Text(releaseText)
                            .font(.system(size: 12, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(.white.opacity(0.48))
                    }
                    Spacer(minLength: 16)
                    Button(action: restart) {
                        Label("Restart", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(DetailGlassButton(primary: false))
                    .focusEffectDisabled()
                    .focused($focusedDetailControl, equals: .completedRestart(episode.id))
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background((focused || restartFocused) ? cyan.opacity(0.12) : Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke((focused || restartFocused) ? cyan : .clear, lineWidth: 2))
        .shadow(color: focused ? cyan.opacity(0.18) : .clear, radius: 12, y: 5)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: expanded)
        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: focused)
        .contextMenu {
            Button(action: markUnwatched) {
                Label("Mark Episode Unwatched", systemImage: "arrow.counterclockwise")
            }
            Button {
                Task { await api.reportMaintenanceIssue(episode.id, issue: "playback") }
            } label: {
                Label("Report Playback Problem", systemImage: "exclamationmark.triangle")
            }
            Button {
                Task { await api.reportMaintenanceIssue(episode.id, issue: "subtitle") }
            } label: {
                Label("Report Subtitle Problem", systemImage: "captions.bubble")
            }
        }
    }
}

private struct LockedEpisodeRow: View {
    @EnvironmentObject private var api: APIClient
    let episode: EpisodeRecord
    @FocusState.Binding var focusedDetailControl: TVDetailFocus?
    let movesUpToSeason: Bool
    let moveToSeason: () -> Void

    private var focused: Bool { focusedDetailControl == .episode(episode.id) }
    private var releaseText: String {
        guard let source = episode.airDate, source.count >= 10 else { return "RELEASE DATE TBA" }
        let parts = source.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return source }
        let month = DateFormatter().monthSymbols[parts[1] - 1].uppercased()
        return "RELEASES \(month) \(parts[2]), \(parts[0])"
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.56))
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.08), in: Circle())
            Text("UPCOMING")
                .font(.system(size: 12, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.5))
            Text("E\(episode.episode)")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white.opacity(0.54))
            Text(episode.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
            Spacer()
            Text(releaseText)
                .font(.system(size: 12, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(focused ? cyan : .white.opacity(0.48))
        }
        .padding(.horizontal, 16)
        .frame(height: 58)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .focusable(true)
        .focused($focusedDetailControl, equals: .episode(episode.id))
        .focusEffectDisabled()
        .onMoveCommand { direction in
            if direction == .up, movesUpToSeason { moveToSeason() }
        }
        .background(focused ? cyan.opacity(0.12) : Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(focused ? cyan : .clear, lineWidth: 2))
        .shadow(color: focused ? cyan.opacity(0.18) : .clear, radius: 12, y: 5)
        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: focused)
        .contextMenu {
            Button {
                Task { await api.reportMaintenanceIssue(episode.id, issue: "metadata") }
            } label: {
                Label("Report Release Information", systemImage: "calendar.badge.exclamationmark")
            }
        }
    }
}

private struct EpisodeTreeLeaf: View {
    @EnvironmentObject private var api: APIClient
    let episode: EpisodeRecord
    let progressPercent: Double
    let loading: Bool
    let play: () -> Void
    let markWatched: () -> Void
    @FocusState.Binding var focusedDetailControl: TVDetailFocus?
    let movesUpToSeason: Bool
    let moveToSeason: () -> Void

    private var isLocked: Bool { !episode.isPlaybackAvailable }
    private var focused: Bool { focusedDetailControl == .episode(episode.id) }
    private var progress: Double { min(max(progressPercent, 0), 100) }
    private var releaseText: String {
        guard let source = episode.airDate, source.count >= 10 else { return "RELEASE DATE TBA" }
        let parts = source.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return source }
        let month = DateFormatter().monthSymbols[parts[1] - 1].uppercased()
        let label = "\(month) \(parts[2]), \(parts[0])"
        return episode.hasAired ? "RELEASED \(label)" : "RELEASES \(label)"
    }

    var body: some View {
        HStack(spacing: 20) {
            ZStack(alignment: .bottomLeading) {
                ReliableArtwork(url: episode.thumbnailURL, title: episode.title)
                LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                Text("E\(episode.episode)")
                    .font(.system(size: 18, weight: .bold))
                    .padding(10)
            }
            .frame(width: 230, height: 130)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .opacity(isLocked ? 0.58 : 1)

            VStack(alignment: .leading, spacing: 8) {
                Text(episode.title)
                    .font(.system(size: 27, weight: .semibold))
                    .lineLimit(1)
                Text(episode.description.isEmpty ? "No episode description available yet." : episode.description)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(2)
                Text(releaseText)
                    .font(.system(size: 14, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(isLocked ? .white.opacity(0.52) : .white.opacity(0.7))
            }
            Spacer()
            Group {
                if isLocked {
                    Label("Locked", systemImage: "lock.fill")
                } else if loading {
                    ProgressView().controlSize(.large)
                } else {
                    Image(systemName: progress > 0 ? "play.circle.fill" : "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                }
            }
            .foregroundStyle(isLocked ? .white.opacity(0.55) : .white)
            .padding(.trailing, 8)
        }
        .padding(14)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .focusable(true)
        .focused($focusedDetailControl, equals: .episode(episode.id))
        .focusEffectDisabled()
        .onTapGesture {
            if !isLocked { play() }
        }
        .onMoveCommand { direction in
            if direction == .up, movesUpToSeason { moveToSeason() }
        }
        .background(focused ? cyan.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(focused ? cyan : .clear, lineWidth: 2))
        .scaleEffect(1)
        .shadow(color: focused ? cyan.opacity(0.22) : .clear, radius: 12, y: 6)
        .opacity(isLocked ? 0.72 : 1)
        .animation(.spring(response: 0.26, dampingFraction: 0.78), value: focused)
        .contextMenu {
            Button(action: markWatched) {
                Label("Mark Episode Watched", systemImage: "checkmark.circle.fill")
            }
            Button {
                Task { await api.reportMaintenanceIssue(episode.id, issue: "playback") }
            } label: {
                Label("Report Playback Problem", systemImage: "exclamationmark.triangle")
            }
            Button {
                Task { await api.reportMaintenanceIssue(episode.id, issue: "subtitle") }
            } label: {
                Label("Report Subtitle Problem", systemImage: "captions.bubble")
            }
        }
    }
}

private struct SystemPlayer: UIViewControllerRepresentable {
    @EnvironmentObject private var api: APIClient
    let player: AVPlayer
    let contentKey: String
    var subtitles: [PlaybackSubtitle] = []
    var mediaTitle: String = ""
    var mediaDescription: String = ""
    var mediaArtworkURL: String = ""
    var onPlaybackEnded: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(
            api: api,
            player: player,
            contentKey: contentKey,
            subtitle: subtitles.first,
            onPlaybackEnded: onPlaybackEnded
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        applyDisplayMetadata()
        controller.player = player
        controller.showsPlaybackControls = true
        if controller.contentOverlayView != nil {
            let infoController = UIViewController()
            infoController.title = "Details"
            infoController.preferredContentSize = CGSize(width: 1500, height: 360)
            let infoArtwork = UIImageView()
            infoArtwork.translatesAutoresizingMaskIntoConstraints = false
            infoArtwork.contentMode = .scaleAspectFit
            let infoTitle = UILabel()
            infoTitle.text = mediaTitle
            infoTitle.font = .systemFont(ofSize: 42, weight: .black)
            infoTitle.textColor = .white
            infoTitle.numberOfLines = 2
            let infoDescription = UILabel()
            infoDescription.text = mediaDescription
            infoDescription.font = .systemFont(ofSize: 25, weight: .semibold)
            infoDescription.textColor = UIColor.white.withAlphaComponent(0.82)
            infoDescription.numberOfLines = 5
            let infoText = UIStackView(arrangedSubviews: [infoTitle, infoDescription])
            infoText.translatesAutoresizingMaskIntoConstraints = false
            infoText.axis = .vertical
            infoText.spacing = 14
            infoController.view.addSubview(infoArtwork)
            infoController.view.addSubview(infoText)
            NSLayoutConstraint.activate([
                infoArtwork.leadingAnchor.constraint(equalTo: infoController.view.leadingAnchor, constant: 50),
                infoArtwork.topAnchor.constraint(equalTo: infoController.view.topAnchor, constant: 24),
                infoArtwork.bottomAnchor.constraint(equalTo: infoController.view.bottomAnchor, constant: -24),
                infoArtwork.widthAnchor.constraint(equalToConstant: 210),
                infoText.leadingAnchor.constraint(equalTo: infoArtwork.trailingAnchor, constant: 36),
                infoText.trailingAnchor.constraint(equalTo: infoController.view.trailingAnchor, constant: -50),
                infoText.centerYAnchor.constraint(equalTo: infoController.view.centerYAnchor)
            ])
            controller.customInfoViewControllers = [infoController]
            context.coordinator.infoArtworkImageView = infoArtwork
        }
        loadDisplayArtwork(coordinator: context.coordinator)
        context.coordinator.installSubtitleOverlay(in: controller)
        context.coordinator.start()
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        applyDisplayMetadata()
        controller.player = player
    }

    private func applyDisplayMetadata() {
        guard let item = player.currentItem else { return }
        var metadata: [AVMetadataItem] = []
        if !mediaTitle.isEmpty {
            let titleItem = AVMutableMetadataItem()
            titleItem.identifier = .commonIdentifierTitle
            titleItem.value = mediaTitle as NSString
            metadata.append(titleItem)
        }
        if !mediaDescription.isEmpty {
            let descriptionItem = AVMutableMetadataItem()
            descriptionItem.identifier = .commonIdentifierDescription
            descriptionItem.value = mediaDescription as NSString
            metadata.append(descriptionItem)
        }
        item.externalMetadata = metadata
    }

    private func loadDisplayArtwork(coordinator: Coordinator) {
        guard !mediaArtworkURL.isEmpty,
              let url = api.artworkURL(mediaArtworkURL) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !data.isEmpty else { return }
            await MainActor.run {
                guard let item = player.currentItem else { return }
                let artworkItem = AVMutableMetadataItem()
                artworkItem.identifier = .commonIdentifierArtwork
                artworkItem.value = data as NSData
                var metadata = item.externalMetadata.filter { $0.identifier != .commonIdentifierArtwork }
                metadata.append(artworkItem)
                item.externalMetadata = metadata
                coordinator.infoArtworkImageView?.image = UIImage(data: data)
            }
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.save()
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        private struct SubtitleCue {
            let start: Double
            let end: Double
            let text: String
        }

        private let api: APIClient
        private let player: AVPlayer
        private let contentKey: String
        private let subtitle: PlaybackSubtitle?
        private let onPlaybackEnded: () -> Void
        private var timeObserver: Any?
        private var subtitleTimeObserver: Any?
        private var statusObservation: NSKeyValueObservation?
        private var itemStatusObservation: NSKeyValueObservation?
        private var itemObservers: [NSObjectProtocol] = []
        private var subtitleLoadTask: Task<Void, Never>?
        private var subtitleCues: [SubtitleCue] = []
        private var subtitlesEnabled: Bool
        private weak var playerController: AVPlayerViewController?
        private weak var subtitleLabel: UILabel?
        weak var infoArtworkImageView: UIImageView?

        init(
            api: APIClient,
            player: AVPlayer,
            contentKey: String,
            subtitle: PlaybackSubtitle?,
            onPlaybackEnded: @escaping () -> Void
        ) {
            self.api = api
            self.player = player
            self.contentKey = contentKey
            self.subtitle = subtitle
            self.onPlaybackEnded = onPlaybackEnded
            let defaults = UserDefaults.standard
            self.subtitlesEnabled = defaults.object(forKey: "ogtv.subtitles.enabled") as? Bool ?? false
        }

        func installSubtitleOverlay(in controller: AVPlayerViewController) {
            playerController = controller
            guard subtitle != nil, let overlay = controller.contentOverlayView else { return }
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 38, weight: .semibold)
            label.textColor = .white
            label.backgroundColor = .clear
            label.shadowColor = UIColor.black.withAlphaComponent(0.95)
            label.shadowOffset = CGSize(width: 0, height: 2)
            label.isHidden = true
            overlay.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                label.bottomAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -86),
                label.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, multiplier: 0.82)
            ])
            subtitleLabel = label
            updateSubtitleMenu()
        }

        func start() {
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 10, preferredTimescale: 600),
                queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.save() } }
            subtitleTimeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.renderSubtitle() }
            }
            loadSubtitles()
            statusObservation = player.observe(\.timeControlStatus, options: [.initial, .old, .new]) { [weak self] _, change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.oldValue == .playing, change.newValue == .paused { self.save() }
                }
            }
            if let item = player.currentItem {
                itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { observedItem, _ in
                    switch observedItem.status {
                    case .readyToPlay:
                        playbackLogger.info("AVPlayerItem ready for \(self.contentKey, privacy: .public)")
                        Task { @MainActor [weak self] in
                            guard let self, let item = self.player.currentItem else { return }
                            await self.disableSubtitles(on: item)
                        }
                    case .failed:
                        playbackLogger.error("AVPlayerItem failed for \(self.contentKey, privacy: .public): \(observedItem.error?.localizedDescription ?? "unknown error", privacy: .public)")
                    case .unknown:
                        playbackLogger.debug("AVPlayerItem status unknown for \(self.contentKey, privacy: .public)")
                    @unknown default:
                        playbackLogger.error("AVPlayerItem returned an unknown status for \(self.contentKey, privacy: .public)")
                    }
                }

                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.save(completed: true)
                        self.onPlaybackEnded()
                    }
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemFailedToPlayToEndTime,
                    object: item,
                    queue: .main
                ) { notification in
                    let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    playbackLogger.error("Playback failed to end: \(error?.localizedDescription ?? "unknown error", privacy: .public)")
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemPlaybackStalled,
                    object: item,
                    queue: .main
                ) { _ in
                    playbackLogger.error("Playback stalled for \(self.contentKey, privacy: .public)")
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemNewAccessLogEntry,
                    object: item,
                    queue: .main
                ) { _ in
                    guard let event = item.accessLog()?.events.last else { return }
                    playbackLogger.info("Access log uri=\(event.uri ?? "unknown", privacy: .public) server=\(event.serverAddress ?? "unknown", privacy: .public) bytes=\(event.numberOfBytesTransferred) observedBitrate=\(event.observedBitrate) indicatedBitrate=\(event.indicatedBitrate)")
                })
                itemObservers.append(NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemNewErrorLogEntry,
                    object: item,
                    queue: .main
                ) { _ in
                    guard let event = item.errorLog()?.events.last else { return }
                    playbackLogger.error("Error log domain=\(event.errorDomain, privacy: .public) status=\(event.errorStatusCode) comment=\(event.errorComment ?? "none", privacy: .public) uri=\(event.uri ?? "unknown", privacy: .public)")
                })
            }
        }

        func save(completed: Bool = false) {
            let duration = reliablePlaybackDuration(for: player)
            let position = completed ? duration : player.currentTime().seconds
            Task { await api.saveWatchProgress(contentKey, position: position, duration: duration) }
        }

        private func disableSubtitles(on item: AVPlayerItem) async {
            do {
                guard let group = try await item.asset.loadMediaSelectionGroup(for: .legible) else {
                    return
                }
                item.select(nil, in: group)
                playbackLogger.info("Subtitles start disabled for \(self.contentKey, privacy: .public)")
            } catch {
                playbackLogger.error("Could not load subtitle media selections for \(self.contentKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        private func loadSubtitles() {
            guard let subtitle, let url = URL(string: subtitle.url) else { return }
            subtitleLoadTask?.cancel()
            subtitleLoadTask = Task { @MainActor [weak self] in
                var lastData: Data?
                var hasLoggedFailure = false
                while !Task.isCancelled {
                    do {
                        var request = URLRequest(
                            url: url,
                            cachePolicy: .reloadIgnoringLocalCacheData,
                            timeoutInterval: 15
                        )
                        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                        let (data, response) = try await URLSession.shared.data(for: request)
                        guard !Task.isCancelled else { return }
                        if let response = response as? HTTPURLResponse,
                           (200..<300).contains(response.statusCode),
                           data != lastData,
                           let text = String(data: data, encoding: .utf8) {
                            let cues = Self.parseWebVTT(text)
                            if !cues.isEmpty {
                                self?.subtitleCues = cues
                                self?.renderSubtitle()
                                lastData = data
                                hasLoggedFailure = false
                                playbackLogger.info("Loaded \(cues.count) current subtitle cues for \(self?.contentKey ?? "unknown", privacy: .public)")
                            }
                        }
                    } catch {
                        if !hasLoggedFailure {
                            playbackLogger.error("Subtitle download failed for \(self?.contentKey ?? "unknown", privacy: .public): \(error.localizedDescription, privacy: .public)")
                            hasLoggedFailure = true
                        }
                    }
                    do {
                        try await Task.sleep(nanoseconds: 30_000_000_000)
                    } catch {
                        return
                    }
                }
            }
        }

        private static func parseWebVTT(_ source: String) -> [SubtitleCue] {
            let normalized = source
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let tagPattern = try? NSRegularExpression(pattern: "<[^>]+>")
            return normalized.components(separatedBy: "\n\n").compactMap { block in
                let lines = block.components(separatedBy: "\n")
                guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
                let timing = lines[timingIndex].components(separatedBy: "-->")
                guard timing.count == 2,
                      let start = parseTimestamp(timing[0]),
                      let end = parseTimestamp(timing[1].split(separator: " ").first.map(String.init) ?? timing[1]) else { return nil }
                let rawText = lines.dropFirst(timingIndex + 1).joined(separator: "\n")
                let range = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
                let withoutTags = tagPattern?.stringByReplacingMatches(
                    in: rawText,
                    options: [],
                    range: range,
                    withTemplate: ""
                ) ?? rawText
                let text = withoutTags
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&nbsp;", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, end > start else { return nil }
                return SubtitleCue(start: start, end: end, text: text)
            }.sorted { $0.start < $1.start }
        }

        private static func parseTimestamp(_ value: String) -> Double? {
            let parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
                .split(separator: ":")
            guard parts.count == 3,
                  let hours = Double(parts[0]),
                  let minutes = Double(parts[1]),
                  let seconds = Double(parts[2]) else { return nil }
            return hours * 3600 + minutes * 60 + seconds
        }

        private func renderSubtitle() {
            guard subtitlesEnabled, !subtitleCues.isEmpty else {
                subtitleLabel?.isHidden = true
                return
            }
            let timeline = player.currentTime().seconds
            guard timeline.isFinite else {
                subtitleLabel?.isHidden = true
                return
            }
            var low = 0
            var high = subtitleCues.count
            while low < high {
                let middle = (low + high) / 2
                if subtitleCues[middle].end < timeline { low = middle + 1 }
                else { high = middle }
            }
            guard low < subtitleCues.count else {
                subtitleLabel?.isHidden = true
                return
            }
            let cue = subtitleCues[low]
            guard timeline >= cue.start, timeline <= cue.end else {
                subtitleLabel?.isHidden = true
                return
            }
            subtitleLabel?.text = "  \(cue.text)  "
            subtitleLabel?.isHidden = false
        }

        private func setSubtitlesEnabled(_ enabled: Bool) {
            subtitlesEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: "ogtv.subtitles.enabled")
            renderSubtitle()
            updateSubtitleMenu()
        }

        private func updateSubtitleMenu() {
            guard subtitle != nil, let controller = playerController else { return }
            if #available(tvOS 15.0, *) {
                let off = UIAction(title: "Off", state: subtitlesEnabled ? .off : .on) { [weak self] _ in
                    Task { @MainActor in self?.setSubtitlesEnabled(false) }
                }
                let english = UIAction(title: "English", state: subtitlesEnabled ? .on : .off) { [weak self] _ in
                    Task { @MainActor in self?.setSubtitlesEnabled(true) }
                }
                let menu = UIMenu(
                    title: "Subtitles · \(subtitlesEnabled ? "English" : "Off")",
                    image: UIImage(systemName: "captions.bubble"),
                    children: [off, english]
                )
                controller.transportBarCustomMenuItems = [menu]
            }
        }

        func stop() {
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            if let subtitleTimeObserver { player.removeTimeObserver(subtitleTimeObserver) }
            subtitleLoadTask?.cancel()
            itemObservers.forEach(NotificationCenter.default.removeObserver)
            statusObservation?.invalidate()
            itemStatusObservation?.invalidate()
            timeObserver = nil
            subtitleTimeObserver = nil
            subtitleLoadTask = nil
            itemObservers = []
            statusObservation = nil
            itemStatusObservation = nil
        }
    }
}

private struct CardBadge: View {
    let text: String
    let pale: Bool
    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .black))
            .foregroundStyle(text.hasPrefix("★") ? Color.yellow : Color.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(cyan.opacity(0.95), lineWidth: 2))
            .shadow(color: .black.opacity(0.8), radius: 5, y: 2)
    }
}

private struct ErrorScreen: View {
    let message: String; let retry: () -> Void
    var body: some View { VStack(spacing: 22) { Text("OGTV DATA LOAD FAILED").font(.system(size: 32, weight: .black)); Text(message).foregroundStyle(.white.opacity(0.6)); Button("TRY AGAIN", action: retry) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
}

private struct NavigationButton: ButtonStyle {
    let active: Bool
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 19, weight: .semibold)).tracking(1.2)
            .foregroundStyle(focused || active ? .white : .white.opacity(0.46))
            .padding(.horizontal, 23).frame(height: 52)
            .background(focused ? .white.opacity(0.14) : active ? .white.opacity(0.07) : .clear, in: Capsule())
            .overlay(Capsule().stroke(focused ? cyan : .clear, lineWidth: 2))
            .scaleEffect(focused ? 1.045 : 1)
            .shadow(color: .black.opacity(focused ? 0.36 : 0), radius: 12, y: 7)
            .brightness(configuration.isPressed ? -0.1 : 0)
            .animation(.easeOut(duration: 0.16), value: focused)
    }
}
/*
 Stale bytes from a former duplicated NavigationButton implementation are
 intentionally kept inside this comment so older SMB clients cannot surface
 them as Swift source during an external-save race.

}
n.opacity(0.18) : .clear, in: Capsule())
            .overlay(Capsule().stroke(focused ? cyan : .clear, lineWidth: 3))
            .scaleEffect(focused ? 1.035 : 1)
    }
}
n.opacity(0.18) : .clear, in: Capsule())
            .overlay(Capsule().stroke(focused ? cyan : .clear, lineWidth: 3))
            .scaleEffect(focused ? 1.035 : 1)
    }
}
 .scaleEffect(focused ? 1.035 : 1)
    }
}
sed ? 1.045 : 1)
            .shadow(color: .black.opacity(focused ? 0.36 : 0), radius: 12, y: 7)
            .brightness(configuration.isPressed ? -0.1 : 0)
            .animation(.easeOut(duration: 0.16), value: focused)
    }
}

}
n.opacity(0.18) : .clear, in: Capsule())
            .overlay(Capsule().stroke(focused ? cyan : .clear, lineWidth: 3))
            .scaleEffect(focused ? 1.035 : 1)
    }
}
n.opacity(0.18) : .clear, in: Capsule())
            .overlay(Capsule().stroke(focused ? cyan : .clear, lineWidth: 3))
            .scaleEffect(focused ? 1.035 : 1)
    }
}
 .scaleEffect(focused ? 1.035 : 1)
    }
}
*/
