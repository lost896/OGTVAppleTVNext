import SwiftUI

struct CollectionsExperience: View {
    @EnvironmentObject private var api: APIClient
    var navigationFocus: FocusState<LibraryNavigationFocus?>.Binding
    @Binding var lastFocusedCard: String?
    let returnRequest: Int
    @State private var groups: [MovieGroup] = []
    @State private var selected: MovieGroup?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    SectionHeading(eyebrow: "CONNECTED WORLDS", title: "Collections", trailing: "\(groups.count) COLLECTIONS")
                    Text("Explore a whole story, one film at a time.")
                        .font(.system(size: 21)).foregroundStyle(OGTVTheme.textSecondary)
                    if loading { ProgressView().tint(OGTVTheme.accent) }
                    if let error {
                        Text(error).foregroundStyle(OGTVTheme.warning)
                        Button("Try again") { Task { await load() } }.buttonStyle(OGTVFocusStyle()).focusEffectDisabled()
                    }
                    if !loading, error == nil, groups.isEmpty {
                        Text("Collections will appear here as your library discovers connected films.")
                            .foregroundStyle(OGTVTheme.textSecondary).padding(.vertical, 40)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 30)], spacing: 36) {
                        ForEach(groups) { group in
                            Button { selected = group } label: {
                                VStack(alignment: .leading, spacing: 12) {
                                    OGTVArtwork(url: group.poster.isEmpty ? (group.members.first?.poster ?? "") : group.poster, title: group.name)
                                        .frame(width: 260, height: 365)
                                        .clipShape(RoundedRectangle(cornerRadius: 20))
                                    Text(group.name).font(.system(size: 23, weight: .semibold, design: .serif)).lineLimit(2)
                                    Text("\(group.releasedMembers.filter(\.inDatabase).count) of \(group.releasedMembers.count) films in your library")
                                        .font(.system(size: 15)).foregroundStyle(OGTVTheme.textSecondary)
                                }.frame(width: 260, alignment: .leading)
                            }
                            .buttonStyle(PosterFocusStyle()).focusEffectDisabled()
                            .id("collection:\(group.id)")
                            .focused(navigationFocus, equals: .card("collection:\(group.id)"))
                        }
                    }
                    Spacer(minLength: 160)
                }.padding(.horizontal, 72).padding(.top, 54)
            }
            .onExitCommand { navigationFocus.wrappedValue = .dock(3) }
            .onChange(of: navigationFocus.wrappedValue) { _, target in
                if case .card(let id) = target, id.hasPrefix("collection:") { lastFocusedCard = id }
            }
            .onChange(of: returnRequest) { _, _ in
                let valid = lastFocusedCard.flatMap { saved in groups.contains(where: { "collection:\($0.id)" == saved }) ? saved : nil }
                guard let id = valid ?? groups.first.map({ "collection:\($0.id)" }) else { return }
                proxy.scrollTo(id)
                Task { @MainActor in await Task.yield(); navigationFocus.wrappedValue = .card(id) }
            }
        }
        .task { await load() }
        .fullScreenCover(item: $selected, onDismiss: {
            Task { @MainActor in
                await Task.yield()
                navigationFocus.wrappedValue = .dock(3)
                await load()
            }
        }) { group in
            CollectionWorldExperience(group: group, close: { selected = nil }).environmentObject(api)
        }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do { groups = try await api.loadCollections().filter { !$0.releasedMembers.isEmpty } }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
}

private struct CollectionWorldExperience: View {
    @EnvironmentObject private var api: APIClient
    let group: MovieGroup
    let close: () -> Void
    @State private var refreshed: MovieGroup?
    @State private var storyOrder = false
    @State private var opened: MediaItem?
    @State private var candidates: [MediaItem] = []
    @State private var expectedTitle = ""
    @State private var busy = false
    @State private var progress = 0.0
    @State private var message: String?
    private var content: MovieGroup { refreshed ?? group }
    private var members: [MovieGroupMember] {
        content.releasedMembers.sorted { a, b in
            let left = storyOrder ? (a.storyOrder ?? a.releaseOrder ?? Int.max) : (a.releaseOrder ?? Int.max)
            let right = storyOrder ? (b.storyOrder ?? b.releaseOrder ?? Int.max) : (b.releaseOrder ?? Int.max)
            if left != right { return left < right }
            if a.releaseDate != b.releaseDate { return a.releaseDate < b.releaseDate }
            return a.tmdbID < b.tmdbID
        }
    }

