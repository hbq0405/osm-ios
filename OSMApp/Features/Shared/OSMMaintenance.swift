import OSMCore
import OSMDesignSystem
import SwiftUI

/// What is about to be deleted, for the user to confirm.
struct OSMDeletion: Equatable {
    let item: OSMMediaItem
    /// `nil` for the whole item.
    var version: OSMMediaSource?

    var message: String {
        let scope: String
        let versions = item.mediaSources ?? []
        if let version {
            scope = "「\(item.fullName)」的一个版本：\(version.name ?? version.id)。其他版本会保留"
        } else if item.type == "Series" {
            scope = "整部剧「\(item.fullName)」，包括全部季和全部分集"
        } else if item.type == "Season" {
            scope = "「\(item.fullName)」整季，包括全部分集"
        } else if versions.count > 1 {
            scope = "「\(item.fullName)」的全部 \(versions.count) 个版本：\(versions.map { $0.name ?? $0.id }.joined(separator: "、"))"
        } else {
            scope = "「\(item.fullName)」"
        }
        return "将删除\(scope)。服务器上的媒体文件可能会一并删除。"
    }
}

private extension OSMMediaItem {
    /// Episodes and seasons are called "第 1 集" and the like.
    var fullName: String {
        guard let seriesName, type == "Episode" || type == "Season" else { return name }
        return [seriesName, episodeCodeLabel, name].compactMap { $0 }.joined(separator: " ")
    }

    var supportsMaintenance: Bool {
        id.hasPrefix("item-") && ["Movie", "Series", "Season", "Episode", "Video"].contains(type)
    }
}

extension OSMAppState {
    func canRefreshMetadata(of item: OSMMediaItem) -> Bool {
        item.supportsMaintenance && (isAdmin || currentUser?.tvPermissions?.canRefreshMetadata == true)
    }

    func canDelete(_ item: OSMMediaItem) -> Bool {
        item.supportsMaintenance && (isAdmin || currentUser?.tvPermissions?.canDeleteMedia == true)
    }
}

extension View {
    /// Scanning, for administrators and libraries that can be scanned.
    func osmLibraryMenu(_ library: OSMMediaItem) -> some View {
        modifier(OSMLibraryMenuModifier(library: library))
    }

    func osmFolderMenu(_ folder: OSMMediaItem, library: OSMMediaItem) -> some View {
        modifier(OSMFolderMenuModifier(folder: folder, library: library))
    }

    /// Asks before media is refreshed or deleted. In the search sheet as well: nothing can appear over it from the root.
    func osmMaintenanceAlerts(inSearch: Bool) -> some View {
        modifier(OSMMaintenanceAlertModifier(inSearch: inSearch))
    }
}

/// The entries for refreshing and deleting an item that the account is allowed.
struct OSMMaintenanceMenuItems: View {
    @Environment(OSMAppState.self) private var appState
    let item: OSMMediaItem

    var body: some View {
        if appState.canRefreshMetadata(of: item) {
            Button {
                appState.refreshTarget = item
            } label: {
                Label("刷新元数据和图片", systemImage: "arrow.clockwise")
            }
        }
        if appState.canDelete(item) {
            Button(role: .destructive) {
                appState.requestDeletion(of: item)
            } label: {
                Label("删除媒体", systemImage: "trash")
            }
        }
    }
}

private struct OSMLibraryMenuModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    let library: OSMMediaItem

    func body(content: Content) -> some View {
        content.contextMenu {
            if appState.isAdmin, library.id.hasPrefix("library-"), ["path", "list"].contains(library.sourceType?.lowercased()) {
                Button {
                    appState.scan(library)
                } label: {
                    Label("扫描媒体库", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        }
    }
}

private struct OSMFolderMenuModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    let folder: OSMMediaItem
    let library: OSMMediaItem

    func body(content: Content) -> some View {
        content.contextMenu {
            if folder.type == "Folder", appState.isAdmin || appState.currentUser?.tvPermissions?.canRefreshMetadata == true {
                Button {
                    appState.generateCover(of: folder, in: library)
                } label: {
                    Label("生成封面", systemImage: "photo.badge.plus")
                }
            }
        }
    }
}

private struct OSMMaintenanceAlertModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    let inSearch: Bool

    private var isActive: Bool { appState.searchPresented == inSearch }

    func body(content: Content) -> some View {
        content
            .alert(
                "刷新「\(appState.refreshTarget?.name ?? "")」",
                isPresented: Binding(
                    get: { isActive && appState.refreshTarget != nil },
                    set: { if !$0 { appState.refreshTarget = nil } }
                ),
                presenting: appState.refreshTarget
            ) { item in
                ForEach(OSMMetadataRefresh.allCases, id: \.self) { action in
                    Button(action.label) { appState.refreshMetadata(of: item, action) }
                }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text((item.type == "Series" || item.type == "Season" ? "包括全部分集。" : "") + "替换会覆盖现有的内容。")
            }
            .alert(
                appState.deletion?.version == nil ? "删除媒体" : "删除这个版本",
                isPresented: Binding(
                    get: { isActive && appState.deletion != nil },
                    set: { if !$0 { appState.deletion = nil } }
                ),
                presenting: appState.deletion
            ) { deletion in
                Button("确认删除", role: .destructive) { appState.delete(deletion) }
                Button("取消", role: .cancel) {}
            } message: { deletion in
                Text(deletion.message)
            }
    }
}
