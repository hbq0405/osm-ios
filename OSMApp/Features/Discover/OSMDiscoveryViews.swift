import OSMCore
import OSMDesignSystem
import SwiftUI

/// Pages reached from titles found on TMDb.
enum OSMDiscoveryRoute: Hashable {
    /// `posterURL` is for titles that came from the library, which have no poster path.
    case title(OSMDiscoveryItem, posterURL: URL? = nil)
    /// `season` is `nil` for the movie or whole series.
    case resources(OSMDiscoveryItem, season: Int?)
    case library(itemId: String)
    case person(OSMDiscoveryPerson)
}

extension View {
    func osmDiscoveryDestinations() -> some View {
        navigationDestination(for: OSMDiscoveryRoute.self) { route in
            switch route {
            case .title(let item, let posterURL): OSMDiscoveryTitleView(item: item, posterURL: posterURL)
            case .resources(let item, let season): OSMCloudResourcesView(item: item, season: season)
            case .library(let itemId): MediaDetailView(itemId: itemId, initialItem: nil)
            case .person(let person): OSMDiscoveryPersonView(person: person)
            }
        }
    }
}

/// A title in a grid. Opens the library's page where there is one.
struct OSMDiscoveryCard: View {
    @Environment(OSMAppState.self) private var appState
    let item: OSMDiscoveryItem

    var body: some View {
        let item = appState.displayed(item)
        NavigationLink(value: item.state.mediaItemId.map { .library(itemId: $0) } ?? OSMDiscoveryRoute.title(item)) {
            VStack(alignment: .leading, spacing: 8) {
                OSMArtworkImage(url: appState.discoveryImageURL(item.posterPath))
                    .overlay(alignment: .topLeading) {
                        if let label = item.state.label {
                            OSMDiscoveryStateLabel(label: label, isInLibrary: item.state.isInLibrary)
                                .padding(7)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let vote = item.voteAverage {
                            Text(String(format: "%.1f", vote))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(OSMTheme.amber)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule())
                                .padding(7)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(OSMTheme.textPrimary)
                    Text(item.year.isEmpty ? item.kind.label : "\(item.kind.label) · \(item.year)")
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            NavigationLink(value: OSMDiscoveryRoute.title(item)) {
                Label("订阅与找资源", systemImage: "icloud.and.arrow.down")
            }
        }
    }
}

struct OSMDiscoveryStateLabel: View {
    @Environment(OSMAppState.self) private var appState
    let label: String
    let isInLibrary: Bool

    var body: some View {
        Text(label)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(isInLibrary ? appState.accentColor : OSMTheme.sky, in: Capsule())
    }
}

/// Popular titles with filters.
struct OSMDiscoveryBrowser: View {
    @Environment(OSMAppState.self) private var appState

    @State private var filter = OSMDiscoveryFilter()
    @State private var options: [OSMDiscoveryItem.Kind: OSMDiscoveryOptions] = [:]
    @State private var optionsError: String?
    @State private var isFiltering = false
    @State private var items: [OSMDiscoveryItem] = []
    @State private var page: OSMDiscoveryPage?
    /// What `items` were loaded with.
    @State private var loadedFilter: OSMDiscoveryFilter?
    @State private var errorMessage: String?

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: appState.posterWidth(112), maximum: appState.posterWidth(170)), spacing: 13)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("类型", selection: Binding(get: { filter.kind }, set: { filter.switchKind(to: $0) })) {
                ForEach(OSMDiscoveryItem.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            filterBar
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { OSMDiscoveryCard(item: $0) }
            }
            footer
        }
        .task(id: filter) {
            // Runs again when the page comes back.
            guard loadedFilter != filter else { return }
            page = nil
            errorMessage = nil
            await loadNextPage()
        }
        .task(id: filter.kind) { await loadOptions() }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    isFiltering = true
                } label: {
                    let count = filter.conditionCount
                    chip(count > 0 ? "筛选 · \(count)" : "筛选", icon: "line.3.horizontal.decrease", isActive: count > 0)
                }
                .buttonStyle(.plain)
                Menu {
                    Picker("排序", selection: $filter.sort) {
                        ForEach(OSMDiscoveryFilter.Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } label: {
                    chip(filter.sort.label, icon: "chevron.down", isActive: filter.sort != .popularity)
                }
                Button {
                    filter.hidesLibraryItems.toggle()
                } label: {
                    chip("隐藏已入库", icon: filter.hidesLibraryItems ? "checkmark" : nil, isActive: filter.hidesLibraryItems)
                }
                .buttonStyle(.plain)
            }
        }
        .scrollClipDisabled()
        .sheet(isPresented: $isFiltering) {
            OSMDiscoveryFilterSheet(filter: filter, options: options[filter.kind], error: optionsError, retry: loadOptions) {
                filter = $0
            }
        }
    }

    private func loadOptions() async {
        let kind = filter.kind
        guard options[kind] == nil, let api = appState.api else { return }
        optionsError = nil
        do {
            options[kind] = try await api.fetchDiscoveryOptions(kind: kind)
        } catch {
            if !Task.isCancelled { optionsError = error.localizedDescription }
        }
    }

    private func chip(_ title: String, icon: String?, isActive: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title)
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .bold)) }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(isActive ? appState.accentColor : OSMTheme.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .osmGlassPill(tint: isActive ? appState.accentColor : nil)
    }

    @ViewBuilder
    private var footer: some View {
        if let errorMessage {
            OSMDiscoveryErrorRow(message: errorMessage) { await loadNextPage() }
        } else if page?.hasMore != false {
            ProgressView().tint(appState.accentColor)
                .frame(maxWidth: .infinity, minHeight: items.isEmpty ? 240 : 60)
                .osmOnVisible(id: page?.page) { if page != nil { await loadNextPage() } }
        } else if items.isEmpty {
            ContentUnavailableView("没有符合条件的影视", systemImage: "film.stack", description: Text("换个条件试试"))
        }
    }

    private func loadNextPage() async {
        guard let api = appState.api else { return }
        let filter = filter
        errorMessage = nil
        do {
            let next = try await api.fetchDiscoveryPage(filter, page: (page?.page ?? 0) + 1)
            guard !Task.isCancelled, self.filter == filter, next.page != page?.page else { return }
            // The list on screen stays until its successor is here.
            let isFirst = loadedFilter != filter || page == nil
            let known = Set(isFirst ? [] : items.map(\.id))
            let new = next.items.filter { !known.contains($0.id) }
            appState.didLoad(new)
            OSMImagePipeline.prefetch(new.map { appState.discoveryImageURL($0.posterPath) })
            items = isFirst ? new : items + new
            page = next
            loadedFilter = filter
        } catch {
            guard !Task.isCancelled, self.filter == filter else { return }
            // Nothing on screen may belong to other filters than those chosen.
            if page == nil { items = [] }
            errorMessage = error.localizedDescription
        }
    }
}

