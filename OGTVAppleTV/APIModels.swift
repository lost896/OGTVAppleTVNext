import Foundation

enum CollectionReleasePolicy {
    static func includes(date raw: String, status: String = "", today: Date = Date()) -> Bool {
        let normalized = status.lowercased().filter { $0.isLetter }
        let unreleased: Set<String> = ["upcoming", "unreleased", "planned", "inproduction", "postproduction", "rumored", "announced", "notyetreleased"]
        guard !unreleased.contains(normalized) else { return false }
        let parts = raw.prefix(10).split(separator: "-")
        let calendar = Calendar(identifier: .gregorian)
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            // Older released catalog entries can legitimately have no date.
            return true
        }
        return date <= calendar.startOfDay(for: today)
    }
}

extension MovieGroup {
    var releasedMembers: [MovieGroupMember] {
        members.filter { CollectionReleasePolicy.includes(date: $0.releaseDate, status: $0.releaseStatus) }
    }
}

extension MovieCollectionResponse {
    var releasedMembers: [MovieCollectionMember] {
        members.filter { CollectionReleasePolicy.includes(date: $0.releaseDate) }
    }
}

struct PlaybackResponse: Decodable {
    let streamURL: String
    let headers: [String: String]
    let title: String
    let subtitles: [PlaybackSubtitle]

    enum CodingKeys: String, CodingKey {
        case streamURL = "stream_url", headers, title, subtitles
        case subtitleTracks = "subtitle_tracks"
        case subtitleURLs = "subtitle_urls"
        case subtitleURL = "subtitle_url"
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        streamURL = try box.decode(String.self, forKey: .streamURL)
        headers = try box.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        title = try box.decodeIfPresent(String.self, forKey: .title) ?? ""

        if let tracks = try? box.decode([PlaybackSubtitle].self, forKey: .subtitles) {
            subtitles = tracks
        } else if let tracks = try? box.decode([PlaybackSubtitle].self, forKey: .subtitleTracks) {
            subtitles = tracks
        } else if let urls = try? box.decode([String].self, forKey: .subtitleURLs) {
            subtitles = urls.enumerated().map { PlaybackSubtitle(url: $0.element, label: "Subtitle \($0.offset + 1)", language: nil) }
        } else if let url = try? box.decode(String.self, forKey: .subtitleURL) {
            subtitles = [PlaybackSubtitle(url: url, label: "Subtitles", language: nil)]
        } else {
            subtitles = []
        }
    }
}

struct PlaybackSubtitle: Decodable, Identifiable, Sendable {
    let url: String
    let label: String
    let language: String?
    let source: String?
    var id: String { "\(language ?? label):\(url)" }
    var isEnglish: Bool {
        let code = language?.lowercased() ?? ""
        return code == "en" || code == "eng" || code.hasPrefix("en-") || label.lowercased().contains("english")
    }

    enum CodingKeys: String, CodingKey {
        case url, label, language, source, name, src
    }

    init(url: String, label: String, language: String?, source: String? = nil) {
        self.url = url
        self.label = label
        self.language = language
        self.source = source
    }

    init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            url = value
            label = "Subtitles"
            language = nil
            source = nil
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        url = try box.decodeIfPresent(String.self, forKey: .url)
            ?? box.decode(String.self, forKey: .src)
        language = try box.decodeIfPresent(String.self, forKey: .language)
        source = try box.decodeIfPresent(String.self, forKey: .source)
        label = try box.decodeIfPresent(String.self, forKey: .label)
            ?? box.decodeIfPresent(String.self, forKey: .name)
            ?? language
            ?? "Subtitles"
    }
}

// Foundation-only policy shared with unit tests. End times need not be sorted:
// overlapping dialogue is valid WebVTT and must not disappear during a seek.
struct CaptionCue: Equatable {
    let start: Double
    let end: Double
    let text: String
}

enum CaptionTimeline {
    static func timestamp(_ value: String) -> Double? {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(parts.count) else { return nil }
        let values = parts.compactMap { Double($0) }
        guard values.count == parts.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              values.last! < 60, (parts.count == 2 || values[1] < 60) else { return nil }
        return values.reduce(0) { $0 * 60 + $1 }
    }

