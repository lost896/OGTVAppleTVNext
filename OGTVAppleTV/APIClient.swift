import Foundation

struct CatalogQuery: Equatable {
    var bestRated = false
    var minimumRating: Double?
    var year: Int?
    var genre: String?
}

struct ViewerReportProgress: Decodable {
    let reportID: Int
    let state: String
    let message: String
    let cooldownSeconds: Int?
    let contentKey: String?

    enum CodingKeys: String, CodingKey {
        case reportID = "report_id"
        case state, message
        case cooldownSeconds = "cooldown_seconds"
        case contentKey = "content_key"
    }

    var succeeded: Bool { ["verified_no_change", "repaired"].contains(state) }
    var terminal: Bool { succeeded || ["needs_review", "failed", "received"].contains(state) }
    var label: String {
        switch state {
        case "queued":
            if let seconds = cooldownSeconds, seconds > 0 {
                return "Prioritized · checking in \(seconds / 60)m \(seconds % 60)s"
            }
            return "Prioritized · waiting for provider"
        case "checking": return "Checking provider and matching IMDb…"
        case "episodes_pending": return "Checking episode list…"
        case "verified_no_change": return "Verified · no correction needed"
        case "repaired": return "Repaired · ready to retry"
        case "needs_review": return "Needs review · no safe match confirmed"
        case "failed": return "Could not verify title"
        default: return "Report saved"
        }
    }
}

@MainActor
final class APIClient: ObservableObject {
    @Published private(set) var home: HomeResponse?
    @Published private(set) var recommendationItems: [MediaItem] = []
    @Published private(set) var theaterItems: [MediaItem] = []
    @Published private(set) var discoveryLoading = false
    @Published private(set) var theaterMessage: String?
    @Published private(set) var episodeItems: [MediaItem] = []
    @Published private(set) var feedLoading = false
    @Published private(set) var feedMessage: String?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var databaseTotals = DatabaseTotals(movies: 0, tvShows: 0)
    @Published private(set) var movieItems: [MediaItem] = []
    @Published private(set) var tvItems: [MediaItem] = []
    @Published private(set) var previouslyWatchedItems: [MediaItem] = []
    @Published private(set) var latestWatchEntry: MediaItem?
    @Published private(set) var resumeWatchingItem: MediaItem?
    @Published private(set) var loadingMoreCatalogKinds = Set<String>()
    @Published private(set) var catalogFilters: [String: CatalogQuery] = [:]
    @Published private(set) var catalogGenres: [String: [String]] = [:]
    @Published private(set) var profiles: [OGTVProfile] = []
    @Published private(set) var activeProfile: OGTVProfile?
    @Published private(set) var profilesLoading = false
    @Published private(set) var profilesError: String?
    private var baseURL = URL(string: "http://192.168.0.11:47832")!
    private let serviceDiscovery = OGTVServiceDiscovery()
    private var catalogByKey: [String: MediaItem] = [:]
    private var titleByKey: [String: MediaItem] = [:]
    private var refreshingLibrary = false
    private var activeRecommendationFeed = "popular"
    private var activeEpisodeFeed = "new"
    private var catalogOffsets: [String: Int] = [:]
    private var catalogQueries: [String: CatalogQuery] = [:]
    private var catalogAppliedFilters: [String: CatalogQuery] = [:]
    private var catalogFilterTokens: [String: Int] = [:]
    private var catalogFilterSequence = 0
    private var catalogTotals: [String: Int] = [:]
    private var exhaustedCatalogKinds = Set<String>()
    private struct WatchSaveKey: Hashable {
        let profileID: String?
        let contentKey: String
    }

    private struct ProfileHistoryResult {
        let items: [MediaItem]
        let latest: MediaItem?
        let resume: MediaItem?
        static let empty = ProfileHistoryResult(items: [], latest: nil, resume: nil)
    }

