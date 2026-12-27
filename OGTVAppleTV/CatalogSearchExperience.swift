import SwiftUI
import UIKit

struct CatalogExperience: View {
    @EnvironmentObject private var api: APIClient
    let kind: String
    let open: (MediaItem) -> Void
    var navigationFocus: FocusState<LibraryNavigationFocus?>.Binding
    @Binding var lastFocusedCard: String?
    let returnRequest: Int

    @State private var bestRated = false
    @State private var minimumRating: Double?
    @State private var genre: String?
    @State private var resetRequest = 0
    @State private var filterToken = 0

    private var items: [MediaItem] {
        kind == "movie" ? api.movieItems : api.tvItems
    }

    private var isLoading: Bool {
        api.loadingMoreCatalogKinds.contains(kind)
    }

    private var hasActiveFilter: Bool {
        bestRated || minimumRating != nil || genre != nil
    }

    private var genreChoices: [String] {
        api.catalogGenres[kind] ?? []
    }

    private var statusLine: String {
        if isLoading { return "Refreshing the shelf…" }
        if hasActiveFilter {
            let noun = kind == "movie" ? "films" : "series"
            return "Showing \(items.count) \(noun) that match your filters."
        }
        return "Hold Select on a poster for quick filters, or choose a shelf above."
    }

    private var noun: String { kind == "movie" ? "film" : "series" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .bottom) {
                        SectionHeading(
                            eyebrow: "LIBRARY",
                            title: kind == "movie" ? "Movies" : "Series",
                            trailing: "\(items.count) OF \(api.catalogTotal(kind: kind))"
                        )
                        Spacer()
                    }
                    .id("catalog-top")

                    filterBar
                    Text(statusLine)
                        .font(.system(size: 18))
                        .foregroundStyle(OGTVTheme.textSecondary)