    static func parse(_ source: String) -> [CaptionCue] {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let times = lines[index].components(separatedBy: "-->")
            guard times.count == 2, let start = timestamp(times[0]),
                  let endToken = times[1].split(whereSeparator: { $0.isWhitespace }).first,
                  let end = timestamp(String(endToken)), end > start else { return nil }
            let text = lines.dropFirst(index + 1).joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return CaptionCue(start: start, end: end, text: text)
        }.sorted { $0.start < $1.start }
    }

    static func text(at time: Double, cues: [CaptionCue]) -> String? {
        guard time.isFinite else { return nil }
        let active = cues.prefix(while: { $0.start <= time }).filter { time < $0.end }
        let lines = active.map(\.text)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

enum ViewingProgressPolicy {
    static func canResume(position: Double, duration: Double) -> Bool {
        position.isFinite && position > 5 && (duration <= 0 || position < duration * 0.9)
    }
}

struct WatchProgress: Codable {
    let positionSeconds: Double
    let durationSeconds: Double

    enum CodingKeys: String, CodingKey {
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
    }
}

struct WatchHistoryEntry: Decodable {
    let contentKey: String
    let episodeKey: String?
    let positionSeconds: Double
    let durationSeconds: Double
    let completed: Bool
    var parentContentKey: String? = nil

    enum CodingKeys: String, CodingKey {
        case contentKey = "content_key", episodeKey = "episode_key", parentContentKey = "parent_content_key"
        case positionSeconds = "position_seconds", durationSeconds = "duration_seconds", completed
    }

    var seriesParentKey: String {
        if let parentContentKey { return parentContentKey }
        let parts = contentKey.split(separator: ":")
        if parts.count == 4, parts[0] == "tv", parts[2].hasPrefix("s"), parts[3].hasPrefix("e") {
            return parts.prefix(2).joined(separator: ":")
        }
        return contentKey
    }

    var unfinished: Bool {
        !completed && SeriesResumePolicy.canResume(position: positionSeconds, duration: durationSeconds)
    }
}

/// Core returns a playable content_key (tv:123:s4:e6), a parent_content_key
/// (tv:123), and a stored episode_key (123:4:6). Match both identities,
/// preserving the parent so episodes of different shows cannot be confused.
enum SeriesResumePolicy {
    static func canResume(position: Double, duration: Double) -> Bool {
        // A zero-position checkpoint with real duration still identifies a
        // started episode. Mark-unwatched uses 0/1, which is not playback.
        position.isFinite && duration.isFinite && position >= 0
            && (position > 0 || duration > 1)
            && (duration <= 0 || position < duration * 0.9)
    }

    static func episode(for entry: WatchHistoryEntry, in episodes: [EpisodeRecord], parentKey: String) -> EpisodeRecord? {
        guard entry.seriesParentKey == parentKey, let stored = entry.episodeKey,
              parentKey.hasPrefix("tv:") else { return nil }
        let id = String(parentKey.dropFirst(3))
        return episodes.first { ep in
            let canonical = "\(parentKey):s\(ep.season):e\(ep.episode)"
            let raw = "\(id):\(ep.season):\(ep.episode)"
            return ep.isPlaybackAvailable && (stored == canonical || stored == raw)
                && (entry.contentKey == parentKey || entry.contentKey == canonical)
        }
    }

    static func latestUnfinished(in history: [WatchHistoryEntry], episodes: [EpisodeRecord], parentKey: String) -> EpisodeRecord? {
        for entry in history where entry.unfinished {
            if let ep = episode(for: entry, in: episodes, parentKey: parentKey) { return ep }
        }
        return nil
    }
}

struct HomeResponse: Decodable {
    let lastRefreshAt: Int?
    let sections: [String: [MediaItem]]
    init(lastRefreshAt: Int?, sections: [String: [MediaItem]]) {
        self.lastRefreshAt = lastRefreshAt
        self.sections = sections
    }
    enum CodingKeys: String, CodingKey { case lastRefreshAt = "last_refresh_at", sections }
}

struct OGTVProfile: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey { case id, name }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        name = try box.decodeIfPresent(String.self, forKey: .name) ?? id
    }
}

struct ProfilesResponse: Decodable {
    let profiles: [OGTVProfile]

    enum CodingKeys: String, CodingKey { case profiles, results }

    init(from decoder: Decoder) throws {
        if let direct = try? [OGTVProfile](from: decoder) {
            profiles = direct
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try box.decodeIfPresent([OGTVProfile].self, forKey: .profiles)
            ?? box.decodeIfPresent([OGTVProfile].self, forKey: .results)
            ?? []
    }
}

struct SnapshotFeed: Decodable {
    let items: [MediaItem]
    enum CodingKeys: String, CodingKey { case items, cards, results, titles }