    var body: some View {
        ZStack {
            CinematicBackground(urls: [group.members.first?.backdrop ?? "", group.poster], title: group.name)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    Spacer(minLength: 200)
                    Text("CONNECTED WORLDS").font(.system(size: 14, weight: .black)).tracking(3).foregroundStyle(OGTVTheme.accent)
                    Text(content.name).font(.system(size: 64, weight: .medium, design: .serif))
                    Text("\(members.filter(\.inDatabase).count) films in your library · \(members.count) released films")
                        .font(.system(size: 21)).foregroundStyle(OGTVTheme.textSecondary)
                    HStack(spacing: 14) {
                        Button("Release order") { storyOrder = false }.buttonStyle(OGTVFocusStyle(prominent: !storyOrder)).focusEffectDisabled()
                        if content.supportedSorts.contains("story_order") || content.supportedSorts.contains("story") {
                            Button("Story order") { storyOrder = true }.buttonStyle(OGTVFocusStyle(prominent: storyOrder)).focusEffectDisabled()
                        }
                    }
                    if let message { Text(message).foregroundStyle(OGTVTheme.warning) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 30) {
                            ForEach(members) { member in memberCard(member) }
                        }.padding(.vertical, 20)
                    }
                    if members.isEmpty { Text("No films are listed in this collection yet.").foregroundStyle(OGTVTheme.textSecondary) }
                    Spacer(minLength: 60)
                }.padding(.horizontal, 72).padding(.bottom, 40)
            }
            if busy {
                VStack(spacing: 18) {
                    Text(expectedTitle).font(.system(size: 26, weight: .semibold, design: .serif))
                    ProgressView(value: progress, total: 100).frame(width: 450).tint(OGTVTheme.accent)
                    Text(progress > 0 ? "Adding to your library · \(Int(progress))%" : "Finding your film")
                }.padding(40).ogtvGlass()
            }
            if !candidates.isEmpty { candidatePicker }
        }
        .onExitCommand { if !candidates.isEmpty { candidates = [] } else { close() } }
        .task {
            storyOrder = content.selectedSort == "story_order" || content.selectedSort == "story"
            await refresh()
        }
        .fullScreenCover(item: $opened, onDismiss: { Task { await refresh() } }) { movie in
            DetailExperience(item: movie, close: { opened = nil }).environmentObject(api)
        }
    }

    private func memberCard(_ member: MovieGroupMember) -> some View {
        Button { select(member) } label: {
            VStack(alignment: .leading, spacing: 12) {
                OGTVArtwork(url: member.poster, title: member.title).frame(width: 210, height: 310)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Text(member.title).font(.system(size: 21, weight: .semibold)).lineLimit(2)
                if let year = member.year { Text(String(year)).font(.system(size: 15)).foregroundStyle(OGTVTheme.textSecondary) }
                Label(member.inDatabase ? "In your library" : "Find and add", systemImage: member.inDatabase ? "checkmark.circle" : "plus.circle")
                    .font(.system(size: 14)).foregroundStyle(member.inDatabase ? OGTVTheme.success : OGTVTheme.accent)
                if let phase = member.phase { Text("PHASE \(phase)").font(.system(size: 12, weight: .bold)).foregroundStyle(OGTVTheme.textSecondary) }
            }.frame(width: 210, alignment: .leading)
        }.buttonStyle(PosterFocusStyle()).focusEffectDisabled().disabled(busy)
    }

    private var candidatePicker: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Choose the matching film").font(.system(size: 30, weight: .semibold, design: .serif))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 25) { ForEach(candidates) { item in HomeCard(item: item, open: { importTitle(item) }) } }.padding(15)
            }
            Button("Cancel") { candidates = [] }.buttonStyle(OGTVFocusStyle()).focusEffectDisabled()
        }.padding(40).frame(maxWidth: 1400).background(OGTVTheme.background.opacity(0.97)).ogtvGlass()
    }

    private func select(_ member: MovieGroupMember) {
        guard !busy else { return }
        busy = true; progress = 0; message = nil; expectedTitle = member.title
        Task {
            defer { busy = false }
            do {
                if member.inDatabase, let key = member.contentKey {
                    opened = try await api.loadTitle(key, refresh: true)
                } else {
                    let response = try await api.searchProvider(member.providerSearchQuery)
                    candidates = response.results
                    if candidates.isEmpty { message = "No matching film was found. Try again later." }
                }
            } catch { message = error.localizedDescription }
        }
    }
    private func importTitle(_ item: MediaItem) {
        guard !busy else { return }
        candidates = []; busy = true; progress = 0
        Task {
            defer { busy = false }
            do {
                let title = try await api.importProviderTitle(item.contentKey, expectedTitle: expectedTitle) { value, _, _ in progress = value }
                api.promoteImportedTitle(title)
                await refresh()
                opened = title
            } catch { message = error.localizedDescription }
        }
    }
    private func refresh() async {
        if let groups = try? await api.loadCollections(), let updated = groups.first(where: { $0.id == group.id }) { refreshed = updated }
    }
}