                    if items.isEmpty {
                        if isLoading {
                            loadingState
                        } else {
                            emptyState
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 264), spacing: 20)], spacing: 34) {
                            ForEach(items) { item in
                                HomeCard(item: item, open: { open(item) })
                                    .id(item.contentKey)
                                    .focused(navigationFocus, equals: .card(item.contentKey))
                                    .onAppear {
                                        // Prefetch roughly two rows before the end while
                                        // retaining stable card identities and remote focus.
                                        if items.suffix(18).contains(where: { $0.contentKey == item.contentKey }) {
                                            Task { await api.loadMoreCatalog(kind: kind) }
                                        }
                                    }
                            }
                        }
                        if isLoading {
                            HStack(spacing: 12) {
                                ProgressView().tint(OGTVTheme.accent)
                                Text("Loading more \(noun)…")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(OGTVTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                        }
                    }
                    Spacer(minLength: 140)
                }
                .padding(.horizontal, 72)
                .padding(.top, 54)
            }
            .onChange(of: navigationFocus.wrappedValue) { _, target in
                if case .card(let key) = target { lastFocusedCard = key }
            }
            .onChange(of: returnRequest) { _, _ in
                guard let key = lastFocusedCard.flatMap({ saved in
                    items.contains(where: { $0.contentKey == saved }) ? saved : nil
                }) ?? items.first?.contentKey else { return }
                // No anchor: only scroll if needed to make the saved card visible.
                proxy.scrollTo(key)
                Task { @MainActor in
                    await Task.yield()
                    navigationFocus.wrappedValue = .card(key)
                }
            }
            .onChange(of: resetRequest) { _, _ in
                let firstKey = items.first?.contentKey
                proxy.scrollTo("catalog-top", anchor: .top)
                lastFocusedCard = firstKey
                guard let firstKey else { return }
                Task { @MainActor in
                    await Task.yield()
                    navigationFocus.wrappedValue = .card(firstKey)
                }
            }
            .contextMenu {
                Button("Default order") {
                    bestRated = false
                    minimumRating = nil
                    applyCurrentFilters()
                }
                Button("Best rated") {
                    bestRated = true
                    minimumRating = nil
                    applyCurrentFilters()
                }
                Button("Only highly rated: 7 and up") {
                    bestRated = true
                    minimumRating = 7
                    applyCurrentFilters()
                }
                Button("Reset filters") {
                    clearFilters()
                }
            }
        }
        .task(id: kind) {
            let filter = api.catalogFilter(kind: kind)
            bestRated = filter.bestRated
            minimumRating = filter.minimumRating
            genre = filter.genre
        }
        .onChange(of: api.catalogFilter(kind: kind)) { _, filter in
            if bestRated != filter.bestRated { bestRated = filter.bestRated }
            if minimumRating != filter.minimumRating { minimumRating = filter.minimumRating }
            if genre != filter.genre { genre = filter.genre }
        }
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 11) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    filterChip("Default", selected: !bestRated && minimumRating == nil) {
                        bestRated = false
                        minimumRating = nil
                        applyCurrentFilters()
                    }
                    filterChip("Top rated", selected: bestRated && minimumRating == nil) {
                        bestRated = true
                        minimumRating = nil
                        applyCurrentFilters()
                    }
                    filterChip("7+ rating", selected: minimumRating == 7) {
                        bestRated = true
                        minimumRating = 7
                        applyCurrentFilters()
                    }
                    filterChip("8+ rating", selected: minimumRating == 8) {
                        bestRated = true
                        minimumRating = 8
                        applyCurrentFilters()
                    }
                }
                .padding(.vertical, 16)
            }
            .contentMargins(.horizontal, 28, for: .scrollContent)
            .padding(.horizontal, -28)
            if !genreChoices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        filterChip("All genres", selected: genre == nil) {
                            guard genre != nil else { return }
                            genre = nil
                            applyCurrentFilters()
                        }
                        ForEach(genreChoices, id: \.self) { name in
                            filterChip(name, selected: genre == name) {
                                genre = genre == name ? nil : name
                                applyCurrentFilters()
                            }
                        }
                    }
                    .padding(.vertical, 16)
                }
                .contentMargins(.horizontal, 28, for: .scrollContent)
                .padding(.horizontal, -28)
            }
        }
    }

    private var loadingState: some View {
        VStack(spacing: 20) {
            CinemaOrb(size: 82)
            Text("Sorting your \(kind == "movie" ? "films" : "series")")
                .font(.system(size: 30, weight: .semibold, design: .serif))
            Text("The catalog server is preparing the shelf.")
                .font(.system(size: 18))
                .foregroundStyle(OGTVTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
        .ogtvGlass(cornerRadius: 28)
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            CinemaOrb(size: 78)
            Text(hasActiveFilter ? "No titles match those filters" : "Nothing here yet")
                .font(.system(size: 32, weight: .semibold, design: .serif))
            Text(hasActiveFilter
                 ? "Try a wider rating or choose another genre."
                 : "New titles will appear here as your library grows.")
                .font(.system(size: 19))
                .foregroundStyle(OGTVTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 620)
            if hasActiveFilter {
                Button("Clear filters") { clearFilters() }
                    .buttonStyle(OGTVFocusStyle(prominent: true))
                    .focusEffectDisabled()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
        .ogtvGlass(cornerRadius: 28)
    }

    private func filterChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(CinemaChipStyle(selected: selected))
            .focusEffectDisabled()
    }

    private func applyCurrentFilters() {
        filterToken += 1
        let token = filterToken
        let queryBestRated = bestRated || minimumRating != nil
        let selectedRating = minimumRating
        let selectedGenre = genre
        Task {
            await api.applyCatalogQuery(
                kind: kind,
                bestRated: queryBestRated,
                minimumRating: selectedRating,
                year: nil,
                genre: selectedGenre
            )
            guard token == filterToken else { return }
            resetRequest += 1
        }
    }

    private func clearFilters() {
        bestRated = false
        minimumRating = nil
        genre = nil
        applyCurrentFilters()
    }
}


// MARK: - Search

struct SearchExperience: View {
    @EnvironmentObject private var api: APIClient
    let open: (MediaItem) -> Void
    @ObservedObject var queryModel: SearchQueryModel
    private var query: String { queryModel.text }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var results: [MediaItem] = []
    @State private var searching = false
    @State private var providerResults: [MediaItem] = []
    @State private var importing: String?
    @State private var importPercent = 0.0
    @State private var message: String?
    @State private var providerToken = 0
    @State private var providerSearchTask: Task<Void, Never>?
    @State private var providerStatus: String?
    @State private var importTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    SectionHeading(
                        eyebrow: "FIND SOMETHING",
                        title: "Search OGTV",
                        trailing: !trimmedQuery.isEmpty && !results.isEmpty ? "\(results.count) MATCHES" : nil,
                        titleSize: 46
                    )

                    if trimmedQuery.isEmpty {
                        landing
                    } else {
                        resultsBody
                    }
                    Spacer(minLength: 180)
                }
                .padding(.horizontal, 80)
                .padding(.top, 42)
                .padding(.bottom, 56)
            }
        }
        .task(id: query) {
            providerToken += 1
            providerSearchTask?.cancel()
            providerStatus = nil
            providerResults = []
            do {
                try await Task.sleep(for: .milliseconds(300))
            } catch {
                return
            }
            await performSearch()
        }
        .onDisappear {
            importTask?.cancel()
            providerSearchTask?.cancel()
        }
        .overlay {
            if let importing {
                VStack(spacing: 20) {
                    CinemaOrb(size: 84)
                    Text("Adding \(importing)")
                        .font(.system(size: 34, weight: .semibold, design: .serif))
                        .multilineTextAlignment(.center)
                    CinemaProgressBar(value: importPercent / 100, height: 8, tint: OGTVTheme.accent)
                        .frame(width: 540)
                    Text(importPercent > 0 ? "\(Int(importPercent))% · building your title" : "Finding the provider match")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(OGTVTheme.textSecondary)
                }
                .padding(46)
                .ogtvGlass(cornerRadius: 32)
            }
        }
    }

    private var landing: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 28) {
                CinemaOrb(size: 94)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Search your library")
                        .font(.system(size: 38, weight: .semibold, design: .serif))
                    Text("Type a film or series title above. Pick a suggestion below to jump straight in.")
                        .font(.system(size: 22))
                        .foregroundStyle(OGTVTheme.textSecondary)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ogtvGlass(cornerRadius: 30)

            if !queryModel.recents.isEmpty {
                suggestionRow(title: "RECENT SEARCHES", values: queryModel.recents)
            }
            let suggestions = Array(api.recommendationItems.prefix(8))
            if !suggestions.isEmpty {
                suggestionRow(title: "POPULAR RIGHT NOW", values: suggestions.map(\.title))
            }
        }
    }

    private func suggestionRow(title: String, values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .black))
                .tracking(2.4)
                .foregroundStyle(OGTVTheme.accent)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(values, id: \.self) { value in
                        Button { queryModel.choose(value) } label: {
                            Text(value)
                                .font(.system(size: 20, weight: .bold))
                                .lineLimit(1)
                        }
                        .buttonStyle(CinemaChipStyle())
                        .focusEffectDisabled()
                    }
                }
                .padding(.vertical, 16)
            }
            .contentMargins(.horizontal, 28, for: .scrollContent)
            .padding(.horizontal, -28)
        }
    }

    @ViewBuilder
    private var resultsBody: some View {
        if searching {
            HStack(spacing: 14) {
                ProgressView().tint(OGTVTheme.accent)
                Text(providerStatus ?? "Searching your library…")
                    .font(.system(size: 21))
                    .foregroundStyle(OGTVTheme.textSecondary)
            }
        }
        if let message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(OGTVTheme.warning)
        }
        if !results.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 274), spacing: 20)], spacing: 38) {
                ForEach(results) { item in
                    HomeCard(item: item, open: { openResult(item) }, posterWidth: 250)
                }
            }
        } else if !searching, message == nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("No titles in your library match “\(trimmedQuery)”.")
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                Text("Search beyond your library to discover and add a new story.")
                    .font(.system(size: 21))
                    .foregroundStyle(OGTVTheme.textSecondary)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ogtvGlass(cornerRadius: 28)
        }

        Button {
            searchProvider()
        } label: {
            Label(
                providerResults.isEmpty ? "Search beyond your library" : "Search again beyond your library",
                systemImage: "sparkles"
            )
            .font(.system(size: 21, weight: .bold))
        }
        .buttonStyle(OGTVFocusStyle(prominent: results.isEmpty))
        .focusEffectDisabled()
        .disabled(searching)

        if !providerResults.isEmpty {
            SectionHeading(
                eyebrow: "DISCOVER MORE",
                title: "Add a new story",
                trailing: "\(providerResults.count) RESULTS",
                titleSize: 42
            )
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 274), spacing: 20)], spacing: 38) {
                ForEach(providerResults) { item in
                    HomeCard(item: item, open: { importTitle(item) }, posterWidth: 250)
                }
            }
        }
    }

    private func openResult(_ item: MediaItem) {
        queryModel.remember(trimmedQuery)
        open(item)
    }

    private func performSearch() async {
        let requested = trimmedQuery
        guard !requested.isEmpty else {
            results = []
            providerResults = []
            searching = false
            message = nil
            return
        }
        searching = true
        message = nil
        defer { if query.trimmingCharacters(in: .whitespacesAndNewlines) == requested { searching = false } }
        do {
            let response = try await api.searchDatabase(requested)
            try Task.checkCancellation()
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == requested else { return }
            results = response.results
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private func searchProvider() {
        let requested = trimmedQuery
        guard !requested.isEmpty else { return }
        searchProvider(requested)
    }

    private func searchProvider(_ requested: String) {
        providerToken += 1
        let token = providerToken
        searching = true
        message = nil
        queryModel.remember(requested)
        providerSearchTask?.cancel()
        providerStatus = "Searching beyond your library…"
        providerSearchTask = Task {
            defer { if token == providerToken { searching = false; providerStatus = nil } }
            do {
                let response = try await api.searchProvider(requested) { update in
                    guard token == providerToken else { return }
                    providerStatus = update
                }
                let found = response.results
                guard token == providerToken, trimmedQuery == requested else { return }
                providerResults = found
                if found.isEmpty {
                    self.message = "The provider did not return a match for “\(requested)”."
                }
            } catch {
                guard token == providerToken, trimmedQuery == requested else { return }
                self.message = error.localizedDescription
            }
        }
    }

    private func importTitle(_ item: MediaItem) {
        guard importing == nil else { return }
        importing = item.title
        importPercent = 0
        message = nil
        queryModel.remember(trimmedQuery)
        importTask?.cancel()
        importTask = Task {
            defer { importing = nil }
            do {
                let title = try await api.importProviderTitle(item.contentKey, expectedTitle: item.title) { percent, _, _ in
                    importPercent = percent
                }
                try Task.checkCancellation()
                api.promoteImportedTitle(title)
                open(title)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}

final class SearchQueryModel: ObservableObject {
    @Published var text = ""
    @Published private(set) var recents: [String]
    private let recentsKey: String
    var setSearchText: ((String) -> Void)?
    private static let migrationKey = "ogtv.search.recents.migrated.v2"

    init(profileID: String? = nil) {
        let key = Self.recentsKey(profileID: profileID)
        recentsKey = key
        let defaults = UserDefaults.standard
        if let stored = defaults.stringArray(forKey: key) {
            recents = Array(stored.prefix(8))
        } else if profileID != nil, !defaults.bool(forKey: Self.migrationKey),
                  let legacy = defaults.stringArray(forKey: "ogtv.search.recents.v1") {
            recents = Array(legacy.prefix(8))
            defaults.set(recents, forKey: key)
            defaults.set(true, forKey: Self.migrationKey)
        } else {
            recents = []
        }
    }

    private static func recentsKey(profileID: String?) -> String {
        guard let profileID, !profileID.isEmpty else { return "ogtv.search.recents.v1" }
        return "ogtv.search.recents.v2.\(profileID)"
    }

    func choose(_ value: String) {
        setSearchText?(value)
        text = value
        remember(value)
    }

    func remember(_ term: String) {
        let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 2 else { return }
        var updated = recents.filter { $0.caseInsensitiveCompare(value) != .orderedSame }
        updated.insert(value, at: 0)
        recents = Array(updated.prefix(8))
        UserDefaults.standard.set(recents, forKey: recentsKey)
    }
}

// The native tvOS search container owns the typing interface; there is no
// intermediary SwiftUI text-field screen or delayed synthetic Select press.
struct NativeSearchExperience: UIViewControllerRepresentable {
    @EnvironmentObject private var api: APIClient
    let profileID: String?
    var initialQuery = ""
    let open: (MediaItem) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(profileID: profileID) }

    func makeUIViewController(context: Context) -> NativeSearchContainer {
        let results = SearchResultsHostingController(
            rootView: AnyView(
                SearchExperience(open: open, queryModel: context.coordinator.query)
                    .environmentObject(api)
            )
        )
        let search = UISearchController(searchResultsController: results)
        results.searchController = search
        search.searchResultsUpdater = context.coordinator
        search.searchBar.placeholder = "Search OGTV"
        search.searchBar.autocorrectionType = .no
        context.coordinator.query.setSearchText = { [weak search] value in
            search?.searchBar.text = value
        }
        if !initialQuery.isEmpty {
            search.searchBar.text = initialQuery
            context.coordinator.query.text = initialQuery
        }
        let container = NativeSearchContainer(searchController: search)
        container.definesPresentationContext = true
        return container
    }

    func updateUIViewController(_ controller: NativeSearchContainer, context: Context) { }

    static func dismantleUIViewController(_ controller: NativeSearchContainer, coordinator: Coordinator) {
        controller.searchController.isActive = false
        coordinator.query.setSearchText = nil
    }

    final class Coordinator: NSObject, UISearchResultsUpdating {
        let query: SearchQueryModel

        init(profileID: String?) {
            query = SearchQueryModel(profileID: profileID)
        }

        func updateSearchResults(for searchController: UISearchController) {
            query.text = searchController.searchBar.text ?? ""
        }
    }
}

final class SearchResultsHostingController: UIHostingController<AnyView> {
    weak var searchController: UISearchController?
    private weak var observedScrollView: UIScrollView?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let observedScrollView, observedScrollView.isDescendant(of: view) { return }
        guard let scrollView = mainScrollView(in: view) else { return }
        observedScrollView = scrollView
        searchController?.searchControllerObservedScrollView = scrollView
    }

    private func mainScrollView(in root: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ node: UIView) {
            if let scrollView = node as? UIScrollView { found.append(scrollView) }
            for child in node.subviews { walk(child) }
        }
        walk(root)
        return found
            .filter { $0.bounds.width > 0 && $0.bounds.height >= 240 }
            .max { left, right in
                left.bounds.width * left.bounds.height < right.bounds.width * right.bounds.height
            }
    }
}

final class NativeSearchContainer: UISearchContainerViewController {
    private var activated = false
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !activated else { return }
        activated = true
        searchController.isActive = true
        searchController.searchBar.becomeFirstResponder()
    }
}
