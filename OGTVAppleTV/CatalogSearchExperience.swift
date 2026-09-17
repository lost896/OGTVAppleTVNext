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
    @State private var query = ""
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
                    ImmediateSearchEntry(text: $query, submit: performSearch)
                        .frame(height: 64)
                        .padding(22).ogtvGlass(cornerRadius: 18)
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

    private func performSearch() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        providerResults = []; message = nil
        Task {
            defer { searching = false }
            do { results = try await api.searchDatabase(query).results }
            catch { message = error.localizedDescription }
        }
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

// Enter editing, rather than merely focusing a tvOS TextField. Focusing alone
// still requires another Select press to show the system text-entry screen.
private struct ImmediateSearchEntry: UIViewRepresentable {
    @Binding var text: String
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, submit: submit) }

    func makeUIView(context: Context) -> SearchEntryTextField {
        let field = SearchEntryTextField()
        field.placeholder = "Search titles"
        field.text = text
        field.font = .systemFont(ofSize: 24)
        field.textColor = .white
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: SearchEntryTextField, context: Context) {
        if field.text != text { field.text = text }
        context.coordinator.text = $text
        context.coordinator.submit = submit
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var submit: () -> Void
        private var submitted = false
        init(text: Binding<String>, submit: @escaping () -> Void) { self.text = text; self.submit = submit }
        @objc func changed(_ field: UITextField) { text.wrappedValue = field.text ?? "" }
        func textFieldDidBeginEditing(_ textField: UITextField) { submitted = false }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            finish(textField)
            textField.resignFirstResponder()
            return true
        }
        func textFieldDidEndEditing(_ textField: UITextField) { finish(textField) }
        private func finish(_ field: UITextField) {
            changed(field)
            guard !submitted, !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            submitted = true
            submit()
        }
    }
}

private final class SearchEntryTextField: UITextField {
    private var opened = false
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !opened else { return }
        opened = true
        // Allow the search presentation to finish before requesting its keyboard.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.window != nil else { return }
            self.becomeFirstResponder()
        }
    }
}
