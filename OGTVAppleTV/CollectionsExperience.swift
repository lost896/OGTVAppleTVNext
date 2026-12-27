import SwiftUI
import Foundation

struct CollectionsExperience: View {
    @EnvironmentObject private var api: APIClient
    var navigationFocus: FocusState<LibraryNavigationFocus?>.Binding
    @Binding var lastFocusedCard: String?
    let returnRequest: Int
    var active: Bool = true
    @State private var groups: [MovieGroup] = []
    let open: (MovieGroup) -> Void
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ZStack {
            CinemaAtmosphereView(
                palette: .brand,
                style: .library,
                intensity: 0.62,
                active: active
            )
            .ignoresSafeArea()
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    SectionHeading(
                        eyebrow: "CONNECTED WORLDS",
                        title: "Collections",
                        trailing: groups.isEmpty ? nil : "\(groups.count) COLLECTIONS"
                    )
                    Text("Explore a whole story, one film at a time.")
                        .font(.system(size: 21))
                        .foregroundStyle(OGTVTheme.textSecondary)

                    if loading, groups.isEmpty {
                        VStack(spacing: 20) {
                            CinemaOrb(size: 84)
                            Text("Gathering connected worlds")
                                .font(.system(size: 30, weight: .semibold, design: .serif))
                            Text("Reading your collection index…")
                                .font(.system(size: 18))
                                .foregroundStyle(OGTVTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 70)
                        .ogtvGlass(cornerRadius: 28)
                    }
                    if let error {
                        VStack(spacing: 16) {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 19, weight: .medium))
                                .foregroundStyle(OGTVTheme.warning)
                            Button("Try again") { Task { await load() } }
                                .buttonStyle(OGTVFocusStyle(prominent: true))
                                .focusEffectDisabled()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(32)
                        .ogtvGlass(cornerRadius: 28)
                    }
                    if !loading, error == nil, groups.isEmpty {
                        VStack(spacing: 20) {
                            CinemaOrb(size: 82)
                            Text("No collections yet")
                                .font(.system(size: 32, weight: .semibold, design: .serif))
                            Text("Collections will appear here as your library discovers connected films.")
                                .font(.system(size: 18))
                                .foregroundStyle(OGTVTheme.textSecondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 620)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                        .ogtvGlass(cornerRadius: 28)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 284), spacing: 24)], spacing: 36) {
                        ForEach(groups) { group in
                            collectionCard(group)
                                .id("collection:\(group.id)")
                                .focused(navigationFocus, equals: .card("collection:\(group.id)"))
                        }
                    }
                    Spacer(minLength: 160)
                }
                .padding(.horizontal, 72)
                .padding(.top, 54)
            }
            .onChange(of: navigationFocus.wrappedValue) { _, target in
                if case .card(let id) = target, id.hasPrefix("collection:") { lastFocusedCard = id }
            }
            .onChange(of: returnRequest) { _, _ in
                let valid = lastFocusedCard.flatMap { saved in
                    groups.contains(where: { "collection:\($0.id)" == saved }) ? saved : nil
                }
                guard let id = valid ?? groups.first.map({ "collection:\($0.id)" }) else { return }
                proxy.scrollTo(id)
                Task { @MainActor in await Task.yield(); navigationFocus.wrappedValue = .card(id) }
            }
        }
        }
        .task { await load() }
    }

    private func collectionCard(_ group: MovieGroup) -> some View {
        let released = group.releasedMembers
        let inLibrary = released.filter(\.inDatabase).count
        let fraction = released.isEmpty ? 0 : Double(inLibrary) / Double(released.count)
        return Button { open(group) } label: {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .bottomLeading) {
                    OGTVArtwork(
                        url: group.poster.isEmpty ? (group.members.first?.poster ?? "") : group.poster,
                        title: group.name
                    )
                    .frame(width: 260, height: 365)
                    LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("CONNECTED WORLD")
                            .font(.system(size: 11, weight: .black))
                            .tracking(1.8)
                            .foregroundStyle(OGTVTheme.accent)
                        Text(group.name)
                            .font(.system(size: 24, weight: .semibold, design: .serif))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(18)
                }
                .frame(width: 260, height: 365)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                }
                HStack(spacing: 8) {
                    Text("\(inLibrary) of \(released.count) films in your library")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(OGTVTheme.textSecondary)
                    Spacer(minLength: 0)
                    if !released.isEmpty, inLibrary == released.count {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(OGTVTheme.success)
                    }
                }
                .frame(width: 260)
                CinemaProgressBar(value: fraction, height: 4, tint: OGTVTheme.accent)
                    .frame(width: 260)
            }
            .frame(width: 260, alignment: .leading)
        }
        .buttonStyle(PosterFocusStyle(cornerRadius: 20))
        .focusEffectDisabled()
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            groups = try await api.loadCollections().filter { !$0.releasedMembers.isEmpty }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CollectionWorldExperience: View {
    @EnvironmentObject private var api: APIClient
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var pickerFocus
    let group: MovieGroup
    let close: () -> Void
    @State private var refreshed: MovieGroup?
    @State private var storyOrder = false
    @State private var opened: MediaItem?
    @State private var candidates: [MediaItem] = []
    @State private var expectedTitle = ""
    @State private var expectedMember: MovieGroupMember?
    @State private var providerCandidates = false
    @State private var jobMessage = "Checking your library…"
    @State private var busy = false
    @State private var progress = 0.0
    @State private var message: String?
    @State private var workTask: Task<Void, Never>?
    @State private var selectingMemberID: String?
    @FocusState private var focusedMemberID: String?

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
    private var inLibraryCount: Int { members.filter(\.inDatabase).count }
    private var art: [String] {
        var seen = Set<String>()
        let landscapes = members.compactMap { member -> String? in
            guard !member.backdrop.isEmpty, seen.insert(member.backdrop).inserted else { return nil }
            return member.backdrop
        }
        // Don't enlarge portrait posters into a full-screen backdrop when
        // proper landscape photography exists.
        if !landscapes.isEmpty { return landscapes }
        return content.poster.isEmpty ? [] : [content.poster]
    }
    private var libraryFraction: Double {
        members.isEmpty ? 0 : Double(inLibraryCount) / Double(members.count)
    }

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                OGTVTheme.background.ignoresSafeArea()
                // The artwork must not participate in the foreground's size.
                Color.clear
                    .frame(width: viewport.size.width, height: viewport.size.height)
                    .background {
                        CinematicBackground(
                            urls: art,
                            title: content.name,
                            style: .collection,
                            active: opened == nil,
                            highResolution: true
                        )
                        .frame(width: viewport.size.width, height: viewport.size.height)
                        .clipped()
                        .ignoresSafeArea()
                    }
                    .allowsHitTesting(false)
            // A horizontal shelf belongs in a fixed collection layout. A
            // nested vertical ScrollView lets tvOS focus scrolling overshoot
            // and push the entire poster row above the display.
            VStack(alignment: .leading, spacing: 16) {
                    Text("CONNECTED WORLDS")
                        .font(.system(size: 14, weight: .black))
                        .tracking(3)
                        .foregroundStyle(OGTVTheme.accent)
                    Text(content.name)
                        .font(.system(size: 56, weight: .medium, design: .serif))
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.45), radius: 20, y: 8)
                    HStack(spacing: 14) {
                        MetadataPill(text: "\(inLibraryCount) films in your library", systemImage: "books.vertical.fill")
                        MetadataPill(text: "\(members.count) released films")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        CinemaProgressBar(value: libraryFraction, height: 5, tint: OGTVTheme.accent)
                            .frame(width: 420)
                        Text("\(inLibraryCount) of \(members.count) chapters ready to watch")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(OGTVTheme.textSecondary)
                    }
                    HStack(spacing: 14) {
                        Button("Release order") { storyOrder = false }
                            .buttonStyle(OGTVFocusStyle(prominent: !storyOrder))
                            .focusEffectDisabled()
                        if content.supportedSorts.contains("story_order") || content.supportedSorts.contains("story") {
                            Button("Story order") { storyOrder = true }
                                .buttonStyle(OGTVFocusStyle(prominent: storyOrder))
                                .focusEffectDisabled()
                        }
                    }
                    if let message {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(OGTVTheme.warning)
                            .lineLimit(2)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 28) {
                            ForEach(Array(members.enumerated()), id: \.offset) { pair in
                                memberCard(pair.element, number: pair.offset + 1)
                            }
                        }
                        .padding(.vertical, 34)
                    }
                    .frame(height: 510)
                    .contentMargins(.horizontal, 28, for: .scrollContent)
                    .padding(.horizontal, -28)
                    if members.isEmpty {
                        Text("No films are listed in this collection yet.")
                            .foregroundStyle(OGTVTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
            }
            .padding(.horizontal, 72)
            .padding(.top, 32)
            .padding(.bottom, 24)
            .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
            .disabled(busy || !candidates.isEmpty)
            .allowsHitTesting(!busy && candidates.isEmpty)
            if busy {
                busyOverlay
            }
            if !candidates.isEmpty {
                Color.black.opacity(0.62).ignoresSafeArea()
                candidatePicker
            }
            }
            .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
        }
        .onExitCommand {
            if busy {
                workTask?.cancel()
                message = "Verification continues on Core if already queued."
                if let selectingMemberID { restoreMemberFocus(selectingMemberID) }
                return
            }
            if !candidates.isEmpty {
                dismissCandidates()
            } else {
                close()
            }
        }
        .task {
            storyOrder = content.selectedSort == "story_order" || content.selectedSort == "story"
            await refresh()
        }
        .onDisappear { workTask?.cancel() }
        .fullScreenCover(item: $opened, onDismiss: {
            if let selectingMemberID { restoreMemberFocus(selectingMemberID) }
            Task { await refresh() }
        }) { movie in
            DetailExperience(item: movie, close: { opened = nil }).environmentObject(api)
        }
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.48).ignoresSafeArea()
            VStack(spacing: 18) {
                CinemaOrb(size: 64)
                Text(expectedTitle)
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                CinemaProgressBar(value: progress / 100, height: 6, tint: OGTVTheme.accent)
                    .frame(width: 450)
                Text(jobMessage)
                    .multilineTextAlignment(.center)
                Text("Press Back to leave the job running on Core")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(OGTVTheme.textSecondary)
            }
            .padding(38)
            .frame(maxWidth: 560)
            .ogtvGlass(cornerRadius: 30)
        }
    }

    private func memberCard(_ member: MovieGroupMember, number: Int) -> some View {
        Button { select(member) } label: {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    OGTVArtwork(url: member.poster, title: member.title)
                        .frame(width: 214, height: 316)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                        }
                    Text(String(format: "%02d", number))
                        .font(.system(size: 15, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.66), in: Capsule())
                        .padding(12)
                }
                .frame(width: 214, height: 316)
                Text(member.title)
                    .font(.system(size: 21, weight: .semibold))
                    .lineLimit(2)
                    .frame(width: 214, height: 52, alignment: .topLeading)
                HStack(spacing: 8) {
                    if let year = member.year { Text(String(year)) }
                    if let phase = member.phase { Text("PHASE \(phase)") }
                    if !member.saga.isEmpty { Text(member.saga.uppercased()).lineLimit(1) }
                }
                .font(.system(size: 12, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(OGTVTheme.textSecondary)
                Label(member.inDatabase ? "In your library" : "Find and add", systemImage: member.inDatabase ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(member.inDatabase ? OGTVTheme.success : OGTVTheme.accent)
            }
            .frame(width: 214, alignment: .leading)
        }
        .buttonStyle(PosterFocusStyle(cornerRadius: 18))
        .focusEffectDisabled()
        .focused($focusedMemberID, equals: member.id)
        .disabled(busy)
    }

    private var candidatePicker: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("MATCH FOUND")
                        .font(.system(size: 12, weight: .black))
                        .tracking(2.2)
                        .foregroundStyle(OGTVTheme.accent)
                    Text("Choose the matching film")
                        .font(.system(size: 32, weight: .semibold, design: .serif))
                    Text(expectedTitle)
                        .font(.system(size: 17))
                        .foregroundStyle(OGTVTheme.textSecondary)
                }
                Spacer()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(candidates) { item in
                        HomeCard(item: item, open: { importTitle(item) })
                            .prefersDefaultFocus(item.contentKey == candidates.first?.contentKey, in: pickerFocus)
                    }
                }
                .padding(15)
            }
            .contentMargins(.horizontal, 28, for: .scrollContent)
            .padding(.horizontal, -28)
            Button("Cancel") { dismissCandidates() }
                .buttonStyle(OGTVFocusStyle())
                .focusEffectDisabled()
        }
        .padding(38)
        .frame(maxWidth: 1400)
        .ogtvGlass(cornerRadius: 32)
        .focusScope(pickerFocus)
    }

    private func select(_ member: MovieGroupMember) {
        guard !busy else { return }
        busy = true
        progress = 0
        message = nil
        expectedTitle = member.title
        expectedMember = member
        providerCandidates = false
        jobMessage = "Checking your library…"
        selectingMemberID = member.id
        workTask?.cancel()
        workTask = Task {
            defer { busy = false }
            do {
                if member.inDatabase, let key = member.contentKey {
                    let loaded = try await api.loadTitle(key, refresh: true)
                    try Task.checkCancellation()
                    opened = loaded
                } else {
                    let result = try await api.resolveCollectionMember(member) { jobMessage = $0 }
                    try Task.checkCancellation()
                    if result.status == "candidates", result.results.count == 1, let candidate = result.results.first {
                        let checked = try await api.resolveCollectionMember(member, candidateKey: candidate.contentKey) { jobMessage = $0 }
                        try await handleResolved(checked, member: member)
                    } else {
                        try await handleResolved(result, member: member)
                    }
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    message = error.localizedDescription
                    restoreMemberFocus(member.id)
                }
            }
        }
    }

    private func dismissCandidates() {
        candidates = []
        if let selectingMemberID { restoreMemberFocus(selectingMemberID) }
    }

    private func restoreMemberFocus(_ id: String) {
        Task { @MainActor in
            await Task.yield()
            focusedMemberID = id
        }
    }

    private func presentCandidates(_ results: [MediaItem], fromProvider: Bool) {
        providerCandidates = fromProvider
        candidates = results
        if results.isEmpty {
            message = "No matching film was found. Try again later."
            if let selectingMemberID { restoreMemberFocus(selectingMemberID) }
        } else {
            Task { @MainActor in
                await Task.yield()
                resetFocus(in: pickerFocus)
            }
        }
    }

    private func handleResolved(_ result: CollectionResolveResponse, member: MovieGroupMember) async throws {
        try Task.checkCancellation()
        switch result.status {
        case "ready":
            guard let contentKey = result.contentKey else { throw URLError(.cannotParseResponse) }
            let loaded = try await api.loadTitle(contentKey, refresh: true)
            await refresh()
            try Task.checkCancellation()
            opened = loaded
        case "candidates":
            presentCandidates(result.results, fromProvider: false)
        case "not_found":
            jobMessage = "Not in your library · searching provider"
            let response = try await api.searchProvider(member.providerSearchQuery, expected: member) { jobMessage = $0 }
            try Task.checkCancellation()
            presentCandidates(response.results, fromProvider: true)
            if response.results.isEmpty, let explanation = response.message { message = explanation }
        default:
            message = result.message ?? "Core could not confirm this film. It remains unlinked."
            if let selectingMemberID { restoreMemberFocus(selectingMemberID) }
        }
    }

    private func importTitle(_ item: MediaItem) {
        guard !busy, let member = expectedMember else { return }
        let needsProviderImport = providerCandidates
        candidates = []
        busy = true
        progress = 0
        jobMessage = needsProviderImport ? "Verifying provider film…" : "Verifying existing catalog record…"
        workTask?.cancel()
        workTask = Task {
            defer { busy = false }
            do {
                if needsProviderImport {
                    let title = try await api.importProviderTitle(item.contentKey, expectedTitle: member.title, expectedYear: member.year, expectedTmdbID: member.tmdbID) { value, status, detail in
                        progress = value
                        jobMessage = detail ?? status
                    }
                    try Task.checkCancellation()
                    await refresh()
                    try Task.checkCancellation()
                    // Collection index is the authority: do not open a mismatched result.
                    if let linked = content.releasedMembers.first(where: { $0.tmdbID == member.tmdbID && $0.inDatabase }), let key = linked.contentKey {
                        let confirmed = try await api.loadTitle(key, refresh: true)
                        try Task.checkCancellation()
                        api.promoteImportedTitle(title)
                        opened = confirmed
                    } else {
                        message = "The film hasn't been verified against this collection yet."
                    }
                } else {
                    let result = try await api.resolveCollectionMember(member, candidateKey: item.contentKey) { jobMessage = $0 }
                    try await handleResolved(result, member: member)
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            if opened == nil, let selectingMemberID { restoreMemberFocus(selectingMemberID) }
        }
    }

    private func refresh() async {
        if let groups = try? await api.loadCollections(), let updated = groups.first(where: { $0.id == group.id }) {
            refreshed = updated
        }
    }
}
