import OSMCore
import OSMDesignSystem
import SwiftUI

enum OSMPreferencesPage: Hashable {
    case overview, resumeLibraries, audio, subtitles
}

extension View {
    func osmPreferencesDestinations() -> some View {
        navigationDestination(for: OSMPreferencesPage.self) { page in
            switch page {
            case .overview:
                OSMPreferencesView()
            case .resumeLibraries:
                OSMResumeLibrariesView()
            case .audio:
                OSMTrackPriorityView(
                    title: "默认音轨", options: OSMTrackPreference.audio,
                    personal: \.audioPriority, global: \.globalAudioPriority
                ) { .audioPriority($0) }
            case .subtitles:
                OSMTrackPriorityView(
                    title: "默认字幕", options: OSMTrackPreference.subtitle,
                    personal: \.subtitlePriority, global: \.globalSubtitlePriority
                ) { .subtitlePriority($0) }
            }
        }
    }
}

/// The account's preferences on the server. Every change is saved right away.
struct OSMPreferencesView: View {
    @Environment(OSMAppState.self) private var appState
    @State private var isChangingLock = false
    @State private var isChangingRemembered = false
    @AppStorage(OSMOrientation.startsInLandscapeKey) private var startsInLandscape = true

    var body: some View {
        Group {
            if let preferences = appState.preferences {
                form(preferences)
            } else if let error = appState.preferencesError {
                ContentUnavailableView {
                    Label("偏好设置读取失败", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await appState.refreshPreferences() } }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView().tint(appState.accentColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("偏好设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await appState.refreshPreferences() }
        .task {
            guard canBeRemembered else { return }
            // An answer still on its way would undo a change made meanwhile.
            isChangingRemembered = true
            await appState.refreshRemembersAdmin()
            isChangingRemembered = false
        }
    }

    /// The server has this choice for administrators only, and never keeps a private account.
    private var canBeRemembered: Bool {
        appState.isAdmin && appState.activeAccount?.privateAccount == false
    }

    private func form(_ preferences: OSMClientPreferences) -> some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { appState.preferencesLocked },
                    set: { locked in
                        isChangingLock = true
                        Task {
                            await appState.setPreferencesLocked(locked)
                            isChangingLock = false
                        }
                    }
                )) {
                    label("锁定本机偏好", "保持这台设备现在的偏好设置，不再跟随账号变化")
                }
                .disabled(isChangingLock)
            } footer: {
                if appState.preferencesLocked {
                    Text("锁定期间不能修改偏好，关闭后恢复为账号的最新设置。占位媒体项、总集数和继续观看的媒体库由服务器决定，仍随账号变化。")
                }
            }
            .listRowBackground(OSMTheme.surface)

            Section("首页与播放") {
                Picker("卡片大小", selection: binding(preferences.cardSize) { .cardSize($0) }) {
                    ForEach(OSMCardSize.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("首页显示媒体库", isOn: binding(preferences.showHomeLibraries) { .showHomeLibraries($0) })
                Toggle("启用轮播图", isOn: binding(preferences.homeCarousel) { .homeCarousel($0) })
                Picker("片头片尾", selection: binding(preferences.skipMode) { .skipMode($0) }) {
                    ForEach(OSMSkipMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle(isOn: $startsInLandscape) {
                        label("播放视频默认横屏", "打开视频时自动转为横屏，只对这台设备生效")
                    }
                }
                Toggle(isOn: binding(preferences.prefersMusicVideoAudio) { .prefersMusicVideoAudio($0) }) {
                    label("MV 优先播放音乐原声", "音乐库中有对应歌曲时，用歌曲的声音代替 MV 自带的声音")
                }
                NavigationLink("继续观看显示的媒体库", value: OSMPreferencesPage.resumeLibraries)
            }
            .disabled(appState.preferencesLocked)
            .listRowBackground(OSMTheme.surface)

            Section {
                Toggle(isOn: binding(preferences.playback.showPlaceholderItems) { .showPlaceholderItems($0) }) {
                    label("显示占位媒体项", "榜单未入库媒体、合集缺失媒体，以及缺失或未播出的分集")
                }
                Toggle(isOn: binding(preferences.playback.hideWatchedLatest) { .hideWatchedLatest($0) }) {
                    label("最新列表隐藏已观看", "只影响首页最新媒体，不影响媒体库、继续观看和下一集")
                }
                Toggle(isOn: binding(preferences.playback.showTotalEpisodeCount) { .showTotalEpisodeCount($0) }) {
                    label("媒体库列表显示总集数", "剧集海报上的数字由未看集数改为总集数")
                }
                NavigationLink(value: OSMPreferencesPage.audio) {
                    label("默认音轨", OSMTrackPreference.audio.summary(
                        personal: preferences.playback.audioPriority,
                        global: preferences.playback.globalAudioPriority
                    ))
                }
                NavigationLink(value: OSMPreferencesPage.subtitles) {
                    label("默认字幕", OSMTrackPreference.subtitle.summary(
                        personal: preferences.playback.subtitlePriority,
                        global: preferences.playback.globalSubtitlePriority
                    ))
                }
            } header: {
                Text("媒体显示与语言")
            } footer: {
                Text("修改后立即保存到当前账号，网页和其他设备共用。")
            }
            .disabled(appState.preferencesLocked)
            .listRowBackground(OSMTheme.surface)

            if canBeRemembered {
                Section("账号") {
                    Toggle(isOn: Binding(
                        get: { appState.activeSession?.remembersAdmin == true },
                        set: { remembers in
                            isChangingRemembered = true
                            Task {
                                await appState.setRemembersAdmin(remembers)
                                isChangingRemembered = false
                            }
                        }
                    )) {
                        label("保存管理员账号", "关闭时不保存登录和密码，每次打开 App 都要输入密码。网页和其他设备共用")
                    }
                    .disabled(isChangingRemembered)
                }
                .listRowBackground(OSMTheme.surface)
            }
        }
        .osmPreferencesList()
        .refreshable { await appState.refreshPreferences() }
    }

    private func binding<Value>(
        _ value: Value,
        _ change: @escaping (Value) -> OSMPreferenceChange
    ) -> Binding<Value> {
        Binding(get: { value }, set: { appState.updatePreference(change($0)) })
    }

    private func label(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(detail)
                .font(.caption)
                .foregroundStyle(OSMTheme.textSecondary)
        }
    }
}

/// Picks and orders the preferred audio languages or subtitles.
private struct OSMTrackPriorityView: View {
    @Environment(OSMAppState.self) private var appState

