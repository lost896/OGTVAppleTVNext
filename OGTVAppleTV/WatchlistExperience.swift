import SwiftUI
import Foundation

/// My List lives entirely on this Apple TV. The smallest useful snapshot of a
/// title is saved so the shelf opens instantly, even before the server answers.
@MainActor
final class WatchlistStore: ObservableObject {
    @Published private(set) var saved: [SavedTitle] = []
    private let storageKey = "ogtv.watchlist.v1"

    init() {
        load()
    }

    var items: [MediaItem] {
        saved.map { MediaItem(saved: $0) }
    }

    var count: Int { saved.count }

    func contains(_ item: MediaItem) -> Bool {
        saved.contains { $0.contentKey == item.contentKey }
    }

    func toggle(_ item: MediaItem) {
        if contains(item) {
            remove(item)
        } else {
            saved.insert(SavedTitle(item: item), at: 0)
            persist()
        }
    }

    func remove(_ item: MediaItem) {
        saved.removeAll { $0.contentKey == item.contentKey }
        persist()
    }

    func removeAll() {
        saved = []
        persist()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([SavedTitle].self, from: data) else { return }
        saved = decoded.filter {
            !$0.contentKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}

struct MyListExperience: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var watchlist: WatchlistStore
    let open: (MediaItem) -> Void
    let browse: () -> Void
    var navigationFocus: FocusState<LibraryNavigationFocus?>.Binding
    @Binding var lastFocusedCard: String?
    let returnRequest: Int
    @FocusState private var emptyBrowseFocused: Bool

    private var items: [MediaItem] { watchlist.items }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(alignment: .bottom) {
                        SectionHeading(eyebrow: "YOUR PRIVATE SHELF", title: "My List", trailing: "\(items.count) SAVED")
                        Spacer()
                    }
                    .id("mylist-top")

                    Text("Films and series you saved for later. Your list stays on this Apple TV.")
                        .font(.system(size: 19))
                        .foregroundStyle(OGTVTheme.textSecondary)

                    if items.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 26)], spacing: 34) {
                            ForEach(items) { item in
                                HomeCard(item: item, open: { open(item) })
                                    .id(item.contentKey)
                                    .focused(navigationFocus, equals: .card(item.contentKey))
                                    .contextMenu {
                                        Button("Remove from My List", role: .destructive) {
                                            watchlist.remove(item)
                                        }
                                    }
                            }
                        }
                    }
                    Spacer(minLength: 140)
                }
                .padding(.horizontal, 72)
                .padding(.top, 54)
            }
            .onExitCommand { navigationFocus.wrappedValue = .dock(4) }
            .onChange(of: navigationFocus.wrappedValue) { _, target in
                if case .card(let key) = target { lastFocusedCard = key }
            }
            .onChange(of: returnRequest) { _, _ in
                guard let key = lastFocusedCard.flatMap({ saved in
                    items.contains(where: { $0.contentKey == saved }) ? saved : nil
                }) ?? items.first?.contentKey else {
                    if items.isEmpty { emptyBrowseFocused = true }
                    return
                }
                proxy.scrollTo(key)
                Task { @MainActor in
                    await Task.yield()
                    navigationFocus.wrappedValue = .card(key)
                }
            }
        }
        .onChange(of: watchlist.count) { _, count in
            guard count == 0 else { return }
            Task { @MainActor in
                await Task.yield()
                emptyBrowseFocused = true
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            CinemaOrb(size: 92)
            Text("Nothing saved yet")
                .font(.system(size: 32, weight: .semibold, design: .serif))
            Text("Open any film or series, then choose Add to My List.")
                .font(.system(size: 19))
                .foregroundStyle(OGTVTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 620)
            Button("Browse films") { browse() }
                .buttonStyle(OGTVFocusStyle(prominent: true))
                .focusEffectDisabled()
                .focused($emptyBrowseFocused)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
        .ogtvGlass(cornerRadius: 30)
    }
}
