import OSMCore
import OSMDesignSystem
import SwiftUI

/// Round portrait from the shared image pipeline, with a placeholder while there is none.
struct PersonAvatar: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        OSMRemoteImage(url: url) { phase in
            if case .success(let image) = phase {
                // Portraits are upright: keep the face rather than the middle of the picture.
                image.resizable().scaledToFill()
                    .frame(width: size, height: size, alignment: .top)
            } else {
                OSMTheme.surfaceRaised
                    .overlay {
                        Image(systemName: "person.fill")
                            .font(.system(size: size * 0.32))
                            .foregroundStyle(OSMTheme.textSecondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// A person's portrait, biography and works in the libraries this account can see.
struct PersonDetailView: View {
    @Environment(OSMAppState.self) private var appState
    let credit: OSMPersonCredit

    @State private var person: OSMMediaItem?
    @State private var isBiographyExpanded = false
    @State private var works: [OSMMediaItem] = []
    @State private var totalCount = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var refreshID = 0
    /// A guest may only be credited on episodes, which are listed when there is nothing else.
    @State private var workTypes = Self.titleTypes

    private static let titleTypes = "Movie,Series,Video"
    private static let pageSize = 42
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: appState.posterWidth(112), maximum: appState.posterWidth(170)), spacing: 13)]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    PersonAvatar(
                        url: appState.personImageURL(for: credit, maxWidth: 400)
                            ?? person.flatMap { appState.imageURL(for: $0, type: "Primary", maxWidth: 400) },
                        size: 128
                    )
                    Text(person?.name ?? credit.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 18)

                if let biography = person?.overview, !biography.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { isBiographyExpanded.toggle() }
                    } label: {
                        Text(biography)
                            .font(.subheadline)
                            .foregroundStyle(OSMTheme.textSecondary)
                            .lineSpacing(4)
                            .lineLimit(isBiographyExpanded ? nil : 5)
                            .multilineTextAlignment(.leading)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .osmGlassCard(cornerRadius: 18)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(isBiographyExpanded ? "收起简介" : "展开简介")
                    .padding(.horizontal, 18)
                }

                if !works.isEmpty {
                    Text("库里的作品 · \(totalCount)")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)

                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(works.map(appState.displayed)) { item in
                            NavigationLink(value: item) {
                                OSMPosterCard(
                                    item: item,
                                    imageURL: appState.imageURL(for: item, type: "Primary", maxWidth: 360),
                                    accent: appState.accentColor
                                )
                            }
                            .buttonStyle(.plain)
                            .osmItemMenu(item)
                            .onAppear {
                                if item.id == works.last?.id, hasMore, errorMessage == nil { Task { await loadMore() } }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }

                if isLoading {
                    ProgressView().tint(appState.accentColor)
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("作品加载失败", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") { Task { await loadMore() } }
                            .buttonStyle(.bordered)
                    }
                } else if hasLoaded, works.isEmpty {
                    ContentUnavailableView("库里还没有这个人的作品", systemImage: "film.stack")
                }
            }
            .padding(.top, 12)
            .padding(.bottom, appState.musicPlayer.currentTrack != nil ? 170 : 108)
        }
        .navigationTitle(credit.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: OSMMediaItem.self) { item in
            MediaDetailView(itemId: item.id, initialItem: item)
        }
        .task {
            // Runs again when coming back from a work: keep what is loaded.
            async let biography: Void = loadPerson()
            if !hasLoaded { await loadMore() }
            await biography
        }
        .onChange(of: appState.userStateRevision) { _, _ in
            Task { await refreshWorks() }
        }
        .onUserDataChange { change in
            works = works.map { $0.applying(change) }
        }
    }

    private func loadPerson() async {
        guard person == nil, let api = appState.api, let id = credit.rawId else { return }
        // Only adds the biography; name and portrait are already known from the credit.
        person = try? await api.fetchPerson(personId: id)
    }

    /// Updates the loaded works in place, e.g. after one was watched.
    private func refreshWorks() async {
        guard let api = appState.api, let id = credit.rawId, !works.isEmpty else { return }
        refreshID += 1
        let requestID = refreshID
        guard let page = try? await api.fetchPersonItems(
            personId: id,
            includeItemTypes: workTypes,
            limit: max(works.count, Self.pageSize)
        ), requestID == refreshID else { return }
        let isComplete = page.items.count >= page.totalRecordCount
        works = isComplete ? page.items : works.refreshed(with: page.items, reachedEnd: false)
        totalCount = page.totalRecordCount
        // The last card is already on screen, so works added meanwhile are not asked for by scrolling.
        let hadMore = hasMore
        hasMore = !isComplete
        if hasMore, !hadMore { await loadMore() }
    }

    private func loadMore() async {
        guard !isLoading, let api = appState.api, let id = credit.rawId else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            var page = try await api.fetchPersonItems(personId: id, includeItemTypes: workTypes, startIndex: works.count, limit: Self.pageSize)
            if page.totalRecordCount == 0, workTypes == Self.titleTypes {
                workTypes = "Episode"
                page = try await api.fetchPersonItems(personId: id, includeItemTypes: workTypes, limit: Self.pageSize)
            }
            let known = Set(works.map(\.id))
            works += page.items.filter { !known.contains($0.id) }
            totalCount = page.totalRecordCount
            hasMore = works.count < page.totalRecordCount && !page.items.isEmpty
            hasLoaded = true
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
