import SwiftUI

struct CatalogExperience: View {
    @EnvironmentObject private var api: APIClient
    let kind: String
    let open: (MediaItem) -> Void
    @State private var sortByRating = false

    private var items: [MediaItem] {
        kind == "movie" ? api.movieItems : api.tvItems
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .bottom) {
                    SectionHeading(eyebrow: "LIBRARY", title: kind == "movie" ? "Movies" : "Series", trailing: "\(items.count) OF \(api.catalogTotal(kind: kind))")
                    Spacer()
                }
                Text(sortByRating ? "The highest rated stories in your library" : "Hold Select on a poster to shape your collection")
                    .font(.system(size: 19)).foregroundStyle(OGTVTheme.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 26)], spacing: 34) {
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
        .contextMenu {
            Button(sortByRating ? "Default order" : "Best rated") {
                sortByRating.toggle()
                Task { await api.applyCatalogQuery(kind: kind, bestRated: sortByRating, minimumRating: nil, year: nil, genre: nil) }
            }
            Button("Only highly rated: 7 and up") {
                Task { await api.applyCatalogQuery(kind: kind, bestRated: true, minimumRating: 7, year: nil, genre: nil) }
            }
            Button("Reset filters") {
                sortByRating = false
                Task { await api.applyCatalogQuery(kind: kind, bestRated: false, minimumRating: nil, year: nil, genre: nil) }
            }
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
                        .textFieldStyle(.plain)
                        .padding(22).ogtvGlass(cornerRadius: 18)
                        .font(.system(size: 24))
                        .onSubmit { performSearch() }
                    if searching { ProgressView().tint(OGTVTheme.accent) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 26)], spacing: 34) {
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