    init(from decoder: Decoder) throws {
        if let direct = try? [MediaItem](from: decoder) {
            items = direct
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        items = try box.decodeIfPresent([MediaItem].self, forKey: .items)
            ?? box.decodeIfPresent([MediaItem].self, forKey: .cards)
            ?? box.decodeIfPresent([MediaItem].self, forKey: .results)
            ?? box.decodeIfPresent([MediaItem].self, forKey: .titles)
            ?? []
    }
}

struct CatalogPage: Decodable {
    let items: [MediaItem]
    let nextOffset: Int?
    let total: Int?
    enum CodingKeys: String, CodingKey { case items, results, cards, nextOffset = "next_offset", total }

    init(from decoder: Decoder) throws {
        if let direct = try? [MediaItem](from: decoder) {
            items = direct
            nextOffset = nil
            total = direct.count
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        items = try box.decodeIfPresent([MediaItem].self, forKey: .items)
            ?? box.decodeIfPresent([MediaItem].self, forKey: .results)
            ?? box.decodeIfPresent([MediaItem].self, forKey: .cards)
            ?? []
        nextOffset = try box.decodeIfPresent(Int.self, forKey: .nextOffset)
        total = try box.decodeIfPresent(Int.self, forKey: .total)
    }
}

struct DatabaseTotals: Decodable {
    let movies: Int
    let tvShows: Int
    var all: Int { movies + tvShows }
    enum CodingKeys: String, CodingKey { case movies, tvShows = "tv_shows" }
}

struct ProviderSearchResponse: Decodable {
    let imported: Int
    let results: [MediaItem]
    let message: String?
    let status: String?
    let jobID: String?
    let cooldownSeconds: Int?
    enum CodingKeys: String, CodingKey {
        case imported, results, message, status
        case jobID = "job_id", cooldownSeconds = "cooldown_seconds"
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        imported = try box.decodeIfPresent(Int.self, forKey: .imported) ?? 0
        results = try box.decodeIfPresent([MediaItem].self, forKey: .results) ?? []
        message = try box.decodeIfPresent(String.self, forKey: .message)
        status = try box.decodeIfPresent(String.self, forKey: .status)
        if let string = try? box.decode(String.self, forKey: .jobID) { jobID = string }
        else if let number = try? box.decode(Int.self, forKey: .jobID) { jobID = String(number) }
        else { jobID = nil }
        cooldownSeconds = try box.decodeIfPresent(Int.self, forKey: .cooldownSeconds)
    }
}

struct CollectionResolveResponse: Decodable {
    let status: String
    let contentKey: String?
    let jobID: String?
    let results: [MediaItem]
    let message: String?
    let cooldownSeconds: Int?
    enum CodingKeys: String, CodingKey {
        case status, contentKey = "content_key", jobID = "job_id", results, message, cooldownSeconds = "cooldown_seconds"
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        status = try box.decode(String.self, forKey: .status)
        contentKey = try box.decodeIfPresent(String.self, forKey: .contentKey)
        if let string = try? box.decode(String.self, forKey: .jobID) { jobID = string }
        else if let number = try? box.decode(Int.self, forKey: .jobID) { jobID = String(number) }
        else { jobID = nil }
        results = try box.decodeIfPresent([MediaItem].self, forKey: .results) ?? []
        message = try box.decodeIfPresent(String.self, forKey: .message)
        cooldownSeconds = try box.decodeIfPresent(Int.self, forKey: .cooldownSeconds)
    }
}

struct DatabaseSearchResponse: Decodable {
    let results: [MediaItem]
    let message: String?
    init(results: [MediaItem], message: String?) {
        self.results = results
        self.message = message
    }
    enum CodingKeys: String, CodingKey { case results, items, message }
    init(from decoder: Decoder) throws {
        if let direct = try? [MediaItem](from: decoder) {
            results = direct
            message = nil
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        results = try box.decodeIfPresent([MediaItem].self, forKey: .results)
            ?? box.decodeIfPresent([MediaItem].self, forKey: .items) ?? []
        message = try box.decodeIfPresent(String.self, forKey: .message)
    }
}

struct ProviderImportResponse: Decodable {
    let jobID: String?
    let status: String?
    let contentKey: String?
    enum CodingKeys: String, CodingKey { case jobID = "job_id", id, status, contentKey = "content_key" }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? box.decode(String.self, forKey: .jobID) { jobID = value }
        else if let value = try? box.decode(Int.self, forKey: .jobID) { jobID = String(value) }
        else if let value = try? box.decode(String.self, forKey: .id) { jobID = value }
        else if let value = try? box.decode(Int.self, forKey: .id) { jobID = String(value) }
        else { jobID = nil }
        status = try box.decodeIfPresent(String.self, forKey: .status)
        contentKey = try box.decodeIfPresent(String.self, forKey: .contentKey)
    }
}

struct ProviderImportJob: Decodable {
    let status: String
    let progressPercent: Double?
    let contentKey: String?
    let message: String?
    let error: String?
    enum CodingKeys: String, CodingKey {
        case status, progressPercent = "progress_percent", progress, percent
        case contentKey = "content_key", message, error
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        status = try box.decodeIfPresent(String.self, forKey: .status) ?? "queued"
        progressPercent = Self.number(box, .progressPercent)
            ?? Self.number(box, .progress)
            ?? Self.number(box, .percent)
        contentKey = try box.decodeIfPresent(String.self, forKey: .contentKey)
        message = try box.decodeIfPresent(String.self, forKey: .message)
        error = try box.decodeIfPresent(String.self, forKey: .error)
    }
    private static func number(_ box: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let value = try? box.decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? box.decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        if let value = try? box.decodeIfPresent(String.self, forKey: key) { return Double(value) }
        return nil
    }
}

struct MovieCollectionResponse: Codable {
    let contentKey: String
    let tmdbID: Int?
    let collection: MovieCollectionSummary?
    let members: [MovieCollectionMember]