    private var pendingWatchProgress: [WatchSaveKey: WatchProgress] = [:]
    private var watchSaveInFlight = Set<WatchSaveKey>()
    private var profileGeneration = 0
    private let requestTimeout: TimeInterval = 15
    private let legacyHiddenHistoryKey = "hiddenPreviouslyWatchedContentKeys"
    private let hiddenHistoryMigrationKey = "ogtv.hiddenHistory.migrated.v2"
    private let cachedProfilesKey = "ogtv.profiles.cache.v1"
    private let selectedProfileKey = "ogtv.profile.current.v1"
    private let recoverableConnectionCodes: Set<Int> = [
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorNotConnectedToInternet
    ]

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: cachedProfilesKey),
           let cached = try? JSONDecoder().decode([OGTVProfile].self, from: data) {
            profiles = cached
        }
        if let selectedID = defaults.string(forKey: selectedProfileKey),
           let match = profiles.first(where: { $0.id == selectedID }) {
            activeProfile = match
        }
    }

    private func profileRequest(url: URL, profileID: String?) -> URLRequest {
        var request = URLRequest(url: url)
        if let profileID, !profileID.isEmpty {
            request.setValue(profileID, forHTTPHeaderField: "X-OGTV-Profile")
        }
        return request
    }

    private func endpoint(_ components: String...) -> URL {
        components.reduce(baseURL) { url, component in
            url.appendingPathComponent(component)
        }
    }

    var serverLabel: String {
        guard let host = baseURL.host, !host.isEmpty else { return baseURL.absoluteString }
        if let port = baseURL.port { return "\(host):\(port)" }
        return host
    }

    func loadProfiles(refreshHistory: Bool = true) async {
        guard !profilesLoading else { return }
        profilesLoading = true
        profilesError = nil
        defer { profilesLoading = false }
        do {
            var request = URLRequest(url: endpoint("api", "profiles"))
            request.timeoutInterval = requestTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: request.url!)
            let decoded = try JSONDecoder().decode(ProfilesResponse.self, from: data).profiles
            var seen = Set<String>()
            let cleaned = decoded.compactMap { profile -> OGTVProfile? in
                let id = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, seen.insert(id).inserted else { return nil }
                return OGTVProfile(id: id, name: name.isEmpty ? id : name)
            }
            profiles = cleaned
            persistProfiles()
            guard !cleaned.isEmpty else {
                applyActiveProfile(nil, reloadHistory: refreshHistory && home != nil)
                return
            }
            let preferredID = activeProfile?.id ?? UserDefaults.standard.string(forKey: selectedProfileKey)
            let chosen = cleaned.first { $0.id == preferredID } ?? cleaned[0]
            applyActiveProfile(chosen, reloadHistory: refreshHistory && home != nil)
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            profilesError = error.localizedDescription
        }
    }

    func selectProfile(_ profile: OGTVProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
            persistProfiles()
        }
        applyActiveProfile(profile, reloadHistory: true)
    }

    private func applyActiveProfile(_ profile: OGTVProfile?, reloadHistory: Bool) {
        let changed = activeProfile?.id != profile?.id
        activeProfile = profile
        persistActiveProfile()
        guard changed else { return }
        profileGeneration += 1
        previouslyWatchedItems = []
        latestWatchEntry = nil
        resumeWatchingItem = nil
        if reloadHistory, home != nil {
            Task { await refreshProfileHistory() }
        }
    }

    private func persistProfiles() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: cachedProfilesKey)
    }

    private func persistActiveProfile() {
        if let id = activeProfile?.id, !id.isEmpty {
            UserDefaults.standard.set(id, forKey: selectedProfileKey)
        } else {
            UserDefaults.standard.removeObject(forKey: selectedProfileKey)
        }
    }

    func catalogFilter(kind: String) -> CatalogQuery {
        catalogFilters[kind] ?? CatalogQuery()
    }

    func artworkURL(_ rawURL: String) -> URL? {
        guard let remoteURL = URL(string: rawURL), !rawURL.isEmpty else { return nil }
        guard remoteURL.host?.lowercased() == "img.xcdn.to" else { return remoteURL }
        // xcdn mirrors TMDB's /t/p/{size}/{file} paths but may serve WebP
        // bytes under a .jpg URL. tvOS cannot reliably decode that mismatch.
        // The same poster file is available from TMDB as an actual JPEG.
        let filename = remoteURL.lastPathComponent
        guard !filename.isEmpty else { return remoteURL }
        return URL(string: "https://image.tmdb.org/t/p/w780/\(filename)")
    }

    func loadHome() async {
        guard !loading else { return }
        loading = true; error = nil
        home = nil
        recommendationItems = []
        episodeItems = []
        previouslyWatchedItems = []
        latestWatchEntry = nil
        resumeWatchingItem = nil
        activeRecommendationFeed = "popular"
        activeEpisodeFeed = "new"
        defer { loading = false }
        do {
            if let discoveredURL = await serviceDiscovery.discover() {
                baseURL = discoveredURL
            }
            async let profilesLoad: Void = loadProfiles(refreshHistory: false)
            var request = URLRequest(url: endpoint("api", "home"))
            request.timeoutInterval = requestTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: request.url!)
            let snapshot = try JSONDecoder().decode(HomeResponse.self, from: data)
            async let movies = fetchCatalog(kind: "movie")
            async let tvShows = fetchCatalog(kind: "tv")
            let movieCatalog = try await movies
            let tvCatalog = try await tvShows
            let databaseCards = movieCatalog.items + tvCatalog.items
            databaseTotals = (try? await fetchDatabaseTotals())
                ?? DatabaseTotals(movies: movieCatalog.total, tvShows: tvCatalog.total)
            catalogByKey = Dictionary(uniqueKeysWithValues: databaseCards.map { ($0.contentKey, $0) })
            let hydrated = try await hydrateHome(snapshot)
            let historyGeneration = profileGeneration
            let historyProfileID = activeProfile?.id
            let history = await fetchPreviouslyWatched(profileID: historyProfileID)
            movieItems = movieCatalog.items
            tvItems = tvCatalog.items
            recommendationItems = hydrated.sections["recommendation"] ?? []
            episodeItems = hydrated.sections["episode"] ?? []
            if profileGeneration == historyGeneration, activeProfile?.id == historyProfileID {
                previouslyWatchedItems = history.items
                latestWatchEntry = history.latest
                resumeWatchingItem = history.resume
            }
            home = hydrated
            await profilesLoad
            if profileGeneration != historyGeneration || activeProfile?.id != historyProfileID {
                await refreshProfileHistory()
            }
            await loadDiscoverySnapshots()
        } catch { self.error = error.localizedDescription }
    }

    /// Quiet periodic refresh used while the app is open. Existing content is
    /// retained if the Windows service is temporarily unavailable.
    func refreshLibrary() async {
        guard !loading, !refreshingLibrary else { return }
        refreshingLibrary = true
        defer { refreshingLibrary = false }
        let historyGeneration = profileGeneration
        let historyProfileID = activeProfile?.id
        do {
            async let movies = fetchCatalog(kind: "movie")
            async let shows = fetchCatalog(kind: "tv")
            let movieCatalog = try await movies
            let showCatalog = try await shows
            let cards = movieCatalog.items + showCatalog.items
            movieItems = movieCatalog.items
            tvItems = showCatalog.items
            catalogByKey = Dictionary(uniqueKeysWithValues: cards.map { ($0.contentKey, $0) })
            databaseTotals = (try? await fetchDatabaseTotals())
                ?? DatabaseTotals(movies: movieCatalog.total, tvShows: showCatalog.total)
            let history = await fetchPreviouslyWatched(profileID: historyProfileID)
            guard profileGeneration == historyGeneration, activeProfile?.id == historyProfileID else { return }
            previouslyWatchedItems = history.items
            latestWatchEntry = history.latest
            resumeWatchingItem = history.resume
        } catch {
            // A periodic failure must not erase or replace the visible library.
        }
    }

    /// Converts episode history into parent-series cards while retaining
    /// movie cards and the server's most-recently-played ordering.
    private func fetchPreviouslyWatched(profileID: String?) async -> ProfileHistoryResult {
        do {
            var request = profileRequest(url: endpoint("api", "history", "titles"), profileID: profileID)
            request.timeoutInterval = requestTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: request.url!)
            let history = try JSONDecoder().decode(SnapshotFeed.self, from: data).items
            var seen = Set<String>()
            var titles: [MediaItem] = []
            var firstResumeEntry: MediaItem?
            var firstResumeTitle: MediaItem?
            let hidden = hiddenHistory(for: profileID)
            for entry in history {
                let titleKey = entry.parentContentKey ?? entry.contentKey
                guard entry.historyCompleted || entry.positionSeconds > 0 else { continue }
                guard !hidden.contains(titleKey) else { continue }
                guard seen.insert(titleKey).inserted else { continue }
                let resolvedTitle: MediaItem
                if let catalogTitle = catalogByKey[titleKey] {
                    resolvedTitle = catalogTitle
                } else if let title = try? await loadTitle(titleKey) {
                    resolvedTitle = title
                } else {
                    continue
                }
                // The journal is a short queue for continuing playback.
                // Finished movies remain in server history but leave this queue.
                // TV entries stay eligible so the hero can advance episodes.
                let completed = entry.historyCompleted
                    || (entry.durationSeconds > 0 && entry.positionSeconds >= entry.durationSeconds * 0.9)
                guard resolvedTitle.kind != "movie" || !completed else { continue }
                titles.append(resolvedTitle)
                if firstResumeEntry == nil {
                    firstResumeEntry = entry
                    firstResumeTitle = resolvedTitle
                }
                if titles.count == 12 { break }
            }
            return ProfileHistoryResult(items: titles, latest: firstResumeEntry, resume: firstResumeTitle)
        } catch {
            // History is optional and must not block the main home snapshot.
            return .empty
        }
    }

    private func refreshProfileHistory() async {
        let generation = profileGeneration
        let profileID = activeProfile?.id
        let history = await fetchPreviouslyWatched(profileID: profileID)
        guard generation == profileGeneration, activeProfile?.id == profileID else { return }
        previouslyWatchedItems = history.items
        latestWatchEntry = history.latest
        resumeWatchingItem = history.resume
    }

    private func hiddenHistoryKey(for profileID: String?) -> String {
        guard let profileID, !profileID.isEmpty else { return legacyHiddenHistoryKey }
        return "\(legacyHiddenHistoryKey).\(profileID)"
    }

    private func hiddenHistory(for profileID: String?) -> Set<String> {
        let key = hiddenHistoryKey(for: profileID)
        if let stored = UserDefaults.standard.stringArray(forKey: key) { return Set(stored) }
        guard profileID != nil, !UserDefaults.standard.bool(forKey: hiddenHistoryMigrationKey),
              let legacy = UserDefaults.standard.stringArray(forKey: legacyHiddenHistoryKey) else { return [] }
        let migrated = Set(legacy)
        UserDefaults.standard.set(Array(migrated).sorted(), forKey: key)
        UserDefaults.standard.set(true, forKey: hiddenHistoryMigrationKey)
        return migrated
    }

    private func saveHiddenHistory(_ hidden: Set<String>, profileID: String?) {
        UserDefaults.standard.set(Array(hidden).sorted(), forKey: hiddenHistoryKey(for: profileID))
    }

    func hidePreviouslyWatched(_ item: MediaItem) {
        let titleKey = item.parentContentKey ?? item.contentKey
        let profileID = activeProfile?.id
        var hidden = hiddenHistory(for: profileID)
        hidden.insert(titleKey)
        saveHiddenHistory(hidden, profileID: profileID)
        previouslyWatchedItems.removeAll { ($0.parentContentKey ?? $0.contentKey) == titleKey }
        Task { await refreshProfileHistory() }
    }

    func loadRecommendationSnapshot(_ feed: String) async {
        activeRecommendationFeed = feed
        feedLoading = true
        feedMessage = nil
        defer { feedLoading = false }
        do {
            let fetched = ordered(try await fetchFeed(components: ["api", "provider", "home", feed]))
            guard !fetched.isEmpty else { throw URLError(.zeroByteResource) }
            recommendationItems = try await resolveSnapshotOrder(fetched)
        } catch {
            recommendationItems = []
            feedMessage = "DATABASE LOAD FAILED: \(error.localizedDescription)"
        }
    }

    // These are independent Home shelves. Switching or refreshing a feed must
    // not overwrite the other shelf's snapshot or ordering.
    private func loadDiscoverySnapshots() async {
        guard !discoveryLoading else { return }
        discoveryLoading = true
        defer { discoveryLoading = false }
        async let popularFeed = try? fetchFeed(components: ["api", "provider", "home", "popular"])
        async let theatersFeed = try? fetchFeed(components: ["api", "provider", "home", "theaters"])
        if let popular = await popularFeed, !popular.isEmpty,
           let resolved = try? await resolveSnapshotOrder(ordered(popular)) {
            recommendationItems = resolved
        }
        if let theaters = await theatersFeed, !theaters.isEmpty,
           let resolved = try? await resolveSnapshotOrder(ordered(theaters)) {
            theaterItems = resolved
            theaterMessage = nil
        } else {
            theaterMessage = "The theater snapshot is temporarily unavailable. Refresh Home to try again."
        }
    }

    func refreshHomeSnapshot(_ feed: String) async {
        activeRecommendationFeed = feed
        feedLoading = true
        feedMessage = nil
        defer { feedLoading = false }
        do {
            var request = URLRequest(url: endpoint("api", "home", "refresh"))
            request.httpMethod = "POST"
            request.timeoutInterval = requestTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: request.url!)

            let fetched = ordered(try await fetchFeed(components: ["api", "provider", "home", feed]))
            guard !fetched.isEmpty else { throw URLError(.zeroByteResource) }
            recommendationItems = try await resolveSnapshotOrder(fetched)
        } catch {
            feedMessage = "SNAPSHOT REFRESH FAILED: \(error.localizedDescription)"
        }
    }

    func refreshAllHomeSnapshots() async {
        guard !feedLoading else { return }
        feedLoading = true
        feedMessage = nil
        defer { feedLoading = false }
        do {
            var request = URLRequest(url: endpoint("api", "home", "refresh"))
            request.httpMethod = "POST"
            request.timeoutInterval = requestTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: request.url!)

            let recommendationFeed = activeRecommendationFeed
            let episodeFeed = activeEpisodeFeed
            async let recommendations = fetchFeed(components: ["api", "provider", "home", recommendationFeed])
            async let episodes = fetchFeed(components: ["api", "home", "episodes", episodeFeed])
            let recommendationSnapshot = ordered(try await recommendations)
            let episodeSnapshot = ordered(try await episodes)
            if !recommendationSnapshot.isEmpty {
                recommendationItems = try await resolveSnapshotOrder(recommendationSnapshot)
            }
            if !episodeSnapshot.isEmpty {
                episodeItems = try await resolveSnapshotOrder(episodeSnapshot)
            }
            await refreshLibrary()
            await loadDiscoverySnapshots()
        } catch {
            feedMessage = "HOME REFRESH FAILED: \(error.localizedDescription)"
        }
    }

    func loadEpisodeSnapshot(_ feed: String) async {
        activeEpisodeFeed = feed
        feedLoading = true
        feedMessage = nil
        defer { feedLoading = false }
        do {
            let fetched = ordered(try await fetchFeed(components: ["api", "home", "episodes", feed]))
            guard !fetched.isEmpty else { throw URLError(.zeroByteResource) }
            episodeItems = try await resolveSnapshotOrder(fetched)
        } catch {
            episodeItems = []
            feedMessage = "DATABASE LOAD FAILED: \(error.localizedDescription)"
        }
    }

    private func fetchFeed(components: [String]) async throws -> [MediaItem] {
        var request = URLRequest(url: components.reduce(baseURL) { $0.appendingPathComponent($1) })
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(SnapshotFeed.self, from: data).items
    }

    private func fetchCatalog(kind: String) async throws -> (items: [MediaItem], total: Int) {
        let query = CatalogQuery()
        catalogQueries[kind] = query
        catalogFilters[kind] = query
        let page = try await fetchCatalogPage(kind: kind, offset: 0, query: query)
        let items = page.items.filter(\.isDisplayableDatabaseEntry)
        catalogAppliedFilters[kind] = query
        rememberGenres(items, kind: kind)
        let next = page.nextOffset ?? page.items.count
        catalogOffsets[kind] = next
        catalogTotals[kind] = page.total ?? items.count
        if page.items.isEmpty || page.total.map({ next >= $0 }) == true {
            exhaustedCatalogKinds.insert(kind)
        } else {
            exhaustedCatalogKinds.remove(kind)
        }
        return (items, max(page.total ?? items.count, items.count))
    }

    private func fetchCatalogPage(kind: String, offset: Int, query: CatalogQuery) async throws -> CatalogPage {
        var components = URLComponents(url: endpoint("api", "catalog"), resolvingAgainstBaseURL: false)!
        var queryItems = [
            URLQueryItem(name: "kind", value: kind),
            URLQueryItem(name: "limit", value: "100"),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "sort", value: query.bestRated ? "rating" : "default")
        ]
        if let minimumRating = query.minimumRating {
            queryItems.append(URLQueryItem(name: "min_rating", value: String(minimumRating)))
        }
        if let year = query.year {
            queryItems.append(URLQueryItem(name: "year", value: String(year)))
        }
        if let genre = query.genre, !genre.isEmpty {
            queryItems.append(URLQueryItem(name: "genre", value: genre))
        }
        components.queryItems = queryItems
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(CatalogPage.self, from: data)
    }

    func loadMoreCatalog(kind: String) async {
        guard !loadingMoreCatalogKinds.contains(kind), !exhaustedCatalogKinds.contains(kind) else { return }
        loadingMoreCatalogKinds.insert(kind)
        defer { loadingMoreCatalogKinds.remove(kind) }
        do {
            let query = catalogQueries[kind] ?? CatalogQuery()
            let offset = catalogOffsets[kind] ?? 0
            let page = try await fetchCatalogPage(kind: kind, offset: offset, query: query)
            guard catalogQueries[kind] == query else { return }
            let current = kind == "movie" ? movieItems : tvItems
            var seen = Set(current.map(\.contentKey))
            let additions = page.items.filter {
                seen.insert($0.contentKey).inserted && $0.isDisplayableDatabaseEntry
            }
            let merged = current + additions
            if kind == "movie" { movieItems = merged } else { tvItems = merged }
            for item in additions { catalogByKey[item.contentKey] = item }
            let next = page.nextOffset ?? (offset + page.items.count)
            catalogOffsets[kind] = next
            catalogTotals[kind] = page.total ?? merged.count
            if page.items.isEmpty || additions.isEmpty || page.total.map({ next >= $0 }) == true {
                exhaustedCatalogKinds.insert(kind)
            }
        } catch {
            feedMessage = "CATALOG LOAD FAILED: \(error.localizedDescription)"
        }
    }

    func canLoadMoreCatalog(kind: String) -> Bool {
        !exhaustedCatalogKinds.contains(kind)
    }

    func catalogTotal(kind: String) -> Int {
        catalogTotals[kind] ?? (kind == "movie" ? movieItems.count : tvItems.count)
    }

    func applyCatalogQuery(
        kind: String,
        bestRated: Bool,
        minimumRating: Double?,
        year: Int?,
        genre: String?
    ) async {
        let query = CatalogQuery(
            bestRated: bestRated,
            minimumRating: minimumRating,
            year: year,
            genre: genre
        )
        let previous = catalogAppliedFilters[kind] ?? CatalogQuery()
        catalogFilterSequence += 1
        let token = catalogFilterSequence
        catalogFilterTokens[kind] = token
        catalogQueries[kind] = query
        catalogFilters[kind] = query
        loadingMoreCatalogKinds.insert(kind)
        defer {
            // A superseded request must not clear the loading state of the
            // request that replaced it.
            if catalogFilterTokens[kind] == token {
                loadingMoreCatalogKinds.remove(kind)
            }
        }
        do {
            let page = try await fetchCatalogPage(kind: kind, offset: 0, query: query)
            guard catalogQueries[kind] == query else { return }
            catalogAppliedFilters[kind] = query
            let replacement = page.items.filter(\.isDisplayableDatabaseEntry)
            if kind == "movie" { movieItems = replacement } else { tvItems = replacement }
            for item in replacement { catalogByKey[item.contentKey] = item }
            let next = page.nextOffset ?? page.items.count
            catalogOffsets[kind] = next
            catalogTotals[kind] = page.total ?? replacement.count
            if query == CatalogQuery() {
                rememberGenres(replacement, kind: kind)
            }
            if page.items.isEmpty || page.total.map({ next >= $0 }) == true {
                exhaustedCatalogKinds.insert(kind)
            } else {
                exhaustedCatalogKinds.remove(kind)
            }
        } catch {
            guard catalogQueries[kind] == query else { return }
            catalogQueries[kind] = previous
            catalogFilters[kind] = previous
            feedMessage = "CATALOG FILTER FAILED: \(error.localizedDescription)"
        }
    }

    private func rememberGenres(_ source: [MediaItem], kind: String) {
        var counts: [String: Int] = [:]
        for item in source {
            for raw in item.genres.split(whereSeparator: { $0 == "," || $0 == "|" || $0 == "/" }) {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { counts[name, default: 0] += 1 }
            }
        }
        let top = counts.sorted { left, right in
            left.value == right.value ? left.key < right.key : left.value > right.value
        }
        .prefix(9)
        .map { $0.key }
        catalogGenres[kind] = Array(top)
    }

    func promoteImportedTitle(_ title: MediaItem) {
        catalogByKey[title.contentKey] = title
        titleByKey[title.contentKey] = title
        if title.kind == "tv" {
            tvItems.removeAll { $0.contentKey == title.contentKey }
            tvItems.insert(title, at: 0)
        } else {
            movieItems.removeAll { $0.contentKey == title.contentKey }
            movieItems.insert(title, at: 0)
        }
    }

    private func fetchDatabaseTotals() async throws -> DatabaseTotals {
        var request = URLRequest(url: endpoint("api", "database", "totals"))
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(DatabaseTotals.self, from: data)
    }

    func loadTitle(_ contentKey: String, refresh: Bool = false) async throws -> MediaItem {
        if !refresh, let cached = titleByKey[contentKey] { return cached }
        return try await loadFreshTitle(contentKey)
    }

    private func loadFreshTitle(_ contentKey: String) async throws -> MediaItem {
        var request = URLRequest(url: endpoint("api", "title", contentKey))
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        let title = try JSONDecoder().decode(MediaItem.self, from: data)
        titleByKey[contentKey] = title
        return title
    }

    func loadMovieCollection(_ contentKey: String) async throws -> MovieCollectionResponse {
        var request = URLRequest(url: endpoint("api", "title", contentKey, "collection"))
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(MovieCollectionResponse.self, from: data)
    }

    func loadTitleGroups(_ contentKey: String, sort: String) async throws -> TitleGroupsResponse {
        var components = URLComponents(url: endpoint("api", "title", contentKey, "groups"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "sort", value: sort)]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: url)
        return try JSONDecoder().decode(TitleGroupsResponse.self, from: data)
    }

    func loadCollections() async throws -> [MovieGroup] {
        var request = URLRequest(url: endpoint("api", "collections"))
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(CollectionsResponse.self, from: data).collections
    }


    func loadPlayback(_ contentKey: String) async throws -> PlaybackResponse {
        var request = URLRequest(url: endpoint("api", "playback", contentKey))
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(PlaybackResponse.self, from: data)
    }

    func searchProvider(
        _ query: String, expected: MovieGroupMember? = nil,
        progress: @escaping (String) -> Void = { _ in }
    ) async throws -> ProviderSearchResponse {
        var components = URLComponents(url: endpoint("api", "provider", "search"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "q", value: query)]
        if let expected {
            items.append(URLQueryItem(name: "title", value: expected.title))
            items.append(URLQueryItem(name: "tmdb_id", value: String(expected.tmdbID)))
            if let year = expected.year { items.append(URLQueryItem(name: "year", value: String(year))) }
        }
        components.queryItems = items
        guard let url = components.url else { throw URLError(.badURL) }
        func read(_ url: URL) async throws -> ProviderSearchResponse {
            var request = URLRequest(url: url)
            request.timeoutInterval = requestTimeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: url)
            return try JSONDecoder().decode(ProviderSearchResponse.self, from: data)
        }
        var found = try await read(url)
        while ["queued", "checking", "searching"].contains(found.status ?? "") {
            guard let id = found.jobID else { throw URLError(.cannotParseResponse) }
            progress(collectionJobMessage(found.message, cooldown: found.cooldownSeconds))
            try await Task.sleep(for: .seconds(5))
            try Task.checkCancellation()
            found = try await read(endpoint("api", "provider", "search", id))
        }
        if found.status == "failed" {
            throw NSError(domain: "OGTVProviderSearch", code: 1, userInfo: [NSLocalizedDescriptionKey: found.message ?? "Provider search failed."])
        }
        return found
    }

    func collectionJobMessage(_ message: String?, cooldown: Int?) -> String {
        if let seconds = cooldown, seconds > 0 {
            return "Queued · provider cooldown \(seconds / 60)m \(seconds % 60)s"
        }
        return message ?? "Checking title identity…"
    }

    func resolveCollectionMember(
        _ member: MovieGroupMember, candidateKey: String? = nil,
        progress: @escaping (String) -> Void
    ) async throws -> CollectionResolveResponse {
        let url = endpoint("api", "collections", "resolve")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["title": member.title, "tmdb_id": member.tmdbID]
        if let year = member.year { body["year"] = year }
        if let candidateKey { body["content_key"] = candidateKey }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: url)
        var result = try JSONDecoder().decode(CollectionResolveResponse.self, from: data)
        while ["queued", "checking", "episodes_pending"].contains(result.status) {
            guard let id = result.jobID else { throw URLError(.cannotParseResponse) }
            progress(collectionJobMessage(result.message, cooldown: result.cooldownSeconds))
            try await Task.sleep(for: .seconds(5))
            let pollURL = endpoint("api", "collections", "resolve", id)
            var poll = URLRequest(url: pollURL)
            poll.timeoutInterval = requestTimeout
            poll.cachePolicy = .reloadIgnoringLocalCacheData
            let (payload, res) = try await perform(poll)
            try validate(res, data: payload, url: pollURL)
            result = try JSONDecoder().decode(CollectionResolveResponse.self, from: payload)
        }
        return result
    }

    func searchDatabase(_ query: String) async throws -> DatabaseSearchResponse {
        var components = URLComponents(url: endpoint("api", "search"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: url)
        // /api/search is the authoritative database-only endpoint. Its title
        // rows do not always repeat catalog readiness fields.
        return try JSONDecoder().decode(DatabaseSearchResponse.self, from: data)
    }

    func importProviderTitle(
        _ contentKey: String,
        expectedTitle: String? = nil,
        expectedYear: Int? = nil,
        expectedTmdbID: Int? = nil,
        progress: @escaping (_ percent: Double, _ status: String, _ message: String?) -> Void = { _, _, _ in }
    ) async throws -> MediaItem {
        let importURL = endpoint("api", "provider", "import")
        var request = URLRequest(url: importURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var importBody: [String: Any] = ["content_key": contentKey]
        if let expectedTitle { importBody["expected_title"] = expectedTitle }
        if let expectedYear { importBody["expected_year"] = expectedYear }
        if let expectedTmdbID { importBody["expected_tmdb_id"] = expectedTmdbID }
        request.httpBody = try JSONSerialization.data(withJSONObject: importBody)
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: importURL)
        let started = try JSONDecoder().decode(ProviderImportResponse.self, from: data)
        let startedStatus = normalizedImportStatus(started.status ?? "")
        if ["ready", "complete", "completed", "success"].contains(startedStatus) {
            progress(90, "finalizing", "Finalizing title…")
            return try await awaitCompletedTitle(started.contentKey ?? contentKey, expectedTitle: expectedTitle)
        }
        guard let jobID = started.jobID else {
            throw NSError(domain: "OGTVProviderImport", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Import response was neither ready nor assigned a job id."
            ])
        }

        progress(5, started.status ?? "importing", started.status)
        for _ in 0..<1440 {
            try Task.checkCancellation()
            let jobURL = endpoint("api", "provider", "import", jobID)
            var jobRequest = URLRequest(url: jobURL)
            jobRequest.timeoutInterval = requestTimeout
            jobRequest.cachePolicy = .reloadIgnoringLocalCacheData
            let (jobData, jobResponse) = try await perform(jobRequest)
            try validate(jobResponse, data: jobData, url: jobURL)
            let job = try JSONDecoder().decode(ProviderImportJob.self, from: jobData)
            let normalizedStatus = normalizedImportStatus(job.status)
            let phasePercent: Double? = switch normalizedStatus {
            case "queued": 5
            case "scraping", "scrapingprovider", "providerpass", "provider", "importing": 20
            case "enriching", "enrichingtmdb", "tmdb", "metadata": 70
            case "ready", "complete", "completed", "success": 100
            default: nil
            }
            let rawPercent = job.progressPercent ?? phasePercent ?? 5
            let normalizedPercent = rawPercent > 0 && rawPercent < 1 ? rawPercent * 100 : rawPercent
            let reportedPercent = min(max(normalizedPercent, 0), 100)
            let displayedPercent = ["ready", "complete", "completed", "success"].contains(normalizedStatus)
                ? min(reportedPercent, 90)
                : min(reportedPercent, 89)
            progress(displayedPercent, job.status, job.message)
            switch normalizedStatus {
            case "ready", "complete", "completed", "success":
                progress(92, "finalizing", "Finalizing title…")
                let key = job.contentKey ?? contentKey
                return try await awaitCompletedTitle(key, expectedTitle: expectedTitle, progress: progress)
            case "failed", "error", "cancelled", "canceled":
                throw NSError(domain: "OGTVProviderImport", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: job.error ?? job.message ?? "Provider import failed."
                ])
            default:
                try await Task.sleep(for: .seconds(5))
            }
        }
        throw NSError(domain: "OGTVProviderImport", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Provider import timed out before the title became ready."
        ])
    }

    /// Collection-card import flow. The provider result key is posted, the
    /// returned job is polled to a terminal state, and callers then refresh
    /// `/api/collections` as the source of truth.
    func importCollectionCard(
        providerContentKey: String,
        progress: @escaping (_ percent: Double, _ status: String, _ message: String?) -> Void
    ) async throws {
        let importURL = endpoint("api", "provider", "import")
        var request = URLRequest(url: importURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["content_key": providerContentKey])
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: importURL)
        let started = try JSONDecoder().decode(ProviderImportResponse.self, from: data)
        let initialStatus = normalizedImportStatus(started.status ?? "")
        if ["ready", "complete", "completed", "success"].contains(initialStatus) {
            progress(100, started.status ?? "ready", "Ready")
            return
        }
        guard let jobID = started.jobID else {
            throw NSError(domain: "OGTVProviderImport", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Provider import did not return a job id."
            ])
        }
        for _ in 0..<60 {
            let jobURL = endpoint("api", "provider", "import", jobID)
            var jobRequest = URLRequest(url: jobURL)
            jobRequest.timeoutInterval = requestTimeout
            jobRequest.cachePolicy = .reloadIgnoringLocalCacheData
            let (jobData, jobResponse) = try await perform(jobRequest)
            try validate(jobResponse, data: jobData, url: jobURL)
            let job = try JSONDecoder().decode(ProviderImportJob.self, from: jobData)
            let state = normalizedImportStatus(job.status)
            let percent = job.progressPercent ?? (state == "ready" ? 100 : 10)
            progress(percent > 0 && percent < 1 ? percent * 100 : percent, job.status, job.message)
            if ["ready", "complete", "completed", "success"].contains(state) { return }
            if ["failed", "error", "cancelled", "canceled"].contains(state) {
                throw NSError(domain: "OGTVProviderImport", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: job.error ?? job.message ?? "Provider import failed."
                ])
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw NSError(domain: "OGTVProviderImport", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Provider import timed out."
        ])
    }

    private func normalizedImportStatus(_ status: String) -> String {
        status.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    private func awaitCompletedTitle(
        _ key: String,
        expectedTitle: String? = nil,
        progress: @escaping (_ percent: Double, _ status: String, _ message: String?) -> Void = { _, _, _ in }
    ) async throws -> MediaItem {
        titleByKey[key] = nil
        for _ in 0..<30 {
            do {
                let title = try await loadFreshTitle(key)
                if title.playable,
                   !title.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   title.title.caseInsensitiveCompare("Untitled") != .orderedSame,
                   !title.poster.isEmpty || !title.backdrop.isEmpty {
                    progress(100, "ready", "Ready")
                    return title
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Provider keys often change to a database key during import.
                // Resolve the completed row by its exact title instead of
                // waiting only on the stale provider key.
            }
            if let expectedTitle,
               let search = try? await searchDatabase(expectedTitle),
               let match = search.results.first(where: {
                   $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                       .trimmingCharacters(in: .whitespacesAndNewlines)
                   == expectedTitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                       .trimmingCharacters(in: .whitespacesAndNewlines)
               }),
               let completed = try? await loadFreshTitle(match.contentKey),
               completed.playable,
               (!completed.poster.isEmpty || !completed.backdrop.isEmpty) {
                progress(100, "ready", "Ready")
                return completed
            }
            progress(95, "finalizing", "Locating completed database title…")
            try await Task.sleep(for: .seconds(1))
        }
        throw NSError(domain: "OGTVProviderImport", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "The import finished, but the completed title did not become available."
        ])
    }

    func loadWatchProgress(_ contentKey: String) async throws -> WatchProgress? {
        let profileID = activeProfile?.id
        var request = profileRequest(url: endpoint("api", "watch-progress", contentKey), profileID: profileID)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        if let http = response as? HTTPURLResponse, http.statusCode == 404 { return nil }
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode(WatchProgress.self, from: data)
    }

    func loadWatchHistory(for parentContentKey: String) async throws -> [WatchHistoryEntry] {
        let profileID = activeProfile?.id
        var request = profileRequest(url: endpoint("api", "history"), profileID: profileID)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        return try JSONDecoder().decode([WatchHistoryEntry].self, from: data)
            .filter { $0.seriesParentKey == parentContentKey }
    }

    func saveWatchProgress(_ contentKey: String, position: Double, duration: Double, profileID: String?) async {
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        let key = WatchSaveKey(profileID: profileID, contentKey: contentKey)
        pendingWatchProgress[key] = WatchProgress(
            positionSeconds: max(0, position),
            durationSeconds: max(0, duration)
        )

        // Only one writer may update a title at once. Periodic checkpoints can
        // otherwise finish out of order and let an older position overwrite the
        // final checkpoint made when the player closes.
        guard watchSaveInFlight.insert(key).inserted else { return }
        defer { watchSaveInFlight.remove(key) }

        var saved = false
        while let progress = pendingWatchProgress.removeValue(forKey: key) {
            do {
                try await postWatchProgress(contentKey, progress: progress, profileID: profileID)
                saved = true
                feedMessage = nil
            } catch {
                // Keep the newest unsaved checkpoint. The next periodic, pause,
                // close, or background save will retry it automatically.
                if pendingWatchProgress[key] == nil {
                    pendingWatchProgress[key] = progress
                }
                feedMessage = "WATCH HISTORY SAVE FAILED: \(error.localizedDescription)"
                break
            }
        }

        guard saved else { return }
        restoreHistoryVisibility(for: contentKey, profileID: profileID)
        if activeProfile?.id == profileID {
            await refreshProfileHistory()
        }
    }

    private func postWatchProgress(_ contentKey: String, progress: WatchProgress, profileID: String?) async throws {
        var request = profileRequest(url: endpoint("api", "watch-progress", contentKey), profileID: profileID)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(progress)
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
    }

    private func restoreHistoryVisibility(for contentKey: String, profileID: String?) {
        let parts = contentKey.split(separator: ":", omittingEmptySubsequences: false)
        let parentKey: String
        if parts.count >= 2, parts.first == "tv" {
            parentKey = parts.prefix(2).joined(separator: ":")
        } else {
            parentKey = contentKey
        }
        var hidden = hiddenHistory(for: profileID)
        if hidden.remove(parentKey) != nil {
            saveHiddenHistory(hidden, profileID: profileID)
        }
    }

    func setWatched(_ contentKey: String, watched: Bool) async throws {
        let profileID = activeProfile?.id
        var request = profileRequest(url: endpoint("api", "watch-progress", contentKey), profileID: profileID)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            WatchProgress(
                positionSeconds: watched ? 1 : 0,
                durationSeconds: 1
            )
        )
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: request.url!)
        if activeProfile?.id == profileID {
            await refreshProfileHistory()
        }
    }

    func submitTitleReport(_ contentKey: String) async throws -> ViewerReportProgress {
        let url = endpoint("api", "reports")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["scope_key": contentKey, "issue": "wrong_title"])
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: url)
        return try JSONDecoder().decode(ViewerReportProgress.self, from: data)
    }

    func loadReportProgress(_ id: Int) async throws -> ViewerReportProgress {
        let url = endpoint("api", "reports", String(id))
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await perform(request)
        try validate(response, data: data, url: url)
        return try JSONDecoder().decode(ViewerReportProgress.self, from: data)
    }

    @discardableResult
    func reportMaintenanceIssue(_ contentKey: String, issue: String) async -> (ok: Bool, message: String) {
        guard ["playback", "subtitle", "artwork", "metadata", "wrong_title"].contains(issue) else {
            return (false, "This issue type is not supported.")
        }
        do {
            var request = URLRequest(url: endpoint("api", "maintenance", "report"))
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "scope_key": contentKey,
                "issue": issue
            ])
            let (data, response) = try await perform(request)
            try validate(response, data: data, url: request.url!)
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let serverMessage = ((payload?["message"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = serverMessage.isEmpty
                ? "\(issue.uppercased()) REPORT SENT TO CATALOG MAINTAINER"
                : serverMessage
            feedMessage = message
            return (true, message)
        } catch {
            let message = "COULD NOT REPORT \(issue.uppercased()): \(error.localizedDescription)"
            feedMessage = message
            return (false, message)
        }
    }

    func reportTitleError(_ error: Error) {
        feedMessage = "TITLE LOAD FAILED: \(error.localizedDescription)"
    }

    private func hydrateHome(_ snapshot: HomeResponse) async throws -> HomeResponse {
        var hydratedSections = snapshot.sections
        for name in ["recommendation", "episode", "tv", "movie"] {
            guard let source = snapshot.sections[name] else { continue }
            let visible = Array(ordered(source).prefix(24))
            let hydratedVisible = try await resolveSnapshotOrder(visible)
            hydratedSections[name] = hydratedVisible + source.dropFirst(visible.count)
        }
        return HomeResponse(lastRefreshAt: snapshot.lastRefreshAt, sections: hydratedSections)
    }

    private func resolveSnapshotOrder(_ orderedSnapshot: [MediaItem]) async throws -> [MediaItem] {
        var resolved: [MediaItem] = []
        var missingKeys: [String] = []
        for snapshotItem in orderedSnapshot {
            // Episode keys must be resolved before title matching: the title
            // fallback otherwise replaces separate episodes with the same show.
            if snapshotItem.season > 0, snapshotItem.episode > 0,
               snapshotItem.kind == "tv", snapshotItem.parentContentKey != nil {
                // The current server sends the parent's key with separate season
                // and episode fields. Keep those fields and the feed artwork.
                resolved.append(snapshotItem)
            } else if snapshotItem.contentKey.contains(":s") {
                do {
                    resolved.append(try await resolveEpisode(snapshotItem))
                } catch {
                    // Retain a complete episode supplied by the snapshot even
                    // while the parent details are temporarily unavailable.
                    if snapshotItem.season > 0, snapshotItem.episode > 0,
                       snapshotItem.parentContentKey != nil {
                        resolved.append(snapshotItem)
                    } else {
                        missingKeys.append(snapshotItem.contentKey)
                    }
                }
            } else if let databaseItem = catalogItem(matching: snapshotItem) {
                resolved.append(databaseItem)
            } else {
                // Provider snapshots can contain valid title keys that have
                // not appeared in the paged catalog yet. Resolve those keys
                // through the authoritative title endpoint without changing
                // the snapshot sequence.
                do {
                    resolved.append(try await loadTitle(snapshotItem.contentKey))
                } catch {
                    missingKeys.append(snapshotItem.contentKey)
                }
            }
        }
        guard !resolved.isEmpty || orderedSnapshot.isEmpty else {
            throw NSError(
                domain: "OGTVDatabase",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "The snapshot keys could not be resolved against the current catalog."]
            )
        }
        if !missingKeys.isEmpty {
            feedMessage = "Skipped \(missingKeys.count) snapshot entries whose keys could not be resolved."
        }
        return resolved
    }

    private func catalogItem(matching snapshotItem: MediaItem) -> MediaItem? {
        if let exact = catalogByKey[snapshotItem.contentKey] { return exact }
        let normalizedSnapshotKey = normalizedTitleKey(snapshotItem.contentKey)
        if let keyMatch = catalogByKey.values.first(where: {
            normalizedTitleKey($0.contentKey) == normalizedSnapshotKey
        }) {
            return keyMatch
        }
        let normalizedTitle = snapshotItem.title.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return catalogByKey.values.first {
            $0.kind == snapshotItem.kind
                && $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .trimmingCharacters(in: .whitespacesAndNewlines) == normalizedTitle
                && (snapshotItem.year == nil || $0.year == snapshotItem.year)
        }
    }

    private func normalizedTitleKey(_ key: String) -> String {
        let parts = key.lowercased().split(separator: ":").map(String.init)
        if parts.count == 3, parts[0] == "tmdb", ["movie", "tv"].contains(parts[1]) {
            return "\(parts[1]):\(parts[2])"
        }
        return key.lowercased()
    }

    private func resolveEpisode(_ snapshotItem: MediaItem) async throws -> MediaItem {
        let parts = snapshotItem.contentKey.split(separator: ":").map(String.init)
        guard parts.count >= 4,
              parts[0] == "tv",
              let season = Int(parts[2].dropFirst()),
              let episode = Int(parts[3].dropFirst()) else {
            throw NSError(
                domain: "OGTVDatabase",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Invalid episode key \(snapshotItem.contentKey)"]
            )
        }
        let parentKey = "tv:\(parts[1])"
        let parent = try await loadTitle(parentKey)
        guard let record = parent.metadata.episodes.first(where: {
            $0.season == season && $0.episode == episode
        }) else {
            throw NSError(
                domain: "OGTVDatabase",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Database episode missing for \(snapshotItem.contentKey)"]
            )
        }
        return MediaItem(episode: record, parent: parent, contentKey: snapshotItem.contentKey, position: snapshotItem.position)
    }

    private func ordered(_ items: [MediaItem]) -> [MediaItem] {
        items.enumerated().sorted {
            ($0.element.position, $0.offset) < ($1.element.position, $1.offset)
        }.map(\.element)
    }

    private func perform(_ originalRequest: URLRequest) async throws -> (Data, URLResponse) {
        var request = originalRequest
        request.timeoutInterval = min(max(request.timeoutInterval, 10), requestTimeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            return try await URLSession.shared.data(for: request)
        } catch {
            guard isRecoverableConnectionError(error) else { throw error }
            try Task.checkCancellation()
            await probeHealth()
            try Task.checkCancellation()

            // The Windows service may have restarted underneath a pooled TCP
            // connection. Retry exactly once without any pooled session state.
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = requestTimeout
            configuration.timeoutIntervalForResource = requestTimeout
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.urlCache = nil
            let retrySession = URLSession(configuration: configuration)
            defer { retrySession.finishTasksAndInvalidate() }
            return try await retrySession.data(for: request)
        }
    }

    private func probeHealth() async {
        var healthRequest = URLRequest(url: endpoint("api", "health"))
        healthRequest.timeoutInterval = 10
        healthRequest.cachePolicy = .reloadIgnoringLocalCacheData
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        _ = try? await session.data(for: healthRequest)
    }

    private func isRecoverableConnectionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, recoverableConnectionCodes.contains(nsError.code) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSURLErrorDomain,
           recoverableConnectionCodes.contains(underlying.code) { return true }
        return false
    }

    private func validate(_ response: URLResponse, data: Data, url: URL) throws {
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "OGTVAPI", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "No HTTP response from \(url.absoluteString)"
            ])
        }
        guard 200..<300 ~= http.statusCode else {
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let apiMessage = (payload?["message"] as? String)
                ?? (payload?["error"] as? String)
                ?? String(data: data, encoding: .utf8)
            let detail = apiMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "OGTVAPI", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: detail?.isEmpty == false
                    ? detail!
                    : "HTTP \(http.statusCode) from \(url.absoluteString)"
            ])
        }
    }
}
