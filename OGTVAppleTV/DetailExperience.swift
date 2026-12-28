import SwiftUI
import AVKit
import Foundation

struct DetailExperience: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var playbackLifecycle: PlaybackLifecycle
    @EnvironmentObject private var watchlist: WatchlistStore
    @Environment(\.scenePhase) private var scenePhase
    let item: MediaItem
    let close: () -> Void
    var autoplay = false
    var resumeEntry: MediaItem? = nil

    @AppStorage("ogtv.upnext.autoplay") private var autoplayNext = true
    @AppStorage("ogtv.upnext.seconds") private var nextSeconds = 5.0
    @State private var detail: MediaItem?
    @State private var season = 1
    @State private var showingSeasonEpisodes = false
    @State private var expanded = Set<String>()
    @State private var watched = Set<String>()
    @State private var collection: MovieCollectionResponse?
    @State private var openedMovie: MediaItem?
    @State private var player: AVPlayer?
    @State private var trailer: AVPlayer?
    @State private var playbackKey = ""
    @State private var activeEpisode: EpisodeRecord?
    @State private var preparingEpisode: EpisodeRecord?
    @State private var subtitles: [PlaybackSubtitle] = []
    @State private var loading = false
    @State private var error: String?
    @State private var reportMessage: String?
    @State private var reportFailed = false
    @State private var reportID: Int?
    @State private var reportStatus: ViewerReportProgress?
    @State private var submittingReport = false
    @State private var refreshingReportedTitle = false
    @State private var resume: WatchProgress?
    @State private var seriesResumeEpisode: EpisodeRecord?
    @State private var seriesResumePosition: Double?
    @State private var pendingNext: EpisodeRecord?
    @State private var nextCountdown = 5
    @State private var seasonTargetEpisode: String?
    @State private var seasonFocusTask: Task<Void, Never>?
    @State private var playbackTask: Task<Void, Never>?
    @State private var playbackFailure: String?
    @State private var pendingRetry: (key: String, episode: EpisodeRecord?, position: Double)?
    @State private var titleGroups: [MovieGroup] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: String?
    @FocusState private var upNextFocused: Bool

    private var content: MediaItem { detail ?? item }
    private var episodes: [EpisodeRecord] { content.metadata.episodes.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) } }
    private var seasons: [Int] { Array(Set(episodes.map(\.season))).sorted() }
    private var singleSeason: Int? { seasons.count == 1 ? seasons.first : nil }
    private var showsEpisodeList: Bool { singleSeason != nil || showingSeasonEpisodes }
    private var visible: [EpisodeRecord] { episodes.filter { $0.season == (singleSeason ?? season) } }
    private func key(_ ep: EpisodeRecord) -> String { ep.episodeKey ?? "\(content.contentKey):s\(ep.season):e\(ep.episode)" }
    private func completeSeason(_ value: Int) -> Bool {
        let rows = episodes.filter { $0.season == value }
        return !rows.isEmpty && rows.allSatisfy { $0.isPlaybackAvailable && watched.contains($0.id) }
    }

    private var countdownTotal: Int {
        max(3, min(10, Int(nextSeconds)))
    }

    private var currentSeriesEpisode: EpisodeRecord? {
        seriesResumeEpisode ?? episodes.first { $0.season > 0 && !watched.contains($0.id) && $0.isPlaybackAvailable }
            ?? episodes.first { $0.season > 0 && $0.isPlaybackAvailable }
            ?? episodes.first { $0.isPlaybackAvailable }
    }

    private var backgroundURLs: [String] {
        [content.backdrop] + content.metadata.backdrops + content.metadata.images + [content.poster]
    }

    private var genreLine: String {
        var seen = Set<String>()
        return content.genres
            .split(whereSeparator: { $0 == "," || $0 == "|" || $0 == "/" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: " · ")
    }

    private var trailerURL: URL? {
        guard let url = URL(string: content.trailerURL),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    var body: some View {
        ZStack {
            CinematicBackground(
                urls: backgroundURLs,
                title: content.title,
                style: content.kind == "tv" ? .series : .screening,
                active: player == nil && trailer == nil && openedMovie == nil && !loading,
                rotationSeconds: 14
            )
            if content.kind == "tv" {
                Color.black.opacity(0.22).ignoresSafeArea().allowsHitTesting(false)
                seriesRoom.disabled(pendingNext != nil || (loading && player == nil))
            } else {
                screeningRoom.disabled(pendingNext != nil || (loading && player == nil))
            }
            if let pendingNext {
                Color.black.opacity(0.58).ignoresSafeArea()
                upNext(pendingNext)
            }
            if loading, player == nil {
                CinemaBootView(
                    title: "Preparing your screening",
                    subtitle: preparingEpisode?.title ?? "",
                    poster: content.poster,
                    episodeLabel: preparingEpisode.map { "SEASON \($0.season)  ·  EPISODE \($0.episode)" } ?? "",
                    featureTitle: content.title
                )
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(5)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: loading && player == nil)
        .onChange(of: pendingNext?.id) { _, nextID in
            if nextID != nil {
                Task { @MainActor in
                    await Task.yield()
                    upNextFocused = true
                }
            } else {
                upNextFocused = false
            }
        }
        .task(id: item.contentKey) {
            await prepare()
        }
        .task(id: reportID) {
            guard let reportID else { return }
            await watchReport(reportID)
        }
        .onExitCommand {
            if let next = pendingNext {
                dismissUpNext(focusOn: next)
            } else if content.kind == "tv", showingSeasonEpisodes, singleSeason == nil {
                returnToSeasonPosters()
            } else {
                close()
            }
        }
        .onDisappear {
            seasonFocusTask?.cancel()
            if player == nil && trailer == nil {
                playbackTask?.cancel()
                playbackLifecycle.end()
            }
        }
        .fullScreenCover(item: $openedMovie) { movie in
            DetailExperience(item: movie, close: { openedMovie = nil })
                .environmentObject(api)
                .environmentObject(watchlist)
        }
        .fullScreenCover(isPresented: Binding(get: { player != nil }, set: { if !$0 { stop() } }), onDismiss: {
            if let retry = pendingRetry {
                pendingRetry = nil
                play(retry.key, episode: retry.episode, resumePosition: retry.position)
            } else if pendingNext != nil {
                Task { @MainActor in
                    await Task.yield()
                    upNextFocused = true
                }
            }
        }) {
            if let player {
                ZStack {
                    SystemPlayer(
                        player: player,
                        contentKey: playbackKey,
                        subtitles: subtitles,
                        mediaTitle: activeEpisode.map { "\(content.title) — \($0.title)" } ?? content.title,
                        mediaDescription: activeEpisode?.description ?? content.overview,
                        mediaArtworkURL: activeEpisode?.thumbnailURL ?? content.poster,
                        onPlaybackEnded: nextEpisode,
                        onPlaybackFailure: { message in
                            player.pause()
                            playbackFailure = message
                        }
                    )
                    .id(ObjectIdentifier(player))
                    .environmentObject(api)
                    .ignoresSafeArea()
                    if let playbackFailure {
                        VStack(spacing: 22) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.system(size: 40))
                                .foregroundStyle(OGTVTheme.accent)
                            Text("Let’s reconnect")
                                .font(.system(size: 34, weight: .semibold, design: .serif))
                            Text(playbackFailure)
                                .font(.system(size: 21))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 680)
                            HStack(spacing: 18) {
                                Button("Retry playback") { retryPlayback() }
                                    .buttonStyle(OGTVFocusStyle(prominent: true))
                                    .focusEffectDisabled()
                                Button("Return to details") { stop() }
                                    .buttonStyle(OGTVFocusStyle())
                                    .focusEffectDisabled()
                            }
                        }
                        .padding(44)
                        .background(Color.black.opacity(0.90), in: RoundedRectangle(cornerRadius: 28))
                        .ogtvGlass(cornerRadius: 28)
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                pendingNext = nil
                pendingRetry = nil
                playbackLifecycle.suspend()
            }
        }
        .fullScreenCover(isPresented: Binding(get: { trailer != nil }, set: {
            if !$0 {
                trailer?.pause()
                trailer = nil
                playbackLifecycle.end()
            }
        })) {
            if let trailer {
                TrailerExperience(player: trailer).ignoresSafeArea()
            }
        }
    }

    // MARK: - Movie room

    private var screeningRoom: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    Spacer(minLength: max(48, geometry.size.height * 0.27))
                    HStack(alignment: .bottom, spacing: 38) {
                        poster(content.poster, width: 310, height: 460)
                        VStack(alignment: .leading, spacing: 16) {
                            eyebrow("THE SCREENING ROOM")
                            Text(content.title)
                                .font(.system(size: 62, weight: .semibold, design: .serif))
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.42), radius: 18, y: 8)
                            facts
                            if !genreLine.isEmpty {
                                Text(genreLine)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(OGTVTheme.accent.opacity(0.88))
                            }
                            Text(content.overview)
                                .font(.system(size: 20))
                                .fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(.white.opacity(0.82))
                            movieActions
                            reportControls
                            errorLabel
                        }
                        .frame(maxWidth: 980, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                    if let collection, collection.releasedMembers.count > 1 { timeline(collection) }
                    ForEach(titleGroups) { group in
                        groupTimeline(group)
                    }
                    if !content.metadata.cast.isEmpty { castRail }
                    Spacer(minLength: 26)
                }
                .padding(.horizontal, 72)
                .padding(.bottom, 56)
            }
        }
    }

    private var movieActions: some View {
        let canResume = resume.map {
            ViewingProgressPolicy.canResume(position: $0.positionSeconds, duration: $0.durationSeconds)
        } == true
        let saved = watchlist.contains(content)
        return HStack(spacing: 14) {
            Button { play(content.contentKey) } label: {
                Label(canResume ? "Continue film" : "Start screening", systemImage: "play.fill")
            }
            .buttonStyle(OGTVFocusStyle(prominent: true))
            .focusEffectDisabled()
            .contextMenu {
                Button("Report missing artwork") { Task { await api.reportMaintenanceIssue(content.contentKey, issue: "artwork") } }
                Button("Report incorrect metadata") { Task { await api.reportMaintenanceIssue(content.contentKey, issue: "metadata") } }
            }
            if resume != nil {
                Button("Restart") { play(content.contentKey, restart: true) }
                    .buttonStyle(OGTVFocusStyle())
                    .focusEffectDisabled()
            }
            Button {
                watchlist.toggle(content)
            } label: {
                Label(saved ? "In My List" : "Add to My List", systemImage: saved ? "bookmark.fill" : "bookmark")
            }
            .buttonStyle(OGTVFocusStyle())
            .focusEffectDisabled()
            if let url = trailerURL {
                Button { startTrailer(url) } label: {
                    Label("Trailer", systemImage: "film")
                }
                .buttonStyle(OGTVFocusStyle())
                .focusEffectDisabled()
            }
        }
        .font(.system(size: 18, weight: .semibold))
    }

    // MARK: - Series room

    private var seriesRoom: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    seriesHeader.focusSection().id("series-top")
                    if showsEpisodeList {
                        HStack(spacing: 20) {
                            if singleSeason == nil {
                                Button { returnToSeasonPosters() } label: {
                                    Label("All seasons", systemImage: "chevron.left")
                                        .font(.system(size: 24, weight: .semibold))
                                }
                                .buttonStyle(OGTVFocusStyle())
                                .focusEffectDisabled()
                            }
                            SectionHeading(
                                eyebrow: "EPISODE GUIDE",
                                title: (singleSeason ?? season) == 0 ? "Specials" : "Season \(singleSeason ?? season)",
                                trailing: "\(visible.filter { watched.contains($0.id) }.count) OF \(visible.count) WATCHED"
                            )
                        }
                        .id("season-episodes")
                        // Short seasons must mount their focus targets even when
                        // the first row is initially below the fold on tvOS.
                        Group {
                            if visible.count <= 24 {
                                VStack(alignment: .leading, spacing: 14) {
                                    ForEach(visible) { ep in episodeRow(ep).id(ep.id) }
                                }
                            } else {
                                LazyVStack(alignment: .leading, spacing: 14) {
                                    ForEach(visible) { ep in episodeRow(ep).id(ep.id) }
                                }
                            }
                        }
                        .padding(12)
                        .focusSection()
                        if singleSeason != nil, !content.metadata.cast.isEmpty { castRail }
                    } else {
                        SectionHeading(
                            eyebrow: "EVERY CHAPTER", title: "Seasons",
                            trailing: "\(seasons.count) SEASONS · \(episodes.count) EPISODES"
                        )
                        seasonGrid
                            .padding(.vertical, 12)
                        if seasons.isEmpty {
                            Text("No episodes are available yet.")
                                .foregroundStyle(OGTVTheme.textSecondary)
                        }
                        if !content.metadata.cast.isEmpty { castRail }
                    }
                    Spacer(minLength: 120)
                }
                .padding(.horizontal, 72)
                .padding(.top, 50)
            }
            .onChange(of: showingSeasonEpisodes) { _, showing in
                if showing { proxy.scrollTo("season-episodes", anchor: .top) }
            }
            .onChange(of: focused) { _, id in
                guard let id else { return }
                if id == "series-primary" {
                    proxy.scrollTo("series-top", anchor: .top)
                } else if id.hasPrefix("season-poster-") || visible.contains(where: { $0.id == id }) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
            .onChange(of: seasonTargetEpisode) { _, target in
                if let target { proxy.scrollTo(target, anchor: .center) }
            }
        }
    }

    private var seriesHeader: some View {
        HStack(alignment: .top, spacing: 40) {
            // Series art here, not a duplicate of the selected season poster.
            poster(content.poster, width: 265, height: 398)
            VStack(alignment: .leading, spacing: 16) {
                eyebrow("THE SERIES ROOM")
                Text(content.title)
                    .font(.system(size: 64, weight: .semibold, design: .serif))
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 5)
                facts
                if !genreLine.isEmpty {
                    Text(genreLine)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(OGTVTheme.accent)
                        .lineLimit(2)
                }
                Text(content.overview)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 1100, alignment: .leading)
                HStack(spacing: 16) {
                    if let episode = currentSeriesEpisode {
                        Button {
                            season = episode.season
                            play(key(episode), episode: episode, resumePosition: seriesResumeEpisode?.id == episode.id ? seriesResumePosition : nil)
                        } label: {
                            Label(seriesActionTitle(episode), systemImage: "play.fill")
                        }
                        .buttonStyle(OGTVFocusStyle(prominent: true))
                        .focusEffectDisabled()
                        .focused($focused, equals: "series-primary")
                    }
                    Button { watchlist.toggle(content) } label: {
                        Label(watchlist.contains(content) ? "In My List" : "Add to My List",
                              systemImage: watchlist.contains(content) ? "bookmark.fill" : "bookmark")
                    }
                    .buttonStyle(OGTVFocusStyle())
                    .focusEffectDisabled()
                    if episodes.filter(\.isPlaybackAvailable).count >= 10 {
                        Button {
                            if let episode = episodes.filter(\.isPlaybackAvailable).randomElement() {
                                season = episode.season
                                play(key(episode), episode: episode)
                            }
                        } label: { Label(seriesResumeEpisode == nil ? "Random episode" : "Another random episode", systemImage: "shuffle") }
                        .buttonStyle(OGTVFocusStyle())
                        .focusEffectDisabled()
                    }
                    if let url = trailerURL {
                        Button { startTrailer(url) } label: { Label("Trailer", systemImage: "film") }
                        .buttonStyle(OGTVFocusStyle())
                        .focusEffectDisabled()
                    }
                }
                .font(.system(size: 24, weight: .semibold))
                if let onlySeason = singleSeason {
                    Button { jumpToSeason(onlySeason) } label: {
                        Label("Browse episodes", systemImage: "list.bullet")
                            .font(.system(size: 24, weight: .semibold))
                    }
                    .buttonStyle(OGTVFocusStyle())
                    .focusEffectDisabled()
                    .focused($focused, equals: "series-episodes")
                }
                reportControls
                errorLabel
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(28)
        .background(Color.black.opacity(0.46), in: RoundedRectangle(cornerRadius: 28))
    }

    private func seasonPoster(_ value: Int) -> String {
        let url = content.metadata.seasons.first(where: { $0.season == value })?.poster ?? ""
        return url.isEmpty ? content.poster : url
    }

    /// The overview displays seasons, not every episode. Only a selected season
    /// mounts its episode rows, avoiding the huge focus graph of long shows.
    private var seasonGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 18, alignment: .top)], spacing: 28) {
            ForEach(seasons, id: \.self) { value in
                Button { jumpToSeason(value) } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        OGTVArtwork(url: seasonPoster(value), title: "\(content.title) · Season \(value)")
                            .frame(width: 214, height: 321)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                if completeSeason(value) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(OGTVTheme.success)
                                        .padding(10)
                                        .shadow(radius: 3)
                                }
                            }
                        Text(value == 0 ? "Specials" : "Season \(value)")
                            .font(.system(size: 24, weight: .semibold))
                        let rows = episodes.filter { $0.season == value }
                        Text("\(rows.count) episodes")
                            .font(.system(size: 19))
                            .foregroundStyle(OGTVTheme.textSecondary)
                    }
                    .frame(width: 214, alignment: .leading)
                }
                .buttonStyle(PosterFocusStyle(cornerRadius: 14))
                .focusEffectDisabled()
                .focused($focused, equals: "season-poster-\(value)")
                .id("season-poster-\(value)")
            }
        }
    }

    private func returnToSeasonPosters() {
        seasonFocusTask?.cancel()
        seasonTargetEpisode = nil
        showingSeasonEpisodes = false
        focused = nil
        seasonFocusTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled else { return }
            focused = "season-poster-\(season)"
        }
    }

    private func jumpToSeason(_ value: Int) {
        guard seasons.contains(value) else { return }
        let target = episodes.first { $0.season == value && $0.isPlaybackAvailable }
            ?? episodes.first { $0.season == value }
        seasonFocusTask?.cancel()
        focused = nil
        season = value
        showingSeasonEpisodes = true
        seasonTargetEpisode = target?.id
        guard let target else { return }
        // Wait for the lazy episode rows to mount, then move focus there.
        // Retry a few times: a far season takes longer to mount its first row.
        seasonFocusTask = Task { @MainActor in
            for attempt in 0..<5 {
                do {
                    try await Task.sleep(for: .milliseconds(attempt == 0 ? 140 : 110))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                if focused == target.id {
                    seasonTargetEpisode = nil
                    return
                }
                focused = target.id
            }
            if !Task.isCancelled { seasonTargetEpisode = nil }
        }
    }

    private func seriesActionTitle(_ ep: EpisodeRecord) -> String {
        let label = "S\(ep.season) E\(ep.episode)"
        if seriesResumeEpisode?.id == ep.id { return "Resume \(label)" }
        if watched.contains(ep.id) { return "Replay \(label)" }
        if let progress = ep.progressPercent, progress > 0 { return "Continue \(label)" }
        return "Start \(label)"
    }

    private func episodeRow(_ ep: EpisodeRecord) -> some View {
        let completed = watched.contains(ep.id)
        let locked = !ep.isPlaybackAvailable
        let slim = locked || (completed && !expanded.contains(ep.id))
        let focusedRow = focused == ep.id
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                if completed {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        if expanded.contains(ep.id) { expanded.remove(ep.id) } else { expanded.insert(ep.id) }
                    }
                } else if !locked {
                    play(key(ep), episode: ep)
                }
            } label: {
                HStack(spacing: 18) {
                    if !slim { poster(ep.thumbnailURL, width: 258, height: 145) }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Text(String(format: "%02d", ep.episode))
                                .font(.system(size: 23, weight: .black, design: .monospaced))
                                .foregroundStyle(OGTVTheme.accent)
                            Text(ep.title)
                                .font(.system(size: slim ? 25 : 30, weight: .semibold))
                                .lineLimit(1)
                        }
                        if !slim {
                            Text(ep.description)
                                .font(.system(size: 23, weight: .medium))
                                .lineLimit(4)
                                .foregroundStyle(.white.opacity(0.88))
                            if let progress = ep.progressPercent, progress > 0, progress < 90, !completed, !locked {
                                CinemaProgressBar(value: progress / 100, height: 4, tint: OGTVTheme.accent)
                                    .frame(maxWidth: 340)
                            }
                            if let date = ep.airDate {
                                Text(releaseDate(date))
                                    .font(.system(size: 19))
                                    .foregroundStyle(.white.opacity(0.73))
                            }
                        }
                    }
                    Spacer(minLength: 12)
                    if locked {
                        Label(ep.airDate.map(releaseDate) ?? "Coming soon", systemImage: "lock.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.58))
                    } else if completed {
                        Label("Completed", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(OGTVTheme.success)
                        Image(systemName: expanded.contains(ep.id) ? "chevron.up" : "chevron.down")
                            .font(.system(size: 13))
                    } else {
                        HStack(spacing: 10) {
                            if let progress = ep.progressPercent, progress > 0 {
                                Text("\(Int(progress))%")
                                    .font(.system(size: 19, weight: .bold))
                                    .foregroundStyle(OGTVTheme.accent)
                            }
                            Image(systemName: "play.fill")
                                .font(.system(size: 30))
                                .foregroundStyle(OGTVTheme.accent)
                        }
                    }
                }
                .padding(slim ? 18 : 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    focusedRow ? Color.black.opacity(0.78) : Color.black.opacity(0.64),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(
                            focusedRow ? OGTVTheme.accent : Color.white.opacity(0.10),
                            lineWidth: focusedRow ? 2.5 : 1
                        )
                }
            }
            .buttonStyle(OGTVRowButtonStyle())
            .focusEffectDisabled()
            .focused($focused, equals: ep.id)
            .contextMenu {
                if !locked {
                    Button(completed ? "Mark unwatched" : "Mark watched") { Task { await mark(ep, !completed) } }
                    Button(completeSeason(ep.season) ? "Mark season unwatched" : "Mark season watched") {
                        let state = !completeSeason(ep.season)
                        Task {
                            for row in episodes.filter({ $0.season == ep.season && $0.isPlaybackAvailable }) {
                                await mark(row, state)
                            }
                        }
                    }
                    Button("Report playback problem") { Task { await api.reportMaintenanceIssue(key(ep), issue: "playback") } }
                    Button("Report subtitle problem") { Task { await api.reportMaintenanceIssue(key(ep), issue: "subtitle") } }
                }
                Button("Report incorrect metadata") { Task { await api.reportMaintenanceIssue(content.contentKey, issue: "metadata") } }
            }
            if completed && !slim {
                Button { play(key(ep), episode: ep, restart: true) } label: {
                    Label("Restart episode", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(OGTVFocusStyle())
                .focusEffectDisabled()
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.88), value: watched.contains(ep.id))
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.88), value: expanded.contains(ep.id))
    }

    // MARK: - Detail sections

    private func timeline(_ collection: MovieCollectionResponse) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(eyebrow: "CONNECTED STORIES", title: collection.collection?.name ?? "Collection")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 34) {
                    ForEach(collection.releasedMembers.sorted { $0.releaseDate < $1.releaseDate }) { member in
                        Button {
                            if let key = member.contentKey {
                                Task { openedMovie = try? await api.loadTitle(key, refresh: true) }
                            } else {
                                error = "This film is not available in your library yet."
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                poster(member.poster, width: 205, height: 308)
                                Text(member.title)
                                    .font(.system(size: 16, weight: .semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                                Text(releaseDate(member.releaseDate))
                                    .font(.system(size: 13))
                                    .foregroundStyle(OGTVTheme.textSecondary)
                            }
                            .frame(width: 205, alignment: .leading)
                        }
                        .buttonStyle(PosterFocusStyle(cornerRadius: 16))
                        .focusEffectDisabled()
                    }
                }
                .padding(.vertical, 34)
            }
            .contentMargins(.horizontal, 28, for: .scrollContent)
            .padding(.horizontal, -28)
        }
    }

    private func groupTimeline(_ group: MovieGroup) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(eyebrow: "CONNECTED STORIES", title: group.name)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 34) {
                    ForEach(group.releasedMembers) { member in
                        Button {
                            if let key = member.contentKey {
                                Task { openedMovie = try? await api.loadTitle(key, refresh: true) }
                            } else {
                                error = "This film is not available in your library yet."
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                poster(member.poster, width: 205, height: 308)
                                Text(member.title)
                                    .font(.system(size: 16, weight: .semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                                Text(releaseDate(member.releaseDate))
                                    .font(.system(size: 13))
                                    .foregroundStyle(OGTVTheme.textSecondary)
                            }
                            .frame(width: 205, alignment: .leading)
                        }
                        .buttonStyle(PosterFocusStyle(cornerRadius: 16))
                        .focusEffectDisabled()
                    }
                }
                .padding(.vertical, 34)
            }
            .contentMargins(.horizontal, 28, for: .scrollContent)
            .padding(.horizontal, -28)
        }
    }

    private func poster(_ url: String, width: CGFloat, height: CGFloat) -> some View {
        OGTVArtwork(url: url, title: content.title)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.5), radius: 15, y: 8)
    }

    private var castRail: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(eyebrow: "BEHIND THE STORY", title: "Cast")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(content.metadata.cast.prefix(16)) { person in
                        VStack(alignment: .leading, spacing: 8) {
                            OGTVArtwork(url: person.imageURL, title: person.name)
                                .frame(width: 118, height: 154)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                }
                            Text(person.name)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            Text(person.character)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .foregroundStyle(OGTVTheme.textSecondary)
                        }
                        .frame(width: 152, alignment: .leading)
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .black))
            .tracking(3)
            .foregroundStyle(OGTVTheme.accent)
    }

    private var facts: some View {
        HStack(spacing: 10) {
            if let year = content.year { MetadataPill(text: String(year)) }
            if let rating = content.rating {
                MetadataPill(text: String(format: "%.1f", rating), tint: OGTVTheme.gold, systemImage: "star.fill")
            }
            if !content.runtime.isEmpty { MetadataPill(text: content.runtime) }
            if content.kind == "tv", !episodes.isEmpty { MetadataPill(text: "\(episodes.count) episodes") }
        }
    }

    private var reportStorageKey: String {
        "ogtv.title.report.\(item.parentContentKey ?? item.contentKey)"
    }

    private var reportPending: Bool {
        submittingReport || (reportID != nil && reportStatus?.terminal != true)
    }

    private var reportControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await submitWrongTitleReport() }
            } label: {
                Label(
                    reportPending ? "Report in progress" : "Wrong title or episodes? Report it",
                    systemImage: "flag"
                )
            }
            .buttonStyle(OGTVFocusStyle())
            .focusEffectDisabled()
            .disabled(reportPending || refreshingReportedTitle)
            if reportPending {
                ProgressView().tint(OGTVTheme.accent)
            }
            if let reportStatus {
                Label(reportStatus.label, systemImage: reportStatus.succeeded ? "checkmark.circle.fill" : (reportStatus.terminal ? "exclamationmark.triangle" : "clock"))
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(reportStatus.terminal && !reportStatus.succeeded ? OGTVTheme.warning : OGTVTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                if reportStatus.succeeded {
                    Button {
                        Task { await retryReportedTitle() }
                    } label: {
                        Label(refreshingReportedTitle ? "Refreshing…" : "Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(OGTVFocusStyle(prominent: true))
                    .focusEffectDisabled()
                    .disabled(refreshingReportedTitle)
                }
            }
            if let reportMessage {
                Text(reportMessage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(reportFailed ? OGTVTheme.warning : OGTVTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 19, weight: .semibold))
    }

    private func submitWrongTitleReport() async {
        guard !reportPending else { return }
        submittingReport = true
        defer { submittingReport = false }
        reportMessage = nil
        reportFailed = false
        do {
            let result = try await api.submitTitleReport(content.contentKey)
            reportStatus = result
            UserDefaults.standard.set(result.reportID, forKey: reportStorageKey)
            reportID = result.reportID
        } catch {
            reportFailed = true
            reportMessage = "Report not sent. Try again."
        }
    }

    private func watchReport(_ id: Int) async {
        while !Task.isCancelled {
            do {
                let result = try await api.loadReportProgress(id)
                try Task.checkCancellation()
                reportStatus = result
                reportMessage = nil
                reportFailed = false
                if result.terminal { return }
                try await Task.sleep(for: .seconds(3))
            } catch is CancellationError {
                return
            } catch {
                reportFailed = true
                reportMessage = "Waiting for Core to reconnect…"
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }

    private func retryReportedTitle() async {
        guard let reportStatus, reportStatus.succeeded, !refreshingReportedTitle else { return }
        refreshingReportedTitle = true
        defer { refreshingReportedTitle = false }
        do {
            let refreshed = try await api.loadTitle(reportStatus.contentKey ?? content.contentKey, refresh: true)
            try Task.checkCancellation()
            detail = refreshed
            reportMessage = "Title refreshed."
            if refreshed.kind == "movie" { play(refreshed.contentKey) }
        } catch is CancellationError {
        } catch {
            reportFailed = true
            reportMessage = "Could not refresh the title. Try again."
        }
    }

    @ViewBuilder
    private var errorLabel: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(OGTVTheme.warning)
        }
    }

    private func releaseDate(_ raw: String) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: String(raw.prefix(10))) else { return raw }
        return date.formatted(.dateTime.month(.wide).day().year())
    }

    // MARK: - Playback

    private func prepare() async {
        reportMessage = nil
        reportFailed = false
        let storedReportID = UserDefaults.standard.integer(forKey: reportStorageKey)
        if storedReportID > 0 { reportID = storedReportID }
        do {
            let loaded = try await api.loadTitle(item.parentContentKey ?? item.contentKey, refresh: true)
            try Task.checkCancellation()
            detail = loaded
            if content.kind == "tv" {
                var nextWatched = Set(episodes.filter { $0.watched || ($0.progressPercent ?? 0) >= 90 }.map(\.id))
                let history = try? await api.loadWatchHistory(for: content.contentKey)
                if let history {
                    try Task.checkCancellation()
                    seriesResumeEpisode = SeriesResumePolicy.latestUnfinished(in: history, episodes: episodes, parentKey: content.contentKey)
                    seriesResumePosition = seriesResumeEpisode.flatMap { ep in
                        history.first { $0.unfinished && SeriesResumePolicy.episode(for: $0, in: [ep], parentKey: content.contentKey) != nil }?.positionSeconds
                    }
                    for entry in history where entry.completed || (entry.durationSeconds > 0 && entry.positionSeconds / entry.durationSeconds >= 0.9) {
                        let parts = entry.episodeKey?.split(separator: ":") ?? []
                        if parts.count >= 2,
                           let s = Int(parts[parts.count - 2].replacingOccurrences(of: "s", with: "")),
                           let e = Int(parts[parts.count - 1].replacingOccurrences(of: "e", with: "")),
                           let ep = episodes.first(where: { $0.season == s && $0.episode == e }) {
                            nextWatched.insert(ep.id)
                        }
                    }
                }
                if let partial = seriesResumeEpisode { nextWatched.remove(partial.id) }
                watched = nextWatched
                var target: EpisodeRecord?
                if autoplay, let entry = resumeEntry,
                   let current = episodes.firstIndex(where: {
                       $0.season == (entry.lastSeason ?? entry.season) && $0.episode == (entry.lastEpisode ?? entry.episode)
                   }) {
                    target = entry.historyCompleted
                        ? episodes.dropFirst(current + 1).first(where: \.isPlaybackAvailable)
                        : episodes[current]
                }
                // Journal cards other than the global latest entry also need
                // their own latest episode, not the series' first unwatched row.
                if autoplay, target == nil, let latest = history?.first(where: { $0.completed || $0.unfinished }),
                   let current = SeriesResumePolicy.episode(for: latest, in: episodes, parentKey: content.contentKey),
                   let index = episodes.firstIndex(where: { $0.id == current.id }) {
                    target = latest.completed || (latest.durationSeconds > 0 && latest.positionSeconds >= latest.durationSeconds * 0.9)
                        ? episodes.dropFirst(index + 1).first(where: \.isPlaybackAvailable)
                        : current
                }
                if target?.isPlaybackAvailable == false { target = nil }
                target = target ?? currentSeriesEpisode ?? episodes.first
                season = target?.season ?? 1
                if !showingSeasonEpisodes {
                    focused = currentSeriesEpisode != nil ? "series-primary"
                        : (singleSeason != nil ? "series-episodes" : "season-poster-\(season)")
                }
                try Task.checkCancellation()
                if autoplay, let target, target.isPlaybackAvailable {
                    play(key(target), episode: target, resumePosition: seriesResumeEpisode?.id == target.id ? seriesResumePosition : nil)
                }
            } else {
                let movieKey = content.contentKey
                // Independent requests should not block one another. Publish
                // the collection immediately instead of waiting for history
                // and every related-group lookup to complete.
                async let loadedResume = try? await api.loadWatchProgress(movieKey)
                async let loadedCollection = try? await api.loadMovieCollection(movieKey)
                async let loadedGroups = try? await api.loadTitleGroups(movieKey, sort: "release")
                var resolvedCollection = await loadedCollection
                try Task.checkCancellation()
                collection = resolvedCollection
                var resolvedGroups = await loadedGroups?.groups ?? []
                try Task.checkCancellation()
                titleGroups = resolvedGroups.filter { !$0.releasedMembers.isEmpty && $0.name != resolvedCollection?.collection?.name }
                if resolvedCollection?.collection == nil && resolvedGroups.isEmpty {
                    // A duplicate library entry can lack the TMDB match held by its
                    // same-title, same-year counterpart. Use that match for links only.
                    if let results = try? await api.searchDatabase(content.title),
                       let year = content.year {
                        let matches = results.results.filter {
                            $0.kind == "movie" && $0.contentKey != content.contentKey &&
                            $0.year == year && $0.title.caseInsensitiveCompare(content.title) == .orderedSame
                        }
                        for match in matches {
                            async let candidateRequest = try? await api.loadMovieCollection(match.contentKey)
                            async let groupRequest = try? await api.loadTitleGroups(match.contentKey, sort: "release")
                            let (candidate, groups) = await (candidateRequest, groupRequest)
                            if candidate?.collection != nil || !(groups?.groups.isEmpty ?? true) {
                                resolvedCollection = candidate
                                resolvedGroups = groups?.groups ?? []
                                break
                            }
                        }
                    }
                }
                try Task.checkCancellation()
                resume = await loadedResume
                collection = resolvedCollection
                titleGroups = resolvedGroups.filter { !$0.releasedMembers.isEmpty && $0.name != resolvedCollection?.collection?.name }
                if autoplay { play(content.contentKey) }
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func play(_ key: String, episode: EpisodeRecord? = nil, restart: Bool = false, resumePosition: Double? = nil) {
        guard !loading else { return }
        preparingEpisode = episode
        loading = true
        error = nil
        playbackFailure = nil
        playbackLifecycle.begin { stop(); close() }
        playbackTask = Task {
            defer { loading = false; preparingEpisode = nil }
            do {
                async let response = api.loadPlayback(key)
                async let saved = api.loadWatchProgress(key)
                let resolved = try await response
                let progress = try? await saved
                try Task.checkCancellation()
                let newPlayer = try makePlaybackPlayer(response: resolved)
                let seekPosition = resumePosition ?? progress.flatMap {
                    ViewingProgressPolicy.canResume(position: $0.positionSeconds, duration: $0.durationSeconds) ? $0.positionSeconds : nil
                }
                if !restart, let seekPosition, seekPosition.isFinite, seekPosition > 0 {
                    await newPlayer.seek(
                        to: CMTime(seconds: seekPosition, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                }
                try Task.checkCancellation()
                playbackKey = key
                activeEpisode = episode
                subtitles = resolved.subtitles
                player = newPlayer
                playbackLifecycle.attach(newPlayer)
                newPlayer.play()
            } catch is CancellationError {
            } catch {
                playbackLifecycle.end()
                self.error = error.localizedDescription
            }
        }
    }

    private func stop() {
        playbackFailure = nil
        playbackTask?.cancel()
        playbackTask = nil
        playbackLifecycle.end()
        guard let current = player else { return }
        let position = current.currentTime().seconds
        let duration = reliablePlaybackDuration(for: current)
        if let activeEpisode, duration > 0 {
            if position / duration >= 0.9 {
                watched.insert(activeEpisode.id)
                if seriesResumeEpisode?.id == activeEpisode.id {
                    seriesResumeEpisode = nil
                    seriesResumePosition = nil
                }
            } else if SeriesResumePolicy.canResume(position: position, duration: duration) {
                watched.remove(activeEpisode.id)
                seriesResumeEpisode = activeEpisode
                seriesResumePosition = position
            }
        }
        let savedKey = playbackKey
        let profileID = api.activeProfile?.id
        Task { await api.saveWatchProgress(savedKey, position: position, duration: duration, profileID: profileID) }
        destroyPlaybackPlayer(&player)
    }

    private func retryPlayback() {
        guard let current = player else { return }
        let position = current.currentTime().seconds
        pendingRetry = (playbackKey, activeEpisode, position)
        stop()
    }

    private func nextEpisode() {
        guard let activeEpisode, let index = episodes.firstIndex(where: { $0.id == activeEpisode.id }) else {
            stop()
            return
        }
        watched.insert(activeEpisode.id)
        let next = episodes.dropFirst(index + 1).first(where: \.isPlaybackAvailable)
        stop()
        nextCountdown = countdownTotal
        pendingNext = next
    }

    private func upNext(_ episode: EpisodeRecord) -> some View {
        let total = max(1, countdownTotal)
        let elapsed = autoplayNext ? Double(total - nextCountdown) / Double(total) : 0
        return HStack(spacing: 28) {
            poster(episode.thumbnailURL, width: 320, height: 180)
            VStack(alignment: .leading, spacing: 13) {
                eyebrow(autoplayNext ? "NEXT CHAPTER · \(nextCountdown)" : "NEXT CHAPTER READY")
                Text(episode.title)
                    .font(.system(size: 32, weight: .semibold, design: .serif))
                    .lineLimit(2)
                Text("Season \(episode.season), Episode \(episode.episode)")
                    .font(.system(size: 17))
                    .foregroundStyle(OGTVTheme.textSecondary)
                if autoplayNext {
                    CinemaProgressBar(value: elapsed, height: 5, tint: OGTVTheme.accent)
                        .frame(width: 380)
                    Text("Starting automatically in \(nextCountdown) \(nextCountdown == 1 ? "second" : "seconds")")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                } else {
                    Text("Automatic next episode is off. Start it when you are ready.")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                }
                HStack(spacing: 14) {
                    Button("Play now") {
                        pendingNext = nil
                        season = episode.season
                        play(key(episode), episode: episode)
                    }
                    .buttonStyle(OGTVFocusStyle(prominent: true))
                    .focusEffectDisabled()
                    .focused($upNextFocused)
                    Button("Stay here") { dismissUpNext(focusOn: episode) }
                        .buttonStyle(OGTVFocusStyle())
                        .focusEffectDisabled()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(32)
        .frame(maxWidth: 1180)
        .ogtvGlass(cornerRadius: 30)
        .shadow(color: .black.opacity(0.5), radius: 34, y: 14)
        .focusSection()
        .padding(.horizontal, 60)
        .task(id: episode.id) {
            nextCountdown = countdownTotal
            guard autoplayNext else { return }
            while nextCountdown > 0 {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard pendingNext?.id == episode.id, !Task.isCancelled else { return }
                nextCountdown -= 1
            }
            guard pendingNext?.id == episode.id else { return }
            pendingNext = nil
            season = episode.season
            play(key(episode), episode: episode)
        }
    }

    private func dismissUpNext(focusOn episode: EpisodeRecord) {
        pendingNext = nil
        season = episode.season
        showingSeasonEpisodes = true
        seasonFocusTask?.cancel()
        seasonTargetEpisode = episode.id
        seasonFocusTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard pendingNext == nil, !Task.isCancelled else { return }
            focused = episode.id
            seasonTargetEpisode = nil
        }
    }

    private func mark(_ ep: EpisodeRecord, _ value: Bool) async {
        do {
            try await api.setWatched(key(ep), watched: value)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                if seriesResumeEpisode?.id == ep.id {
                    seriesResumeEpisode = nil
                    seriesResumePosition = nil
                }
                if value {
                    watched.insert(ep.id)
                    expanded.remove(ep.id)
                } else {
                    watched.remove(ep.id)
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func startTrailer(_ url: URL) {
        let newPlayer = AVPlayer(url: url)
        trailer = newPlayer
        playbackLifecycle.begin {
            newPlayer.pause()
            self.trailer = nil
            close()
        }
        playbackLifecycle.attach(newPlayer)
        newPlayer.play()
    }
}

private struct TrailerExperience: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) { }
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
    }
}