    enum CodingKeys: String, CodingKey {
        case contentKey = "content_key", tmdbID = "tmdb_id", collection, members
    }
}

struct MovieCollectionSummary: Codable {
    let id: Int
    let name: String
    let overview: String
    let poster: String
    let backdrop: String
    let memberCount: Int

    enum CodingKeys: String, CodingKey {
        case id, name, overview, poster, backdrop, memberCount = "member_count"
    }
}

struct MovieCollectionMember: Codable, Identifiable, Hashable {
    let tmdbID: Int
    let title: String
    let overview: String
    let releaseDate: String
    let year: Int?
    let poster: String
    let backdrop: String
    let contentKey: String?
    let inDatabase: Bool
    let playable: Bool
    let isCurrent: Bool
    let providerSearchQuery: String

    var id: String { contentKey ?? "tmdb:\(tmdbID)" }

    enum CodingKeys: String, CodingKey {
        case tmdbID = "tmdb_id", title, overview, releaseDate = "release_date", year, poster, backdrop
        case contentKey = "content_key", inDatabase = "in_database", playable, isCurrent = "is_current"
        case providerSearchQuery = "provider_search_query"
    }
}

struct TitleGroupsResponse: Codable {
    let contentKey: String
    let tmdbID: Int?
    let groups: [MovieGroup]

    enum CodingKeys: String, CodingKey {
        case contentKey = "content_key", tmdbID = "tmdb_id", groups
    }
}

struct CollectionsResponse: Decodable {
    let collections: [MovieGroup]
}

struct MovieGroup: Codable, Identifiable, Hashable {
    let groupKey: String
    let groupType: String
    let name: String
    let shortName: String
    let poster: String
    let memberCount: Int
    let availableCount: Int
    let playableCount: Int
    let currentMemberIndex: Int
    let defaultSort: String
    let selectedSort: String
    let supportedSorts: [String]
    let phases: [MovieGroupPhase]
    let members: [MovieGroupMember]

    var id: String { groupKey }

    enum CodingKeys: String, CodingKey {
        case groupKey = "group_key", groupType = "group_type", name, shortName = "short_name", poster
        case memberCount = "member_count", availableCount = "available_count", playableCount = "playable_count"
        case currentMemberIndex = "current_member_index", defaultSort = "default_sort"
        case selectedSort = "selected_sort", supportedSorts = "supported_sorts", phases, members
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        groupKey = try box.decode(String.self, forKey: .groupKey)
        groupType = try box.decodeIfPresent(String.self, forKey: .groupType) ?? "collection"
        name = try box.decodeIfPresent(String.self, forKey: .name) ?? "Collection"
        shortName = try box.decodeIfPresent(String.self, forKey: .shortName) ?? name
        poster = try box.decodeIfPresent(String.self, forKey: .poster) ?? ""
        members = try box.decodeIfPresent([MovieGroupMember].self, forKey: .members) ?? []
        memberCount = try box.decodeIfPresent(Int.self, forKey: .memberCount) ?? members.count
        availableCount = try box.decodeIfPresent(Int.self, forKey: .availableCount)
            ?? members.filter(\.inDatabase).count
        playableCount = try box.decodeIfPresent(Int.self, forKey: .playableCount)
            ?? members.filter(\.playable).count
        currentMemberIndex = try box.decodeIfPresent(Int.self, forKey: .currentMemberIndex)
            ?? members.firstIndex(where: \.isCurrent) ?? 0
        defaultSort = try box.decodeIfPresent(String.self, forKey: .defaultSort) ?? "release"
        selectedSort = try box.decodeIfPresent(String.self, forKey: .selectedSort) ?? defaultSort
        supportedSorts = try box.decodeIfPresent([String].self, forKey: .supportedSorts)
            ?? ["release", "story"]
        phases = try box.decodeIfPresent([MovieGroupPhase].self, forKey: .phases) ?? []
    }
}

struct MovieGroupPhase: Codable, Hashable {
    let name: String
    let phase: Int
    let saga: String
    let releaseOrderStart: Int
    let releaseOrderEnd: Int

