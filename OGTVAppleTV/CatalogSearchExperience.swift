import SwiftUI
import UIKit

struct CatalogExperience: View {
    @EnvironmentObject private var api: APIClient
    let kind: String
    let open: (MediaItem) -> Void
    var navigationFocus: FocusState<LibraryNavigationFocus?>.Binding
    @Binding var lastFocusedCard: String?
    let returnRequest: Int
    @State private var sortByRating = false
    @State private var resetRequest = 0

    private var items: [MediaItem] {
        kind == "movie" ? api.movieItems : api.tvItems
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .bottom) {
                    SectionHeading(eyebrow: "LIBRARY", title: kind == "movie" ? "Movies" : "Series", trailing: "\(items.count) OF \(api.catalogTotal(kind: kind))")
                    Spacer()
                }.id("catalog-top")
                Text(sortByRating ? "The highest rated stories in your library" : "Hold Select on a poster to shape your collection")
                    .font(.system(size: 19)).foregroundStyle(OGTVTheme.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 26)], spacing: 34) {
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
                if api.loadingMoreCatalogKinds.contains(kind) {
                    ProgressView().tint(OGTVTheme.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                Spacer(minLength: 140)
            }
            .padding(.horizontal, 72).padding(.top, 54)
        }
        .onExitCommand {
            navigationFocus.wrappedValue = .dock(kind == "movie" ? 1 : 2)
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
            proxy.scrollTo("catalog-top", anchor: .top)
            lastFocusedCard = items.first?.contentKey
            if let key = items.first?.contentKey { navigationFocus.wrappedValue = .card(key) }
        }
        .contextMenu {
            Button(sortByRating ? "Default order" : "Best rated") {
                sortByRating.toggle()
                Task { await api.applyCatalogQuery(kind: kind, bestRated: sortByRating, minimumRating: nil, year: nil, genre: nil); resetRequest += 1 }
            }
            Button("Only highly rated: 7 and up") {
                sortByRating = true
                Task { await api.applyCatalogQuery(kind: kind, bestRated: true, minimumRating: 7, year: nil, genre: nil); resetRequest += 1 }
            }
            Button("Reset filters") {
                sortByRating = false
                Task { await api.applyCatalogQuery(kind: kind, bestRated: false, minimumRating: nil, year: nil, genre: nil); resetRequest += 1 }
            }
        }
        }
    }
}

struct SearchExperience: View {
    @EnvironmentObject private var api: APIClient
    let open: (MediaItem) -> Void
    @ObservedObject var queryModel: SearchQueryModel
    private var query: String { queryModel.text }
    @State private var results: [MediaItem] = []
    @State private var searching = false
    @State private var providerResults: [MediaItem] = []
    @State private var importing: String?
    @State private var importPercent = 0.0
    @State private var message: String?

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    SectionHeading(eyebrow: "FIND SOMETHING", title: "Search OGTV")
                    if query.isEmpty { Text("Type a title above to search your library.").foregroundStyle(OGTVTheme.textSecondary) }
                    if searching { ProgressView().tint(OGTVTheme.accent) }
                    if let message { Text(message).foregroundStyle(OGTVTheme.warning).font(.system(size: 18)) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 26)], spacing: 34) {
                        ForEach(results) { item in HomeCard(item: item, open: { open(item) }) }
                    }
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button("Search beyond your library") { searchProvider() }
                            .buttonStyle(OGTVFocusStyle()).focusEffectDisabled().disabled(searching)
                    }
                    if !providerResults.isEmpty {
                        SectionHeading(eyebrow: "DISCOVER MORE", title: "Add a new story")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 26)], spacing: 34) {
                            ForEach(providerResults) { item in HomeCard(item: item, open: { importTitle(item) }) }
                        }
                    }
                    Spacer(minLength: 160)
                }
                .padding(72)
            }
        }
        .task(id: query) {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await performSearch()
        }
        .overlay {
            if let importing {
                VStack(spacing: 18) {
                    Text("Adding \(importing)").font(.system(size: 26, weight: .semibold, design: .serif))
                    ProgressView(value: importPercent, total: 100).tint(OGTVTheme.accent).frame(width: 450)
                    Text("\(Int(importPercent))%").foregroundStyle(OGTVTheme.textSecondary)
                }.padding(40).ogtvGlass()
            }
        }
    }

    private func performSearch() async {
        let requested = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requested.isEmpty else { results = []; providerResults = []; searching = false; return }
        searching = true
        providerResults = []; message = nil
        defer { if query.trimmingCharacters(in: .whitespacesAndNewlines) == requested { searching = false } }
        do {
            let response = try await api.searchDatabase(requested)
            try Task.checkCancellation()
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == requested else { return }
            results = response.results
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
    private func searchProvider() {
        searching = true; message = nil
        Task {
            defer { searching = false }
            do { providerResults = try await api.searchProvider(query).results }
            catch { message = error.localizedDescription }
        }
    }
    private func importTitle(_ item: MediaItem) {
        guard importing == nil else { return }
        importing = item.title; importPercent = 0; message = nil
        Task {
            defer { importing = nil }
            do {
                let title = try await api.importProviderTitle(item.contentKey, expectedTitle: item.title) { percent, _, _ in importPercent = percent }
                api.promoteImportedTitle(title)
                open(title)
            } catch { message = error.localizedDescription }
        }
    }
}

@MainActor
final class SearchQueryModel: ObservableObject {
    @Published var text = ""
}

// The native tvOS search container owns the typing interface; there is no
// intermediary SwiftUI text-field screen or delayed synthetic Select press.
struct NativeSearchExperience: UIViewControllerRepresentable {
    @EnvironmentObject private var api: APIClient
    let open: (MediaItem) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> NativeSearchContainer {
        let results = UIHostingController(rootView: SearchExperience(open: open, queryModel: context.coordinator.query).environmentObject(api))
        let search = UISearchController(searchResultsController: results)
        search.searchResultsUpdater = context.coordinator
        search.searchBar.placeholder = "Search OGTV"
        search.searchBar.autocorrectionType = .no
        let container = NativeSearchContainer(searchController: search)
        container.definesPresentationContext = true
        return container
    }

    func updateUIViewController(_ controller: NativeSearchContainer, context: Context) { }
    static func dismantleUIViewController(_ controller: NativeSearchContainer, coordinator: Coordinator) {
        controller.searchController.isActive = false
    }

    final class Coordinator: NSObject, UISearchResultsUpdating {
        let query = SearchQueryModel()
        func updateSearchResults(for searchController: UISearchController) {
            query.text = searchController.searchBar.text ?? ""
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
