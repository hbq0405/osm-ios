import OSMCore
import OSMDesignSystem
import SwiftUI

@main
struct OSMiOSApp: App {
    @State private var appState = OSMAppState()

    var body: some Scene {
        WindowGroup {
            OSMRootContainerView()
                .environment(appState)
                .preferredColorScheme(.dark)
                .tint(appState.accentColor)
                .task {
                    await appState.bootstrap()
                }
        }
    }
}

struct OSMRootContainerView: View {
    @Environment(OSMAppState.self) private var appState

    var body: some View {
        ZStack {
            OSMAmbientBackdrop(accent: appState.accentColor, pureBlack: appState.pureBlackMode)

            if appState.isBootstrapping {
                VStack(spacing: 14) {
                    OSMBrandReelIcon(size: 56, tint: appState.accentColor)
                    ProgressView()
                        .tint(appState.accentColor)
                    Text("正在连接 OSM 媒体中心…")
                        .font(.subheadline)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
            } else if appState.isLoggedIn {
                OSMMainShellView()
                    .id(appState.sessionID)
            } else {
                LoginView()
            }
        }
        .fullScreenCover(item: Binding(
            get: { appState.activePlayback },
            set: { appState.activePlayback = $0 }
        )) { launch in
            OSMFullScreenPlayerView(launch: launch)
                .id(launch.id)
                .environment(appState)
        }
        .sheet(isPresented: Binding(
            get: { appState.searchPresented },
            set: { appState.searchPresented = $0 }
        )) {
            GlobalSearchSheet()
                .id(appState.sessionID)
                .environment(appState)
        }
        .sheet(item: Binding(
            get: { appState.activeWebBridge },
            set: { appState.activeWebBridge = $0 }
        )) { dest in
            OSMWebBridgeSheet(destination: dest)
                .id("\(appState.sessionID?.uuidString ?? "none")-\(dest.id.uuidString)")
                .environment(appState)
        }
        .sheet(isPresented: Binding(
            get: { appState.musicPlayerSheetPresented },
            set: { appState.musicPlayerSheetPresented = $0 }
        )) {
            OSMMusicNowPlayingSheet()
                .environment(appState)
        }
        .sheet(isPresented: Binding(
            get: { appState.accountSwitcherPresented },
            set: { appState.accountSwitcherPresented = $0 }
        )) {
            OSMServerAccountSwitcherSheet()
                .environment(appState)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: Binding(
            get: { appState.addAccountSheetPresented },
            set: { appState.addAccountSheetPresented = $0 }
        )) {
            NavigationStack {
                LoginView(
                    initialServerURL: appState.addAccountModalServerURL,
                    initialUsername: appState.addAccountModalUsername,
                    isModalSheet: true
                )
                .environment(appState)
            }
        }
    }
}

/// Adaptive shell:
/// - **iPhone**: MoviePilot-inspired 4+1 Floating Liquid Glass bottom dock + standalone Search pill
/// - **iPad**: Native `NavigationSplitView` sidebar workbench + top search toolbar
struct OSMMainShellView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            iPadSplitShell
        } else {
            iPhoneFloatingDockShell
        }
    }

    private var iPadSplitShell: some View {
        NavigationSplitView {
            List(appState.visibleTabs, selection: Binding<OSMRootTab?>(
                get: { appState.selectedTab },
                set: { if let v = $0 { appState.selectedTab = v } }
            )) { tab in
                Label(tab.title, systemImage: tab.icon)
                    .tag(tab)
            }
            .navigationTitle(appState.activeAccount?.serverName ?? "OSM")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        appState.searchPresented = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                }
            }
        } detail: {
            ZStack(alignment: .bottom) {
                tabContent(for: appState.selectedTab)
                if appState.musicPlayer.currentTrack != nil {
                    OSMMiniMusicBar()
                        .padding(.horizontal, 24)
                        .padding(.bottom, 14)
                }
            }
        }
    }

    private var iPhoneFloatingDockShell: some View {
        ZStack(alignment: .bottom) {
            tabContent(for: appState.selectedTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 10) {
                if appState.musicPlayer.currentTrack != nil {
                    OSMMiniMusicBar()
                }

                // Signature 4+1 Floating Liquid Glass Dock
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(appState.visibleTabs) { tab in
                            let isSelected = appState.selectedTab == tab
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                    appState.selectedTab = tab
                                }
                            } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: tab.icon)
                                        .font(.system(size: 18, weight: isSelected ? .semibold : .regular))
                                    Text(tab.title)
                                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                }
                                .foregroundStyle(isSelected ? appState.accentColor : OSMTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background {
                                    if isSelected {
                                        Capsule(style: .continuous)
                                            .fill(appState.accentColor.opacity(0.18))
                                            .overlay {
                                                Capsule(style: .continuous)
                                                    .strokeBorder(appState.accentColor.opacity(0.35), lineWidth: 0.6)
                                            }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .osmGlassPill()
                    .shadow(color: .black.opacity(0.42), radius: 18, y: 8)

                    // "+1" Standalone Circular Glass Search Button
                    Button {
                        appState.searchPresented = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(OSMTheme.textPrimary)
                            .frame(width: 54, height: 54)
                            .osmGlassPill(tint: appState.accentColor)
                            .shadow(color: .black.opacity(0.42), radius: 18, y: 8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("搜索")
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func tabContent(for tab: OSMRootTab) -> some View {
        switch tab {
        case .home:
            NavigationStack { HomeView() }
        case .library:
            NavigationStack { LibraryOverviewView() }
        case .discover:
            NavigationStack { DiscoverHubView() }
        case .manage:
            NavigationStack { ManageAndProfileView() }
        }
    }
}