    enum CodingKeys: String, CodingKey {
        case name, phase, saga, releaseOrderStart = "release_order_start", releaseOrderEnd = "release_order_end"
    }
}

struct MovieGroupMember: Codable, Identifiable, Hashable {
    let tmdbID: Int
    let title: String
    let year: Int?
    let phase: Int?
    let phaseOrder: Int?
    let saga: String
    let releaseDate: String
    let releaseOrder: Int?
    let storyOrder: Int?
    let timelineScope: String
    let releaseStatus: String
    let poster: String
    let backdrop: String
    let contentKey: String?
    let isCurrent: Bool
    let inDatabase: Bool
    let playable: Bool
    let providerSearchQuery: String

    var id: String { contentKey ?? "tmdb:\(tmdbID)" }

    enum CodingKeys: String, CodingKey {
        case tmdbID = "tmdb_id", title, year, phase, phaseOrder = "phase_order", saga
        case releaseDate = "release_date", releaseOrder = "release_order", storyOrder = "story_order"
        case timelineScope = "timeline_scope", releaseStatus = "release_status", poster, backdrop
        case contentKey = "content_key", isCurrent = "is_current", inDatabase = "in_database", playable
        case providerSearchQuery = "provider_search_query"
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        tmdbID = try box.decode(Int.self, forKey: .tmdbID)
        title = try box.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        year = try box.decodeIfPresent(Int.self, forKey: .year)
        phase = try box.decodeIfPresent(Int.self, forKey: .phase)
        phaseOrder = try box.decodeIfPresent(Int.self, forKey: .phaseOrder)
        saga = try box.decodeIfPresent(String.self, forKey: .saga) ?? ""
        releaseDate = try box.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
        releaseOrder = try box.decodeIfPresent(Int.self, forKey: .releaseOrder)
        storyOrder = try box.decodeIfPresent(Int.self, forKey: .storyOrder)
        timelineScope = try box.decodeIfPresent(String.self, forKey: .timelineScope) ?? ""
        releaseStatus = try box.decodeIfPresent(String.self, forKey: .releaseStatus) ?? ""
        poster = try box.decodeIfPresent(String.self, forKey: .poster) ?? ""
        backdrop = try box.decodeIfPresent(String.self, forKey: .backdrop) ?? ""
        contentKey = try box.decodeIfPresent(String.self, forKey: .contentKey)
        isCurrent = try box.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
        inDatabase = try box.decodeIfPresent(Bool.self, forKey: .inDatabase) ?? false
        playable = try box.decodeIfPresent(Bool.self, forKey: .playable) ?? false
        providerSearchQuery = try box.decodeIfPresent(String.self, forKey: .providerSearchQuery) ?? title
    }
}

struct MediaItem: Decodable, Identifiable, Hashable {
    let contentKey: String
    let kind: String
    let title: String
    let year: Int?
    let rating: Double?
    let genres: String
    let overview: String
    let runtime: String
    let position: Int
    let poster: String
    let backdrop: String
    let season: Int
    let episode: Int
    let parentContentKey: String?
    let lastEpisodeKey: String?
    let lastSeason: Int?
    let lastEpisode: Int?
    let positionSeconds: Double
    let durationSeconds: Double
    let historyCompleted: Bool
    let isCurrent: Bool
    let playable: Bool
    let providerSearchQuery: String
    let metadata: TitleMetadata
    let trailerURL: String
    var id: String { contentKey }
    var isDisplayableDatabaseEntry: Bool {
        !contentKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.caseInsensitiveCompare("Untitled") != .orderedSame
    }
    init(episode record: EpisodeRecord, parent: MediaItem, contentKey: String, position: Int) {
        self.contentKey = contentKey
        kind = "tv"
        title = parent.title
        year = parent.year
        rating = parent.rating
        genres = parent.genres
        overview = record.description
        runtime = parent.runtime
        self.position = position
        poster = parent.poster
        backdrop = record.thumbnailURL.isEmpty ? parent.backdrop : record.thumbnailURL
        season = record.season
        episode = record.episode
        parentContentKey = parent.contentKey
        lastEpisodeKey = contentKey
        lastSeason = record.season
        lastEpisode = record.episode
        positionSeconds = 0
        durationSeconds = 0
        historyCompleted = false
        isCurrent = true
        playable = true
        providerSearchQuery = parent.providerSearchQuery
        metadata = parent.metadata
        trailerURL = parent.trailerURL
    }
    enum CodingKeys: String, CodingKey {
        case contentKey = "content_key", kind, title, year, rating, genres, overview, runtime, position, poster, backdrop, season, episode
        case posterURL = "poster_url", backdropURL = "backdrop_url", parentContentKey = "parent_content_key", metadata, episodes, seasons
        case lastEpisodeKey = "last_episode_key", lastSeason = "last_season", lastEpisode = "last_episode"
        case positionSeconds = "position_seconds", durationSeconds = "duration_seconds", historyCompleted = "completed"
        case isCurrent = "is_current", imported, complete, playable, status
        case providerSearchQuery = "provider_search_query"
        case trailerURL = "trailer_url", trailer
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        contentKey = try box.decode(String.self, forKey: .contentKey)
        kind = try box.decodeIfPresent(String.self, forKey: .kind) ?? "movie"
        title = try box.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        year = try box.decodeIfPresent(Int.self, forKey: .year)
        rating = try box.decodeIfPresent(Double.self, forKey: .rating)
        genres = try box.decodeIfPresent(String.self, forKey: .genres) ?? ""
        overview = try box.decodeIfPresent(String.self, forKey: .overview) ?? ""
        runtime = try box.decodeIfPresent(String.self, forKey: .runtime) ?? ""
        position = try box.decodeIfPresent(Int.self, forKey: .position) ?? 0
        poster = try box.decodeIfPresent(String.self, forKey: .poster)
            ?? box.decodeIfPresent(String.self, forKey: .posterURL) ?? ""
        backdrop = try box.decodeIfPresent(String.self, forKey: .backdrop)
            ?? box.decodeIfPresent(String.self, forKey: .backdropURL) ?? ""
        season = try box.decodeIfPresent(Int.self, forKey: .season) ?? 0
        episode = try box.decodeIfPresent(Int.self, forKey: .episode) ?? 0
        parentContentKey = try box.decodeIfPresent(String.self, forKey: .parentContentKey)
        lastEpisodeKey = try box.decodeIfPresent(String.self, forKey: .lastEpisodeKey)
        lastSeason = try box.decodeIfPresent(Int.self, forKey: .lastSeason)
        lastEpisode = try box.decodeIfPresent(Int.self, forKey: .lastEpisode)
        positionSeconds = try box.decodeIfPresent(Double.self, forKey: .positionSeconds) ?? 0
        durationSeconds = try box.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
        historyCompleted = Self.decodeBoolean(box, boolKey: .historyCompleted) ?? false
        let booleanCurrent = try? box.decodeIfPresent(Bool.self, forKey: .isCurrent)
        let integerCurrent = try? box.decodeIfPresent(Int.self, forKey: .isCurrent)
        let completeBool = (try? box.decodeIfPresent(Bool.self, forKey: .complete)) ?? nil
        let completeInt = (try? box.decodeIfPresent(Int.self, forKey: .complete)) ?? nil
        let playableBool = (try? box.decodeIfPresent(Bool.self, forKey: .playable)) ?? nil
        let playableInt = (try? box.decodeIfPresent(Int.self, forKey: .playable)) ?? nil
        let status = (try? box.decodeIfPresent(String.self, forKey: .status)) ?? nil
        let complete = completeBool ?? completeInt.map { $0 != 0 }
        let playable = playableBool ?? playableInt.map { $0 != 0 }
        self.playable = playable ?? false
        providerSearchQuery = try box.decodeIfPresent(String.self, forKey: .providerSearchQuery) ?? title
        let readyStatus = ["ready", "complete", "completed", "playable"].contains(status?.lowercased() ?? "")
        // "imported" only means a row exists. It does not mean scraping/enrichment finished.
        isCurrent = (booleanCurrent ?? integerCurrent.map { $0 != 0 } ?? false)
            || (complete ?? false)
            || (playable ?? false)
            || readyStatus
        let nestedMetadata = try box.decodeIfPresent(TitleMetadata.self, forKey: .metadata)
        trailerURL = (try? box.decodeIfPresent(String.self, forKey: .trailerURL)) ?? nil
            ?? (try? box.decodeIfPresent(String.self, forKey: .trailer)) ?? nil
            ?? nestedMetadata?.trailerURL
            ?? ""
        let topLevelEpisodes = try box.decodeIfPresent([EpisodeRecord].self, forKey: .episodes) ?? []
        let topLevelSeasons = try box.decodeIfPresent([SeasonRecord].self, forKey: .seasons) ?? []
        // The top-level title response is the authoritative episode index. It
        // includes future episodes and their released/playable availability,
        // while metadata.episodes may be an older provider-only snapshot.
        // Retain metadata-only records as a fallback without replacing newer
        // top-level records for the same season and episode.
        var mergedEpisodes = topLevelEpisodes
        var episodeKeys = Set(topLevelEpisodes.map { "\($0.season):\($0.episode)" })
        for episode in nestedMetadata?.episodes ?? [] {
            let key = "\(episode.season):\(episode.episode)"
            if episodeKeys.insert(key).inserted {
                mergedEpisodes.append(episode)
            }
        }
        metadata = TitleMetadata(
            episodes: mergedEpisodes,
            seasons: nestedMetadata?.seasons.isEmpty == false ? nestedMetadata!.seasons : topLevelSeasons,
            images: nestedMetadata?.images ?? [],
            backdrops: nestedMetadata?.backdrops ?? [],
            cast: nestedMetadata?.cast ?? [],
            trailerURL: nestedMetadata?.trailerURL ?? trailerURL
        )
    }