/// Changes nothing until it is confirmed, so choosing several conditions asks the server once.
private struct OSMDiscoveryFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var filter: OSMDiscoveryFilter
    /// `nil` while they are loading.
    let options: OSMDiscoveryOptions?
    let error: String?
    let retry: () async -> Void
    let apply: (OSMDiscoveryFilter) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let options {
                        picker("风格", options.genres, $filter.genre)
                        picker("地区", options.countries, $filter.country)
                        picker("语言", options.languages, $filter.language)
                    } else if let error {
                        OSMDiscoveryErrorRow(message: error, retry: retry)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    Picker("年代", selection: $filter.period) {
                        Text("全部").tag(OSMDiscoveryPeriod?.none)
                        ForEach(OSMDiscoveryPeriod.choices(currentYear: Calendar(identifier: .gregorian).component(.year, from: .now))) {
                            Text($0.label).tag(OSMDiscoveryPeriod?.some($0))
                        }
                    }
                    Picker("评分", selection: $filter.minimumRating) {
                        Text("全部").tag(Int?.none)
                        ForEach([6, 7, 8, 9], id: \.self) { Text("\($0) 分以上").tag(Int?.some($0)) }
                    }
                    if let options {
                        picker("分级", options.certifications, $filter.certification)
                        picker(filter.kind == .movie ? "工作室" : "播出平台", options.studios, $filter.studio)
                    }
                }
                .pickerStyle(.navigationLink)
                Section {
                    Button("清除全部条件", role: .destructive) { filter.clearConditions() }
                        .disabled(filter.conditionCount == 0)
                }
            }
            .navigationTitle("筛选\(filter.kind.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        apply(filter)
                        dismiss()
                    }
                }
            }
        }
        // Loading may have failed before the page was opened.
        .task { await retry() }
    }

    @ViewBuilder
    private func picker(
        _ title: String, _ options: [OSMDiscoveryOption], _ selection: Binding<OSMDiscoveryOption?>
    ) -> some View {
        if !options.isEmpty {
            Picker(title, selection: selection) {
                Text("全部").tag(OSMDiscoveryOption?.none)
                ForEach(options) { Text($0.label).tag(OSMDiscoveryOption?.some($0)) }
            }
        }
    }
}