    let title: String
    let options: [OSMTrackPreference]
    let personal: KeyPath<OSMClientPreferences.Playback, [String]>
    let global: KeyPath<OSMClientPreferences.Playback, [String]>
    let change: ([String]) -> OSMPreferenceChange

    private var selected: [String] { appState.preferences?.playback[keyPath: personal] ?? [] }

    var body: some View {
        List {
            Section {
                if selected.isEmpty {
                    Text(options.summary(personal: [], global: appState.preferences?.playback[keyPath: global] ?? []))
                        .foregroundStyle(OSMTheme.textSecondary)
                } else {
                    ForEach(selected, id: \.self) { Text(options.label(for: $0)) }
                        .onMove { from, to in
                            var codes = selected
                            codes.move(fromOffsets: from, toOffset: to)
                            save(codes)
                        }
                        .onDelete { offsets in
                            var codes = selected
                            codes.remove(atOffsets: offsets)
                            save(codes)
                        }
                    Button("恢复全局设置") { save([]) }
                }
            } header: {
                Text("优先顺序")
            } footer: {
                Text(selected.isEmpty ? "当前跟随服务器的全局设置，从下方添加后改用自己的顺序。" : "从上到下依次匹配，拖动可调整顺序。")
            }
            .listRowBackground(OSMTheme.surface)

            Section("可添加") {
                ForEach(options.filter { !selected.contains($0.id) }) { option in
                    Button {
                        save(selected + [option.id])
                    } label: {
                        Label(option.label, systemImage: "plus.circle.fill")
                    }
                }
            }
            .listRowBackground(OSMTheme.surface)
        }
        .environment(\.editMode, .constant(.active))
        // Rows added to a list that is already on screen get no edit controls.
        .id(selected.count)
        .osmPreferencesList()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save(_ codes: [String]) {
        appState.updatePreference(change(codes))
    }
}

/// Which libraries take part in Continue Watching.
private struct OSMResumeLibrariesView: View {
    @Environment(OSMAppState.self) private var appState

    @State private var libraries: [OSMResumeLibrary]?
    @State private var errorMessage: String?
    @State private var savingId: Int?

    var body: some View {
        List {
            Section {
                if let libraries {
                    ForEach(libraries) { library in
                        Toggle(library.name, isOn: Binding(
                            get: { library.hidden == (savingId == library.id) },
                            set: { shown in Task { await setShown(shown, library) } }
                        ))
                        .disabled(savingId != nil)
                    }
                    if libraries.isEmpty {
                        Text("没有可选择的媒体库").foregroundStyle(OSMTheme.textSecondary)
                    }
                } else if errorMessage == nil {
                    ProgressView().tint(appState.accentColor)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "wifi.exclamationmark")
                        .foregroundStyle(OSMTheme.crimson)
                    if libraries == nil {
                        Button("重试") { Task { await load() } }
                    }
                }
            } footer: {
                Text("只列出指定路径媒体库；关闭的库不出现在你的继续观看里，播放进度照常保存。")
            }
            .listRowBackground(OSMTheme.surface)
        }
        .osmPreferencesList()
        .navigationTitle("继续观看显示的媒体库")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let api = appState.api, savingId == nil else { return }
        do {
            let loaded = try await api.fetchResumeLibraries()
            guard savingId == nil else { return }
            libraries = loaded
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setShown(_ shown: Bool, _ library: OSMResumeLibrary) async {
        guard let api = appState.api, savingId == nil else { return }
        savingId = library.id
        defer { savingId = nil }
        do {
            libraries = try await api.setResumeLibrary(id: library.id, hidden: !shown)
            errorMessage = nil
            appState.homeRefreshRevision += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension View {
    /// Keeps the last rows above the floating dock.
    func osmPreferencesList() -> some View {
        scrollContentBackground(.hidden)
            .contentMargins(.bottom, 108, for: .scrollContent)
    }
}