    private static func decodeBoolean(
        _ box: KeyedDecodingContainer<CodingKeys>,
        boolKey key: CodingKeys
    ) -> Bool? {
        if let value = try? box.decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? box.decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        return nil
    }
}

struct TitleMetadata: Decodable, Hashable {
    let episodes: [EpisodeRecord]
    let seasons: [SeasonRecord]
    let images: [String]
    let backdrops: [String]
    let cast: [CastRecord]
    let trailerURL: String
    init(episodes: [EpisodeRecord] = [], seasons: [SeasonRecord] = [], images: [String] = [], backdrops: [String] = [], cast: [CastRecord] = [], trailerURL: String = "") {
        self.episodes = episodes
        self.seasons = seasons
        self.images = images
        self.backdrops = backdrops
        self.cast = cast
        self.trailerURL = trailerURL
    }
    enum CodingKeys: String, CodingKey {
        case episodes, seasons, images, backdrops = "tmdb_backdrops", cast
        case trailerURL = "trailer_url", trailer
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        episodes = try box.decodeIfPresent([EpisodeRecord].self, forKey: .episodes) ?? []
        seasons = try box.decodeIfPresent([SeasonRecord].self, forKey: .seasons) ?? []
        images = try box.decodeIfPresent([String].self, forKey: .images) ?? []
        backdrops = try box.decodeIfPresent([String].self, forKey: .backdrops) ?? []
        cast = try box.decodeIfPresent([CastRecord].self, forKey: .cast) ?? []
        trailerURL = (try? box.decodeIfPresent(String.self, forKey: .trailerURL)) ?? nil
            ?? (try? box.decodeIfPresent(String.self, forKey: .trailer)) ?? nil
            ?? ""
    }
}

struct CastRecord: Decodable, Hashable, Identifiable {
    let name: String
    let character: String
    let imageURL: String
    let episodeCount: Int?
    var id: String { "\(name)|\(character)" }
    enum CodingKeys: String, CodingKey {
        case name, character, imageURL = "image_url"
        case episodeCount = "episode_count"
        case episodeCountCamel = "episodeCount"
        case episodesCount = "episodes_count"
        case numberOfEpisodes = "number_of_episodes"
        case totalEpisodes = "total_episodes"
        case totalEpisodeCount = "total_episode_count"
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        name = try box.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        character = try box.decodeIfPresent(String.self, forKey: .character) ?? ""
        imageURL = try box.decodeIfPresent(String.self, forKey: .imageURL) ?? ""
        episodeCount = Self.decodeCount(from: box, key: .episodeCount)
            ?? Self.decodeCount(from: box, key: .episodeCountCamel)
            ?? Self.decodeCount(from: box, key: .episodesCount)
            ?? Self.decodeCount(from: box, key: .numberOfEpisodes)
            ?? Self.decodeCount(from: box, key: .totalEpisodes)
            ?? Self.decodeCount(from: box, key: .totalEpisodeCount)
    }

