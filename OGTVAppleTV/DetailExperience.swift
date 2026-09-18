import SwiftUI
import AVKit

struct DetailExperience: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var playbackLifecycle: PlaybackLifecycle
    @Environment(\.scenePhase) private var scenePhase
    let item: MediaItem
    let close: () -> Void
    var autoplay = false
    var resumeEntry: MediaItem? = nil
    @State private var detail: MediaItem?
    @State private var season = 1
    @State private var expanded = Set<String>()
    @State private var watched = Set<String>()
    @State private var collection: MovieCollectionResponse?
    @State private var openedMovie: MediaItem?
    @State private var player: AVPlayer?
    @State private var trailer: AVPlayer?
    @State private var playbackKey = ""
    @State private var activeEpisode: EpisodeRecord?
    @State private var subtitles: [PlaybackSubtitle] = []
    @State private var loading = false
    @State private var error: String?
    @State private var resume: WatchProgress?
    @State private var pendingNext: EpisodeRecord?
    @State private var nextCountdown = 5
    @State private var seasonTargetEpisode: String?
    @State private var seasonFocusTask: Task<Void, Never>?
    @State private var playbackTask: Task<Void, Never>?
    @State private var playbackFailure: String?
    @State private var pendingRetry: (key: String, episode: EpisodeRecord?, position: Double)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: String?
    private var content: MediaItem { detail ?? item }
    private var episodes: [EpisodeRecord] { content.metadata.episodes.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) } }
    private var seasons: [Int] { Array(Set(episodes.map(\.season))).sorted() }
    private var visible: [EpisodeRecord] { episodes.filter { $0.season == season } }
    private func key(_ ep: EpisodeRecord) -> String { ep.episodeKey ?? "\(content.contentKey):s\(ep.season):e\(ep.episode)" }
    private func completeSeason(_ value: Int) -> Bool { let rows = episodes.filter { $0.season == value }; return !rows.isEmpty && rows.allSatisfy { $0.isPlaybackAvailable && watched.contains($0.id) } }

    var body: some View {
        ZStack {
            CinematicBackground(urls: [content.backdrop] + content.metadata.backdrops + content.metadata.images, title: content.title)
            if content.kind == "tv" { seriesRoom } else { screeningRoom }
            if loading { VStack(spacing: 16) { ProgressView(); Text("Preparing your screening") }.padding(36).ogtvGlass() }
            if let pendingNext { upNext(pendingNext) }
        }
        .task(id: item.contentKey) { await prepare() }
        .onExitCommand(perform: close)
        .onDisappear { seasonFocusTask?.cancel(); if player == nil && trailer == nil { playbackTask?.cancel() } }
        .fullScreenCover(item: $openedMovie) { movie in DetailExperience(item: movie, close: { openedMovie = nil }).environmentObject(api) }
        .fullScreenCover(isPresented: Binding(get: { player != nil }, set: { if !$0 { stop() } }), onDismiss: {
            if let retry = pendingRetry {
                pendingRetry = nil
                play(retry.key, episode: retry.episode, resumePosition: retry.position)
            }
        }) {
            if let player {
                ZStack {
                SystemPlayer(player: player, contentKey: playbackKey, subtitles: subtitles,
                    mediaTitle: activeEpisode.map { "\(content.title) — \($0.title)" } ?? content.title,
                    mediaDescription: activeEpisode?.description ?? content.overview,
                    mediaArtworkURL: activeEpisode?.thumbnailURL ?? content.poster,
                    onPlaybackEnded: nextEpisode,
                    onPlaybackFailure: { message in player.pause(); playbackFailure = message })
                    .id(ObjectIdentifier(player)).environmentObject(api).ignoresSafeArea()
                if let playbackFailure {
                    VStack(spacing: 22) {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 40)).foregroundStyle(OGTVTheme.accent)
                        Text("Let’s reconnect").font(.system(size: 34, weight: .semibold, design: .serif))
                        Text(playbackFailure).font(.system(size: 21)).multilineTextAlignment(.center).frame(maxWidth: 680)
                        HStack(spacing: 18) {
                            Button("Retry playback") { retryPlayback() }.buttonStyle(OGTVFocusStyle(prominent: true)).focusEffectDisabled()
                            Button("Return to details") { stop() }.buttonStyle(OGTVFocusStyle()).focusEffectDisabled()
                        }
                    }.padding(44).background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 26))
                }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { pendingNext = nil; pendingRetry = nil; playbackLifecycle.suspend() }
        }
        .fullScreenCover(isPresented: Binding(get: { trailer != nil }, set: { if !$0 { trailer?.pause(); trailer = nil; playbackLifecycle.end() } })) {
            if let trailer { TrailerExperience(player: trailer).ignoresSafeArea() }
        }
    }

    private var screeningRoom: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    Spacer(minLength: max(60, geometry.size.height * 0.32))
                    HStack(alignment: .bottom, spacing: 38) {
                        poster(content.poster, width: 235, height: 350)
                        VStack(alignment: .leading, spacing: 18) {
                            eyebrow("THE SCREENING ROOM")
                            Text(content.title).font(.system(size: 62, weight: .semibold, design: .serif)).lineLimit(2)
                            facts
                            Text(content.overview).font(.system(size: 21)).lineLimit(4).foregroundStyle(.white.opacity(0.82))
                            HStack(spacing: 16) {
                                Button { play(content.contentKey) } label: { Label(resume.map { ViewingProgressPolicy.canResume(position: $0.positionSeconds, duration: $0.durationSeconds) } == true ? "Continue film" : "Start screening", systemImage: "play.fill") }
                                    .buttonStyle(OGTVFocusStyle(prominent: true)).focusEffectDisabled()
                                    .contextMenu {
                                        Button("Report missing artwork") { Task { await api.reportMaintenanceIssue(content.contentKey, issue: "artwork") } }
                                        Button("Report incorrect metadata") { Task { await api.reportMaintenanceIssue(content.contentKey, issue: "metadata") } }
                                    }
                                if resume != nil { Button("Restart") { play(content.contentKey, restart: true) }.buttonStyle(OGTVFocusStyle()).focusEffectDisabled() }
                                if let url = URL(string: content.trailerURL), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                                    Button { trailer = AVPlayer(url: url); if let trailer { playbackLifecycle.begin { trailer.pause(); self.trailer = nil; close() }; playbackLifecycle.attach(trailer); trailer.play() } } label: { Label("Trailer", systemImage: "film") }
                                        .buttonStyle(OGTVFocusStyle()).focusEffectDisabled()
                                }
                            }
                            errorLabel
                        }.frame(maxWidth: 950, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                    if let collection, collection.releasedMembers.count > 1 { timeline(collection) }
                    if !content.metadata.cast.isEmpty { castRail }
                }.padding(.horizontal, 72).padding(.bottom, 56)
            }
        }
    }

    private var seriesRoom: some View {
        HStack(alignment: .top, spacing: 42) {
            VStack(alignment: .leading, spacing: 18) {
                eyebrow("THE SERIES ROOM")
                Text(content.title).font(.system(size: 44, weight: .semibold, design: .serif)).lineLimit(2)
                facts
                Text(content.overview).font(.system(size: 18)).lineLimit(3).foregroundStyle(OGTVTheme.textSecondary)
                poster(content.metadata.seasons.first(where: { $0.season == season })?.poster ?? content.poster, width: 260, height: 390)
                    .overlay(alignment: .topTrailing) {
                        if completeSeason(season) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 30))
                                .foregroundStyle(OGTVTheme.success).padding(14).shadow(radius: 4)
                        }
                    }
                Text("Season \(season)").font(.system(size: 26, weight: .semibold, design: .serif))
                Text("\(visible.filter { watched.contains($0.id) }.count) of \(visible.count) episodes completed")
                    .font(.system(size: 16)).foregroundStyle(OGTVTheme.textSecondary)
                Text("Up / Down to browse. Left / Right to jump seasons.")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.45))
                Spacer(minLength: 0)
            }.frame(width: 370, alignment: .leading)
            VStack(alignment: .leading, spacing: 20) {
                SectionHeading(eyebrow: "EVERY CHAPTER", title: "Episode guide", trailing: "\(episodes.count) EPISODES")
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                            ForEach(seasons, id: \.self) { value in
                                Section {
                                    ForEach(episodes.filter { $0.season == value }) { ep in
                                        episodeRow(ep).id(ep.id)
                                    }
                                } header: {
                                    HStack {
                                        Text("Season \(value)").font(.system(size: 25, weight: .semibold, design: .serif))
                                        Spacer()
                                        if completeSeason(value) {
                                            Label("Completed", systemImage: "checkmark.circle.fill")
                                                .font(.system(size: 15)).foregroundStyle(OGTVTheme.success)
                                        }
                                    }.padding(.horizontal, 12).padding(.vertical, 16)
                                        .background(OGTVTheme.background.opacity(0.85))
                                        .id("season-header-\(value)")
                                }
                            }
                        }.padding(8)
                    }
                    .onChange(of: focused) { _, id in
                        guard let id, let ep = episodes.first(where: { $0.id == id }) else { return }
                        season = ep.season
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: seasonTargetEpisode) { _, target in
                        if let target { proxy.scrollTo(target, anchor: .center) }
                    }
                }
                errorLabel
            }
        }.padding(.horizontal, 64).padding(.vertical, 58)
    }

    private func episodeRow(_ ep: EpisodeRecord) -> some View {
        let completed = watched.contains(ep.id)
        let locked = !ep.isPlaybackAvailable
        let slim = locked || (completed && !expanded.contains(ep.id))
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                if completed { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { if expanded.contains(ep.id) { expanded.remove(ep.id) } else { expanded.insert(ep.id) } } }
                else if !locked { play(key(ep), episode: ep) }
            } label: {
                HStack(spacing: 18) {
                    if !slim { poster(ep.thumbnailURL, width: 205, height: 116) }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) { Text(String(format: "%02d", ep.episode)).font(.system(size: 17, weight: .black, design: .monospaced)).foregroundStyle(OGTVTheme.accent); Text(ep.title).font(.system(size: slim ? 19 : 23, weight: .semibold)).lineLimit(1) }
                        if !slim { Text(ep.description).font(.system(size: 17)).lineLimit(3).foregroundStyle(OGTVTheme.textSecondary); if let date = ep.airDate { Text(releaseDate(date)).font(.system(size: 14)).foregroundStyle(.white.opacity(0.48)) } }
                    }
                    Spacer(minLength: 12)
                    if locked { Label(ep.airDate.map(releaseDate) ?? "Coming soon", systemImage: "lock.fill").font(.system(size: 15)).foregroundStyle(.white.opacity(0.58)) }
                    else if completed { Label("Completed", systemImage: "checkmark.circle.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(OGTVTheme.success); Image(systemName: expanded.contains(ep.id) ? "chevron.up" : "chevron.down").font(.system(size: 13)) }
                    else { Image(systemName: "play.fill").font(.system(size: 23)).foregroundStyle(OGTVTheme.accent) }
                }.padding(slim ? 18 : 20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(focused == ep.id ? OGTVTheme.accent : .white.opacity(0.1), lineWidth: focused == ep.id ? 2 : 1))
            }.buttonStyle(OGTVRowButtonStyle()).focusEffectDisabled().focused($focused, equals: ep.id)
                .contextMenu {
                    if !locked {
                        Button(completed ? "Mark unwatched" : "Mark watched") { Task { await mark(ep, !completed) } }
                        Button(completeSeason(ep.season) ? "Mark season unwatched" : "Mark season watched") {
                            let state = !completeSeason(ep.season)
                            Task { for row in episodes.filter({ $0.season == ep.season && $0.isPlaybackAvailable }) { await mark(row, state) } }
                        }
                        Button("Report playback problem") { Task { await api.reportMaintenanceIssue(key(ep), issue: "playback") } }
                        Button("Report subtitle problem") { Task { await api.reportMaintenanceIssue(key(ep), issue: "subtitle") } }
                    }
                    Button("Report incorrect metadata") { Task { await api.reportMaintenanceIssue(content.contentKey, issue: "metadata") } }
                }
            if completed && !slim { Button { play(key(ep), episode: ep, restart: true) } label: { Label("Restart episode", systemImage: "arrow.counterclockwise") }.buttonStyle(OGTVFocusStyle()).focusEffectDisabled() }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.88), value: watched.contains(ep.id))
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.88), value: expanded.contains(ep.id))
        .onMoveCommand { direction in
            if direction == .left { switchSeason(-1, from: ep) }
            else if direction == .right { switchSeason(1, from: ep) }
        }
    }

    private func switchSeason(_ step: Int, from episode: EpisodeRecord) {
        guard let index = seasons.firstIndex(of: season), seasons.indices.contains(index + step) else { return }
        let nextSeason = seasons[index + step]
        let target = episodes.filter { $0.season == nextSeason }.min {
            abs($0.episode - episode.episode) < abs($1.episode - episode.episode)
        }
        seasonFocusTask?.cancel()
        seasonTargetEpisode = target?.id
        focused = nil
        withAnimation(.easeInOut(duration: 0.2)) { season = nextSeason }
        // Wait for the new lazy rows to be mounted before restoring focus.
        seasonFocusTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard !Task.isCancelled else { return }
            focused = target?.id
            seasonTargetEpisode = nil
        }
    }

    private func timeline(_ collection: MovieCollectionResponse) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeading(eyebrow: "CONNECTED STORIES", title: collection.collection?.name ?? "Collection")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 26) { ForEach(collection.releasedMembers.sorted { $0.releaseDate < $1.releaseDate }) { member in
                    Button { if let key = member.contentKey { Task { openedMovie = try? await api.loadTitle(key, refresh: true) } } else { error = "This film is not available in your library yet." } } label: {
                        VStack(alignment: .leading, spacing: 10) { poster(member.poster, width: 155, height: 230); Text(member.title).font(.system(size: 16, weight: .semibold)).lineLimit(1); Text(releaseDate(member.releaseDate)).font(.system(size: 13)).foregroundStyle(OGTVTheme.textSecondary) }.frame(width: 155)
                    }.buttonStyle(PosterFocusStyle()).focusEffectDisabled()
                } }.padding(.vertical, 16)
            }
        }
    }
    private func poster(_ url: String, width: CGFloat, height: CGFloat) -> some View { OGTVArtwork(url: url, title: content.title).frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: 20)).shadow(color: .black.opacity(0.5), radius: 15, y: 8) }
    private var castRail: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeading(eyebrow: "BEHIND THE STORY", title: "Cast")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(content.metadata.cast.prefix(16)) { person in
                        VStack(alignment: .leading, spacing: 8) {
                            OGTVArtwork(url: person.imageURL, title: person.name).frame(width: 110, height: 145).clipShape(RoundedRectangle(cornerRadius: 14))
                            Text(person.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            Text(person.character).font(.system(size: 13)).lineLimit(1).foregroundStyle(OGTVTheme.textSecondary)
                        }.frame(width: 150, alignment: .leading)
                    }
                }
            }
        }
    }
    private func eyebrow(_ text: String) -> some View { Text(text).font(.system(size: 13, weight: .black)).tracking(3).foregroundStyle(OGTVTheme.accent) }
    private var facts: some View { HStack(spacing: 10) { if let year = content.year { MetadataPill(text: String(year)) }; if let rating = content.rating { MetadataPill(text: String(format: "★ %.1f", rating), tint: .yellow) }; if !content.runtime.isEmpty { MetadataPill(text: content.runtime) } } }
    @ViewBuilder private var errorLabel: some View { if let error { Text(error).font(.system(size: 17)).foregroundStyle(OGTVTheme.warning) } }
    private func releaseDate(_ raw: String) -> String { let parser = DateFormatter(); parser.dateFormat = "yyyy-MM-dd"; parser.locale = Locale(identifier: "en_US_POSIX"); guard let date = parser.date(from: String(raw.prefix(10))) else { return raw }; return date.formatted(.dateTime.month(.wide).day().year()) }

    private func prepare() async {
        do {
            detail = try await api.loadTitle(item.parentContentKey ?? item.contentKey, refresh: true)
            if content.kind == "tv" {
                watched = Set(episodes.filter { $0.watched || ($0.progressPercent ?? 0) >= 90 }.map(\.id))
                if let history = try? await api.loadWatchHistory(for: content.contentKey) {
                    for entry in history where entry.completed || (entry.durationSeconds > 0 && entry.positionSeconds / entry.durationSeconds >= 0.9) {
                        let parts = entry.episodeKey?.split(separator: ":") ?? []
                        if parts.count >= 2,
                           let s = Int(parts[parts.count - 2].replacingOccurrences(of: "s", with: "")),
                           let e = Int(parts[parts.count - 1].replacingOccurrences(of: "e", with: "")),
                           let ep = episodes.first(where: { $0.season == s && $0.episode == e }) { watched.insert(ep.id) }
                    }
                }
                var target: EpisodeRecord?
                if autoplay, let entry = resumeEntry,
                   let current = episodes.firstIndex(where: {
                       $0.season == (entry.lastSeason ?? entry.season) && $0.episode == (entry.lastEpisode ?? entry.episode)
                   }) {
                    target = entry.historyCompleted
                        ? episodes.dropFirst(current + 1).first(where: \.isPlaybackAvailable)
                        : episodes[current]
                }
                if target?.isPlaybackAvailable == false { target = nil }
                target = target ?? episodes.first { $0.season > 0 && !watched.contains($0.id) && $0.isPlaybackAvailable } ?? episodes.first
                season = target?.season ?? 1; focused = target?.id
                if autoplay, let target, target.isPlaybackAvailable { play(key(target), episode: target) }
            } else {
                resume = try? await api.loadWatchProgress(content.contentKey)
                collection = try? await api.loadMovieCollection(content.contentKey)
                if autoplay { play(content.contentKey) }
            }
        } catch { self.error = error.localizedDescription }
    }
    private func play(_ key: String, episode: EpisodeRecord? = nil, restart: Bool = false, resumePosition: Double? = nil) {
        guard !loading else { return }; loading = true; error = nil; playbackFailure = nil
        playbackLifecycle.begin { stop(); close() }
        playbackTask = Task {
            defer { loading = false }
            do {
                async let response = api.loadPlayback(key)
                async let saved = api.loadWatchProgress(key)
                let resolved = try await response
                let progress = try? await saved
                try Task.checkCancellation()
                let newPlayer = try makePlaybackPlayer(response: resolved)
                let seekPosition = resumePosition ?? progress.flatMap { ViewingProgressPolicy.canResume(position: $0.positionSeconds, duration: $0.durationSeconds) ? $0.positionSeconds : nil }
                if !restart, let seekPosition, seekPosition.isFinite, seekPosition > 0 { await newPlayer.seek(to: CMTime(seconds: seekPosition, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
                try Task.checkCancellation()
                playbackKey = key; activeEpisode = episode; subtitles = resolved.subtitles; player = newPlayer
                playbackLifecycle.attach(newPlayer)
                newPlayer.play()
            } catch is CancellationError { }
            catch { playbackLifecycle.end(); self.error = error.localizedDescription }
        }
    }
    private func stop() {
        playbackFailure = nil
        playbackTask?.cancel()
        playbackTask = nil
        playbackLifecycle.end()
        guard let current = player else { return }
        let position = current.currentTime().seconds; let duration = reliablePlaybackDuration(for: current)
        if let activeEpisode, duration > 0, position / duration >= 0.9 { watched.insert(activeEpisode.id) }
        let savedKey = playbackKey
        Task { await api.saveWatchProgress(savedKey, position: position, duration: duration) }
        destroyPlaybackPlayer(&player)
    }
    private func retryPlayback() {
        guard let current = player else { return }
        let position = current.currentTime().seconds
        pendingRetry = (playbackKey, activeEpisode, position)
        stop()
    }
    private func nextEpisode() {
        guard let activeEpisode, let index = episodes.firstIndex(where: { $0.id == activeEpisode.id }) else { stop(); return }
        watched.insert(activeEpisode.id)
        let next = episodes.dropFirst(index + 1).first(where: \.isPlaybackAvailable)
        stop(); pendingNext = next
    }
    private func upNext(_ episode: EpisodeRecord) -> some View {
        HStack(spacing: 28) {
            poster(episode.thumbnailURL, width: 300, height: 170)
            VStack(alignment: .leading, spacing: 14) {
                eyebrow("NEXT CHAPTER · \(nextCountdown)")
                Text(episode.title).font(.system(size: 30, weight: .semibold, design: .serif))
                Text("Season \(episode.season), Episode \(episode.episode)").foregroundStyle(OGTVTheme.textSecondary)
                HStack(spacing: 14) {
                    Button("Play now") { pendingNext = nil; season = episode.season; play(key(episode), episode: episode) }
                        .buttonStyle(OGTVFocusStyle(prominent: true)).focusEffectDisabled()
                    Button("Stay here") { pendingNext = nil }
                        .buttonStyle(OGTVFocusStyle()).focusEffectDisabled()
                }
            }
        }
        .padding(32).ogtvGlass().shadow(radius: 30)
        .task(id: episode.id) {
            nextCountdown = 5
            while nextCountdown > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard pendingNext?.id == episode.id, !Task.isCancelled else { return }
                nextCountdown -= 1
            }
            pendingNext = nil; season = episode.season; play(key(episode), episode: episode)
        }
    }
    private func mark(_ ep: EpisodeRecord, _ value: Bool) async {
        do { try await api.setWatched(key(ep), watched: value); withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { if value { watched.insert(ep.id); expanded.remove(ep.id) } else { watched.remove(ep.id) } } }
        catch { self.error = error.localizedDescription }
    }
}

private struct TrailerExperience: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController(); controller.player = player; return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) { }
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) { controller.player?.pause() }
}
