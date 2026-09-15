import SwiftUI

struct CatalogExperience: View {
    @EnvironmentObject private var api: APIClient
    let kind: String
    let open: (MediaItem) -> Void
    @State private var sortByRating = false
    @State private var query = ""

    private var items: [MediaItem] {
        let source = kind == "movie" ? api.movieItems : api.tvItems
        guard !query.isEmpty else { return source }
        return source.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .bottom) {
                    SectionHeading(eyebrow: "LIBRARY", title: kind == "movie" ? "Movies" : "Series", trailing: "\(items.count) OF \(api.catalogTotal(kind: kind))")
                    Spacer()
                    TextField("Search this library", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 330)
                    Button { sortByRating.toggle(); Task { await api.applyCatalogQuery(kind: kind, bestRated: sortByRating, minimumRating: nil, year: nil, genre: nil) } } label: {
                        Label(sortByRating ? "Top Rated" : "All Titles", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .buttonStyle(OGTVFocusStyle())
                    .focusEffectDisabled()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(215), spacing: 26), count: 6), spacing: 34) {
                    ForEach(items) { item in HomeCard(item: item, open: { open(item) }) }
                }
                if api.canLoadMoreCatalog(kind: kind) {
                    Button("LOAD MORE") { Task { await api.loadMoreCatalog(kind: kind) } }
                        .buttonStyle(OGTVFocusStyle()).focusEffectDisabled()
                }
                Spacer(minLength: 140)
            }
            .padding(.horizontal, 72).padding(.top, 54)
        }
    }
}

struct SearchExperience: View {
    @EnvironmentObject private var api: APIClient
    let open: (MediaItem) -> Void
    @State private var query = ""
    @State private var results: [MediaItem] = []
    @State private var searching = false

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    SectionHeading(eyebrow: "FIND SOMETHING", title: "Search OGTV")
                    TextField("Titles, actors, or keywords", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 24))
                        .onSubmit { performSearch() }
                    if searching { ProgressView().tint(OGTVTheme.accent) }
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(215), spacing: 26), count: 6), spacing: 34) {
                        ForEach(results) { item in HomeCard(item: item, open: { open(item) }) }
                    }
                    Spacer(minLength: 160)
                }
                .padding(72)
            }
        }
    }

    private func performSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        Task {
            defer { searching = false }
            if let response = try? await api.searchDatabase(query) { results = response.results }
        }
    }
}