    private static func decodeCount(
        from box: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) -> Int? {
        if let count = try? box.decodeIfPresent(Int.self, forKey: key) { return count }
        if let text = try? box.decodeIfPresent(String.self, forKey: key) { return Int(text) }
        return nil
    }
}

struct SeasonRecord: Decodable, Hashable {
    let season: Int
    let poster: String
    enum CodingKeys: String, CodingKey {
        case season, seasonNumber = "season_number", poster, posterURL = "poster_url"
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        season = try box.decodeIfPresent(Int.self, forKey: .season)
            ?? box.decodeIfPresent(Int.self, forKey: .seasonNumber) ?? 0
        poster = try box.decodeIfPresent(String.self, forKey: .poster)
            ?? box.decodeIfPresent(String.self, forKey: .posterURL) ?? ""
    }
}

/// Lightweight, device-local snapshot used by My List. It keeps the poster,
/// colour and playback entry point without repeating the full metadata payload.
struct SavedTitle: Codable, Hashable, Identifiable, Sendable {
    let contentKey: String
    let kind: String
    let title: String
    let year: Int?
    let rating: Double?
    let genres: String
    let overview: String
    let runtime: String
    let poster: String
    let backdrop: String
    let trailerURL: String

    var id: String { contentKey }

    init(item: MediaItem) {
        contentKey = item.contentKey
        kind = item.kind
        title = item.title
        year = item.year
        rating = item.rating
        genres = item.genres
        overview = item.overview
        runtime = item.runtime
        poster = item.poster
        backdrop = item.backdrop
        trailerURL = item.trailerURL
    }
}

extension MediaItem {
    init(saved: SavedTitle) {
        contentKey = saved.contentKey
        kind = saved.kind
        title = saved.title
        year = saved.year
        rating = saved.rating
        genres = saved.genres
        overview = saved.overview
        runtime = saved.runtime
        position = 0
        poster = saved.poster
        backdrop = saved.backdrop
        season = 0
        episode = 0
        parentContentKey = nil
        lastEpisodeKey = nil
        lastSeason = nil
        lastEpisode = nil
        positionSeconds = 0
        durationSeconds = 0
        historyCompleted = false
        isCurrent = true
        playable = true
        providerSearchQuery = saved.title
        metadata = TitleMetadata()
        trailerURL = saved.trailerURL
    }
}

struct EpisodeRecord: Decodable, Identifiable, Hashable {
    let episodeKey: String?
    let season: Int
    let episode: Int
    let title: String
    let airDate: String?
    let description: String
    let thumbnailURL: String
    let progressPercent: Double?
    let watched: Bool
    let released: Bool
    let playable: Bool
    let availabilityMessage: String
    var id: String { episodeKey ?? "s\(season)e\(episode)" }
    var hasAired: Bool {
        guard let airDate, airDate.count >= 10 else { return released }
        let parts = airDate.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = Calendar.current.date(from: DateComponents(
                year: parts[0], month: parts[1], day: parts[2]
              )) else { return released }
        return date <= Calendar.current.startOfDay(for: Date())
    }
    var isPlaybackAvailable: Bool { playable && hasAired }
    enum CodingKeys: String, CodingKey {
        case episodeKey = "episode_key", season, episode, title, airDate = "air_date", description
        case thumbnailURL = "thumbnail_url"
        case progressPercent = "progress_percent", watched
        case released, playable, availabilityMessage = "availability_message"
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        episodeKey = try box.decodeIfPresent(String.self, forKey: .episodeKey)
        season = try box.decodeIfPresent(Int.self, forKey: .season) ?? 0
        episode = try box.decodeIfPresent(Int.self, forKey: .episode) ?? 0
        title = try box.decodeIfPresent(String.self, forKey: .title) ?? "Episode \(episode)"
        airDate = try box.decodeIfPresent(String.self, forKey: .airDate)
        description = try box.decodeIfPresent(String.self, forKey: .description) ?? ""
        thumbnailURL = try box.decodeIfPresent(String.self, forKey: .thumbnailURL) ?? ""
        progressPercent = try box.decodeIfPresent(Double.self, forKey: .progressPercent)
        watched = try box.decodeIfPresent(Bool.self, forKey: .watched) ?? false
        released = Self.decodeBoolean(box, key: .released) ?? true
        playable = Self.decodeBoolean(box, key: .playable) ?? released
        availabilityMessage = try box.decodeIfPresent(String.self, forKey: .availabilityMessage) ?? ""
    }

    private static func decodeBoolean(
        _ box: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) -> Bool? {
        if let value = try? box.decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? box.decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        return nil
    }
}