struct OSMDiscoveryErrorRow: View {
    let message: String
    let retry: () async -> Void
    @State private var isRetrying = false

    var body: some View {
        HStack(spacing: 12) {
            Label(message, systemImage: "wifi.exclamationmark")
                .font(.footnote)
                .foregroundStyle(OSMTheme.textSecondary)
            Spacer(minLength: 0)
            Button("重试") {
                isRetrying = true
                Task {
                    await retry()
                    isRetrying = false
                }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isRetrying)
        }
    }
}

extension View {
    /// Runs `action` when the view scrolls near the screen, and again for every new `id` while it is there.
    /// Unlike in a lazy container, `onAppear` would run at once here.
    func osmOnVisible(id: some Hashable, action: @escaping () async -> Void) -> some View {
        modifier(OSMOnVisibleModifier(id: AnyHashable(id), action: action))
    }
}

private struct OSMOnVisibleModifier: ViewModifier {
    let id: AnyHashable
    let action: () async -> Void
    @State private var isVisible = false

    private struct Trigger: Hashable {
        let id: AnyHashable
        let isVisible: Bool
    }

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    let isNear = proxy.bounds(of: .scrollView).map { $0.maxY > -$0.height } ?? true
                    Color.clear.onChange(of: isNear, initial: true) { _, isNear in isVisible = isNear }
                }
            }
            .task(id: Trigger(id: id, isVisible: isVisible)) {
                if isVisible { await action() }
            }
    }
}

/// A title that can be subscribed to, for series season by season.
private struct OSMDiscoveryTitleView: View {
    @Environment(OSMAppState.self) private var appState
    let item: OSMDiscoveryItem
    let posterURL: URL?

    @State private var series: OSMDiscoverySeries?
    @State private var seasons: [OSMDiscoverySeason] = []
    @State private var seriesError: String?
    @State private var credits: OSMDiscoveryCredits?
    @State private var creditsError: String?
    @State private var confirmation: Subscription?
    @State private var isSubscribing = false
    @State private var failure: String?

    private enum Subscription {
        case movie
        case seasons([OSMDiscoverySeason])
    }

