import OSMCore
import OSMDesignSystem
import SwiftUI

extension View {
    /// Shared long-press menu for posters and episodes. Only actions valid for the item's type are shown.
    func osmItemMenu(_ item: OSMMediaItem, inResume: Bool = false) -> some View {
        modifier(OSMItemMenuModifier(item: item, inResume: inResume))
    }

    /// Merges server-confirmed played / favorite / resume changes into the items a screen already loaded.
    func onUserDataChange(_ apply: @escaping (OSMUserDataChange) -> Void) -> some View {
        modifier(OSMUserDataChangeModifier(apply: apply))
    }

    /// Transient notice for actions that failed and were rolled back.
    func osmActionNotice() -> some View {
        modifier(OSMActionNoticeModifier())
    }
}

private struct OSMItemMenuModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    let item: OSMMediaItem
    let inResume: Bool

    func body(content: Content) -> some View {
        content.contextMenu {
            let item = appState.displayed(item)
            if item.isPlayable || (item.supportsPlayedState && (item.type == "Series" || item.type == "Season")) {
                Button {
                    appState.playNext(of: item)
                } label: {
                    Label("播放", systemImage: "play.fill")
                }
            }
            if item.isPlayable, item.type != "Audio", item.resumePositionSeconds >= 1 {
                Button {
                    appState.play(item: item, startFromBeginning: true)
                } label: {
                    Label("从头播放", systemImage: "arrow.counterclockwise")
                }
            }
            if item.type != "Audio" {
                NavigationLink(value: item) {
                    Label("查看详情", systemImage: "info.circle")
                }
            }
            if item.supportsPlayedState {
                let played = item.userData?.played == true
                Button {
                    appState.updateUserData(of: item, .played(!played))
                } label: {
                    Label(played ? "标记未看" : "标记已看", systemImage: played ? "circle" : "checkmark.circle")
                }
            }
            if item.supportsFavorite {
                let isFavorite = item.userData?.isFavorite == true
                Button {
                    appState.updateUserData(of: item, .favorite(!isFavorite))
                } label: {
                    Label(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "heart.slash" : "heart")
                }
            }
            if inResume {
                Button(role: .destructive) {
                    appState.updateUserData(of: item, .hiddenFromResume)
                } label: {
                    Label("从继续观看移除", systemImage: "minus.circle")
                }
            }
        }
    }
}

private struct OSMUserDataChangeModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    let apply: (OSMUserDataChange) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: appState.userDataChanges.count) { old, new in
            guard old < new else { return }
            appState.userDataChanges[old..<new].forEach(apply)
        }
    }
}

private struct OSMActionNoticeModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let notice = appState.actionNotice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(OSMTheme.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .osmGlassCard(cornerRadius: 16, tint: OSMTheme.crimson)
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .onTapGesture { appState.actionNotice = nil }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: appState.actionNotice)
            .task(id: appState.actionNotice) {
                guard appState.actionNotice != nil else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { appState.actionNotice = nil }
            }
    }
}
