import OSMCore
import OSMDesignSystem
import SwiftUI

/// Puts a song into playlists and takes it out of them again.
struct OSMPlaylistPickerSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let track: OSMMediaItem

    @State private var playlists: [OSMMusicGroup]?
    /// The playlists the song is in, by key.
    @State private var included: Set<String> = []
    @State private var changing: Set<String> = []
    @State private var errorMessage: String?
    @State private var isNamingPlaylist = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        isNamingPlaylist = true
                    } label: {
                        Label("新建歌单", systemImage: "plus")
                    }
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(OSMTheme.crimson)
                    }
                }
                .listRowBackground(OSMTheme.surface)
                if let playlists {
                    Section {
                        ForEach(playlists) { row($0) }
                    }
                    .listRowBackground(OSMTheme.surface)
                } else if errorMessage == nil {
                    ProgressView().frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("保存「\(track.name)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .osmNewPlaylistAlert(isPresented: $isNamingPlaylist) { playlist in
                if playlists?.contains(where: { $0.key == playlist.key }) != true {
                    playlists = (playlists ?? []) + [playlist]
                }
                if !included.contains(playlist.key) { toggle(playlist) }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
    }

    private func row(_ playlist: OSMMusicGroup) -> some View {
        Button {
            toggle(playlist)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .foregroundStyle(OSMTheme.textPrimary)
                        .lineLimit(1)
                    if !playlist.isOwner, let owner = playlist.ownerName {
                        Text("\(owner) 分享")
                            .font(.caption)
                            .foregroundStyle(OSMTheme.textSecondary)
                    }
                }
                Spacer()
                if changing.contains(playlist.key) {
                    ProgressView()
                } else if included.contains(playlist.key) {
                    Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(changing.contains(playlist.key))
        .accessibilityAddTraits(included.contains(playlist.key) ? .isSelected : [])
    }

    private func load() async {
        guard let api = appState.api else { return }
        do {
            let loaded = try await api.fetchMusicPlaylists(itemId: track.id)
            playlists = loaded
            included = Set(loaded.filter { $0.included == true }.map(\.key))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggle(_ playlist: OSMMusicGroup) {
        let adds = !included.contains(playlist.key)
        changing.insert(playlist.key)
        errorMessage = nil
        Task {
            defer { changing.remove(playlist.key) }
            do {
                try await appState.setMusicPlaylist(playlist, contains: track, adds)
                if adds { included.insert(playlist.key) } else { included.remove(playlist.key) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

extension View {
    /// Asks for a name and creates a playlist. The server hands out the existing one if there is one of that name.
    func osmNewPlaylistAlert(isPresented: Binding<Bool>, onCreated: @escaping (OSMMusicGroup) -> Void = { _ in }) -> some View {
        modifier(OSMNewPlaylistAlert(isPresented: isPresented, onCreated: onCreated))
    }
}

private struct OSMNewPlaylistAlert: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    @Binding var isPresented: Bool
    let onCreated: (OSMMusicGroup) -> Void

    @State private var name = ""
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .alert("新建歌单", isPresented: $isPresented) {
                TextField("歌单名称", text: $name)
                Button("取消", role: .cancel) { name = "" }
                Button("创建") { create() }
            }
            .alert("没有创建成功", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好") {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func create() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                onCreated(try await appState.createMusicPlaylist(name: name))
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
