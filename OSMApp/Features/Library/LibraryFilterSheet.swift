import OSMCore
import OSMDesignSystem
import SwiftUI

/// What the server offers to filter a library by. `nil` until loaded.
struct LibraryFilterOptions {
    var facets: OSMLibraryFacets?
    var years: [String]?
}

/// Picks genres, tags and years; every tap applies at once.
struct LibraryFilterSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let library: OSMMediaItem
    @Binding var filter: OSMLibraryFilter
    /// Kept by the library page, so that opening the sheet again is instant.
    @Binding var options: LibraryFilterOptions

    @State private var isLoading = true
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 88, maximum: 180), spacing: 10)]

    var body: some View {
        let genres = choices(options.facets?.genres, selected: filter.genres)
        let tags = choices(options.facets?.tags, selected: filter.tags)
        let years = choices(options.years, selected: filter.years)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    section("类型", genres, \.genres)
                    section("标签", tags, \.tags)
                    section("年份", years, \.years)

                    if isLoading {
                        ProgressView().tint(appState.accentColor)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    } else if let errorMessage {
                        VStack(spacing: 10) {
                            Label("筛选项加载失败：\(errorMessage)", systemImage: "wifi.exclamationmark")
                                .font(.footnote)
                                .foregroundStyle(OSMTheme.crimson)
                            Button("重试") { Task { await load() } }
                                .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                    } else if genres.isEmpty && tags.isEmpty && years.isEmpty {
                        ContentUnavailableView("这个媒体库没有可用的筛选项", systemImage: "line.3.horizontal.decrease.circle")
                            .padding(.top, 24)
                    }
                }
                .padding(18)
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("清除") { filter = OSMLibraryFilter() }
                        .disabled(filter.activeCount == 0)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task { await load() }
    }

    /// A remembered value the server no longer lists stays visible, so that it can be switched off.
    private func choices(_ offered: [String]?, selected: Set<String>) -> [String] {
        let offered = offered ?? []
        return selected.subtracting(offered).sorted() + offered
    }

    @ViewBuilder
    private func section(_ title: String, _ values: [String], _ keyPath: WritableKeyPath<OSMLibraryFilter, Set<String>>) -> some View {
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(OSMTheme.textPrimary)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(values, id: \.self) { value in
                        let isOn = filter[keyPath: keyPath].contains(value)
                        Button {
                            if isOn {
                                filter[keyPath: keyPath].remove(value)
                            } else {
                                filter[keyPath: keyPath].insert(value)
                            }
                        } label: {
                            Text(value)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity)
                                .libraryFilterChip(isOn: isOn, accent: appState.accentColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
            }
        }
    }

    /// Years come from a slower request, so genres and tags do not wait for them.
    private func load() async {
        guard let api = appState.api else { return }
        isLoading = true
        errorMessage = nil
        async let facetsFailure = loadFacets(api)
        async let yearsFailure = loadYears(api)
        let failure = await [facetsFailure, yearsFailure].compactMap { $0 }.first
        guard !Task.isCancelled else { return }
        errorMessage = failure
        isLoading = false
    }

    private func loadFacets(_ api: OSMAPIClient) async -> String? {
        guard options.facets == nil else { return nil }
        do {
            options.facets = try await api.fetchLibraryFacets(parentId: library.id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func loadYears(_ api: OSMAPIClient) async -> String? {
        guard options.years == nil else { return nil }
        do {
            options.years = try await api.fetchLibraryYears(parentId: library.id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

extension View {
    func libraryFilterChip(isOn: Bool, accent: Color) -> some View {
        font(.caption.weight(.semibold))
            .foregroundStyle(isOn ? .black : OSMTheme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if isOn {
                    Capsule().fill(accent)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
    }
}
