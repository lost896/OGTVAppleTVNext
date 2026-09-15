import SwiftUI
import AVKit

struct DetailExperience: View {
    @EnvironmentObject private var api: APIClient
    let item: MediaItem
    let close: () -> Void
    @State private var detail: MediaItem?
    @State private var player: AVPlayer?
    @State private var playbackKey = ""
    @State private var subtitles: [PlaybackSubtitle] = []
    @State private var loading = false
    @FocusState private var focusedID: String?

    private var content: MediaItem { detail ?? item }
    private var artwork: [String] { [content.backdrop, content.poster] + content.metadata.backdrops + content.metadata.images }
    private var episodes: [EpisodeRecord] { content.metadata.episodes.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) } }
    private var seasons: [Int] { Array(Set(episodes.map(\.season))).sorted() }

    var body: some View {
        ZStack(alignment: .topLeading) {
            CinematicBackground(urls: artwork, title: content.title)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 38) {
                    hero
                    if content.kind == "tv" { episodeBrowser } else { movieExtras }
                    Spacer(minLength: 150)
                }
                .padding(.horizontal, 72).padding(.top, 54)
            }
            Button(action: close) { Image(systemName: "chevron.left") }
                .buttonStyle(OGTVFocusStyle()).focusEffectDisabled().padding(.leading, 48).padding(.top, 24)
        }
        .task(id: item.contentKey) { detail = try? await api.loadTitle(item.contentKey, refresh: true) }
        .fullScreenCover(isPresented: Binding(get: { player != nil }, set: { if !$0 { stop() } })) {
            if let player { PlaybackExperience(player: player, title: content.title, description: content.overview, subtitles: subtitles, close: stop).ignoresSafeArea() }
        }
        .onExitCommand(perform: close)
    }

    private var hero: some View {
        HStack(alignment: .bottom, spacing: 36) {
            OGTVArtwork(url: content.poster, title: content.title, contentMode: .fit)
                .frame(width: 260, height: 390).clipShape(RoundedRectangle(cornerRadius: 22)).ogtvGlass(cornerRadius: 22)
            VStack(alignment: .leading, spacing: 18) {
                Text(content.kind == "tv" ? "SERIES" : "FEATURE FILM").font(.system(size: 14, weight: .black)).tracking(2.8).foregroundStyle(OGTVTheme.accent)
                Text(content.title).font(.system(size: 62, weight: .bold, design: .serif)).lineLimit(2)
                HStack(spacing: 10) { if let year = content.year { MetadataPill(text: String(year)) }; if !content.genres.isEmpty { MetadataPill(text: content.genres) }; if let rating = content.rating { MetadataPill(text: String(format: "★ %.1f", rating), tint: .yellow) } }
                Text(content.overview.isEmpty ? "No description is available yet." : content.overview).font(.system(size: 22)).foregroundStyle(.white.opacity(0.8)).lineLimit(5)
                if content.kind == "movie" { Button(loading ? "LOADING…" : "PLAY") { play(content.contentKey) }.font(.system(size: 21, weight: .bold)).buttonStyle(OGTVFocusStyle(prominent: true)).focusEffectDisabled().disabled(loading) }
            }
            .padding(30).frame(maxWidth: 1020, alignment: .leading).ogtvGlass()
            Spacer()
        }.frame(minHeight: 430, alignment: .bottom)
    }

    private var movieExtras: some View {
        VStack(alignment: .leading, spacing: 22) { SectionHeading(eyebrow: "MORE TO EXPLORE", title: "About this film"); Text("Artwork, metadata, and availability are supplied by the unified catalog.").font(.system(size: 20)).foregroundStyle(OGTVTheme.textSecondary) }
    }

    private var episodeBrowser: some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeading(eyebrow: "EPISODES", title: "Choose a season", trailing: "\(episodes.count) EPISODES")
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 18) { ForEach(seasons, id: \.self) { season in SeasonChip(season: season, episodes: episodes.filter { $0.season == season }) } }.padding(.vertical, 12) }
            ForEach(episodes) { episode in EpisodeRow(episode: episode, focused: focusedID == episode.id, play: { play(episode.episodeKey ?? "\(content.contentKey):s\(episode.season):e\(episode.episode)") }).focused($focusedID, equals: episode.id) }
        }
    }

    private func play(_ key: String) {
        loading = true
        Task { defer { loading = false }; guard let response = try? await api.loadPlayback(key), let url = URL(string: response.streamURL) else { return }; playbackKey = key; subtitles = response.subtitles.filter { ($0.language ?? "en").lowercased().hasPrefix("en") }; player = AVPlayer(url: url); player?.play() }
    }
    private func stop() { player?.pause(); player?.replaceCurrentItem(with: nil); player = nil }
}

private struct SeasonChip: View { let season: Int; let episodes: [EpisodeRecord]; var body: some View { Text("Season \(season)  ·  \(episodes.count)").font(.system(size: 18, weight: .bold)).padding(.horizontal, 20).padding(.vertical, 13).ogtvGlass(cornerRadius: 18) } }
private struct EpisodeRow: View { let episode: EpisodeRecord; let focused: Bool; let play: () -> Void; var body: some View { HStack(spacing: 20) { OGTVArtwork(url: episode.thumbnailURL, title: episode.title).frame(width: 190, height: 108).clipShape(RoundedRectangle(cornerRadius: 14)); VStack(alignment: .leading, spacing: 8) { Text("S\(episode.season)  ·  E\(episode.episode)").font(.system(size: 14, weight: .black)).tracking(1.4).foregroundStyle(OGTVTheme.accent); Text(episode.title).font(.system(size: 23, weight: .bold)); Text(episode.description).font(.system(size: 17)).foregroundStyle(OGTVTheme.textSecondary).lineLimit(2); if let date = episode.airDate { Text(date).font(.system(size: 14, weight: .semibold)).foregroundStyle(episode.isPlaybackAvailable ? .white.opacity(0.55) : OGTVTheme.warning) } }; Spacer(); Button(episode.isPlaybackAvailable ? "PLAY" : "LOCKED") { play() }.buttonStyle(OGTVFocusStyle(prominent: episode.isPlaybackAvailable)).focusEffectDisabled().disabled(!episode.isPlaybackAvailable) }.padding(20).ogtvGlass().overlay(RoundedRectangle(cornerRadius: 22).stroke(focused ? OGTVTheme.accent : .clear, lineWidth: 3)).animation(.spring(response: 0.25, dampingFraction: 0.8), value: focused) } }