    private var shownItem: OSMDiscoveryItem { appState.displayed(item) }
    private var missingSeasons: [OSMDiscoverySeason] { seasons.filter(\.state.isMissing) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                actions
                castRow
                if item.kind == .series { seasonList }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
            .background(alignment: .top) { backdrop }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: appState.discoveryRevision) {
            if item.kind == .series { await loadSeries() }
        }
        .task { if credits == nil { await loadCredits() } }
        .alert("确认订阅", isPresented: isPresented($confirmation), presenting: confirmation) { subscription in
            Button("订阅") { Task { await subscribe(subscription) } }
            Button("取消", role: .cancel) {}
        } message: { subscription in
            switch subscription {
            case .movie:
                Text("订阅《\(item.title)》，服务器会按订阅规则自动获取资源。")
            case .seasons(let seasons):
                Text("订阅《\(item.title)》\(seasons.map { "第 \($0.number) 季" }.joined(separator: "、"))，服务器会按订阅规则自动获取资源。")
            }
        }
        .alert("订阅失败", isPresented: isPresented($failure), presenting: failure) { _ in
            Button("知道了", role: .cancel) {}
        } message: { Text($0) }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            let posterPath = item.posterPath.isEmpty ? series?.posterPath ?? "" : item.posterPath
            OSMArtworkImage(url: posterURL ?? appState.discoveryImageURL(posterPath))
                .frame(width: 120)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                HStack(spacing: 8) {
                    Text(item.year.isEmpty ? item.kind.label : "\(item.kind.label) · \(item.year)")
                        .foregroundStyle(OSMTheme.textSecondary)
                    if let vote = item.voteAverage {
                        Text(String(format: "TMDb %.1f", vote)).foregroundStyle(OSMTheme.amber)
                    }
                }
                .font(.caption.weight(.medium))
                if let label = shownItem.state.label {
                    OSMDiscoveryStateLabel(label: label, isInLibrary: shownItem.state.isInLibrary)
                }
                if let overview = [item.overview, series?.overview, credits?.overview].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    Text(overview)
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .lineLimit(8)
                }
            }
        }
    }

    /// Lies behind the page and under the navigation bar, so nothing moves when it arrives.
    private var backdrop: some View {
        OSMRemoteImage(url: appState.discoveryImageURL(credits?.backdropPath ?? "", tmdbSize: "w1280", maxWidth: 1280)) { phase in
            if case .success(let image) = phase {
                Color.clear.overlay { image.resizable().scaledToFill() }.clipped()
            } else {
                Color.clear
            }
        }
        .opacity(0.45)
        .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
        .frame(height: 400)
        .offset(y: -120)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var castRow: some View {
        if let creditsError {
            OSMDiscoveryErrorRow(message: "演员加载失败：\(creditsError)", retry: loadCredits)
        } else if credits?.cast.isEmpty != true {
            VStack(alignment: .leading, spacing: 12) {
                Text("演员")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(credits?.cast ?? []) { person in
                            NavigationLink(value: OSMDiscoveryRoute.person(person)) {
                                VStack(spacing: 6) {
                                    PersonAvatar(url: appState.discoveryImageURL(person.profilePath, tmdbSize: "w185", maxWidth: 180), size: 68)
                                    Text(person.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                    Text(person.character)
                                        .font(.caption2)
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                                .lineLimit(1)
                                .frame(width: 78)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollClipDisabled()
                // The same height before the names are here, so the seasons below stay where they are.
                .frame(height: 112, alignment: .top)
                .overlay { if credits == nil { ProgressView().tint(appState.accentColor) } }
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            // Opened from the library's page, going back leads there.
            if posterURL == nil, let itemId = shownItem.state.mediaItemId {
                NavigationLink(value: OSMDiscoveryRoute.library(itemId: itemId)) {
                    actionLabel("在媒体库中打开", icon: "play.rectangle.fill", isProminent: true)
                }
            }
            HStack(spacing: 10) {
                if item.kind == .movie, !shownItem.state.isInLibrary {
                    Button {
                        confirmation = .movie
                    } label: {
                        let isMissing = shownItem.state.isMissing
                        actionLabel(isMissing ? "订阅" : shownItem.state.label ?? "", icon: isMissing ? "plus" : "checkmark", isProminent: isMissing)
                    }
                    .disabled(isSubscribing || !shownItem.state.isMissing)
                }
                NavigationLink(value: OSMDiscoveryRoute.resources(item, season: nil)) {
                    actionLabel(item.kind == .movie ? "找资源" : "找全剧资源", icon: "icloud.and.arrow.down", isProminent: false)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(_ title: String, icon: String, isProminent: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(isProminent ? .black : OSMTheme.textPrimary)
            // The icons differ in height.
            .frame(maxWidth: .infinity, minHeight: 22)
            .padding(.vertical, 13)
            .background { if isProminent { Capsule().fill(appState.accentColor) } }
            .osmGlassPill()
            .contentShape(Capsule())
    }

    @ViewBuilder
    private var seasonList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("季度")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                Spacer()
                if missingSeasons.count > 1 {
                    Button("订阅全部缺失季") { confirmation = .seasons(missingSeasons) }
                        .font(.subheadline.weight(.semibold))
                        .disabled(isSubscribing)
                }
            }
            if let seriesError {
                OSMDiscoveryErrorRow(message: seriesError, retry: loadSeries)
            } else if series == nil {
                ProgressView().tint(appState.accentColor).frame(maxWidth: .infinity, minHeight: 120)
            } else if seasons.isEmpty {
                Text("暂无可订阅的季度").font(.subheadline).foregroundStyle(OSMTheme.textSecondary)
            }
            ForEach(seasons) { seasonRow($0) }
        }
    }

    private func seasonRow(_ season: OSMDiscoverySeason) -> some View {
        HStack(spacing: 12) {
            OSMArtworkImage(url: appState.discoveryImageURL(season.posterPath, tmdbSize: "w185", maxWidth: 180), cornerRadius: 8).frame(width: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(season.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .lineLimit(1)
                Text("\(season.episodeCount.map(String.init) ?? "?") 集 · \(season.airDate.isEmpty ? "日期待定" : season.airDate)")
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
                if let label = season.state.label {
                    OSMDiscoveryStateLabel(label: label, isInLibrary: season.state.isInLibrary)
                }
            }
            Spacer(minLength: 0)
            if season.state.isMissing {
                Button("订阅") { confirmation = .seasons([season]) }
                    .buttonStyle(.bordered)
                    .disabled(isSubscribing)
                    .accessibilityLabel("订阅第 \(season.number) 季")
            }
            NavigationLink(value: OSMDiscoveryRoute.resources(item, season: season.number)) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                    .frame(width: 38, height: 38)
                    .osmGlassPill()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("找第 \(season.number) 季的资源")
        }
        .padding(12)
        .osmGlassCard(cornerRadius: 16)
    }

    private func loadSeries() async {
        guard let api = appState.api else { return }
        do {
            let loaded = try await api.fetchDiscoverySeries(tmdbId: item.tmdbId)
            guard !Task.isCancelled else { return }
            series = loaded
            seasons = loaded.seasons
            seriesError = nil
        } catch {
            if !Task.isCancelled, series == nil { seriesError = error.localizedDescription }
        }
    }

    private func loadCredits() async {
        guard let api = appState.api else { return }
        do {
            credits = try await api.fetchDiscoveryCredits(of: item)
            creditsError = nil
        } catch {
            if !Task.isCancelled { creditsError = error.localizedDescription }
        }
    }

    private func subscribe(_ subscription: Subscription) async {
        guard let api = appState.api, let sessionID = appState.sessionID, !isSubscribing else { return }
        isSubscribing = true
        defer { isSubscribing = false }
        // One after the other, so it is clear which have been accepted.
        var done = 0
        do {
            switch subscription {
            case .movie:
                try await api.subscribe(to: item)
                guard appState.sessionID == sessionID else { return }
                appState.didSubscribe(to: item)
            case .seasons(let chosen):
                for season in chosen {
                    try await api.subscribe(to: item, season: season)
                    guard appState.sessionID == sessionID else { return }
                    done += 1
                    if let index = seasons.firstIndex(where: { $0.id == season.id }) { seasons[index].state.status = .wanted }
                    appState.didSubscribe(to: item)
                }
            }
        } catch {
            failure = error.localizedDescription + (done > 0 ? "（前 \(done) 季已提交）" : "")
        }
    }
}

/// Somebody of the cast and what else TMDb knows them from.
private struct OSMDiscoveryPersonView: View {
    @Environment(OSMAppState.self) private var appState
    let person: OSMDiscoveryPerson

    @State private var loaded: OSMDiscoveryPersonWorks?
    @State private var errorMessage: String?
    @State private var isBiographyExpanded = false

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: appState.posterWidth(112), maximum: appState.posterWidth(170)), spacing: 13)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    let path = person.profilePath.isEmpty ? loaded?.profilePath ?? "" : person.profilePath
                    PersonAvatar(url: appState.discoveryImageURL(path, tmdbSize: "h632", maxWidth: 360), size: 96)
                    Text(person.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)
                }
                if let biography = loaded?.biography, !biography.isEmpty {
                    Text(biography)
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .lineLimit(isBiographyExpanded ? nil : 5)
                        .onTapGesture { withAnimation { isBiographyExpanded.toggle() } }
                }
                if let errorMessage {
                    OSMDiscoveryErrorRow(message: errorMessage, retry: load)
                } else if let loaded {
                    if loaded.works.isEmpty {
                        ContentUnavailableView("没有找到作品", systemImage: "film.stack")
                    }
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(loaded.works) { OSMDiscoveryCard(item: $0) }
                    }
                } else {
                    ProgressView().tint(appState.accentColor).frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
        }
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { if loaded == nil { await load() } }
    }

    private func load() async {
        guard let api = appState.api else { return }
        do {
            let found = try await api.fetchDiscoveryWorks(personId: person.id)
            appState.didLoad(found.works)
            loaded = found
            errorMessage = nil
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}

/// For alerts about a value that is `nil` while there is nothing to say.
@MainActor
func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}
