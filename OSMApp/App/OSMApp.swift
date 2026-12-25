import OSMCore
import OSMDesignSystem
import SwiftUI

@main
struct OSMiOSApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: OSMAppDelegate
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
    @Environment(\.scenePhase) private var scenePhase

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
                    .osmActionNotice()
                    .osmMaintenanceAlerts(inSearch: false)
                    .id(appState.sessionID)
            } else {
                LoginView()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            appState.appDidChangeForeground(phase != .background)
            if phase == .active { Task { await appState.refreshPreferences() } }
            // Also `.inactive`: the app switcher or a notification does not leave the foreground.
            appState.ingestMonitor.setForeground(phase != .background)
        }
        .osmPlayerCover(inSearch: false)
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

extension View {
    /// Presents the player from the search sheet while that is open: presenting it from the root
    /// would tear the sheet down and lose the results and pages opened in it.
    func osmPlayerCover(inSearch: Bool) -> some View {
        modifier(OSMPlayerCoverModifier(inSearch: inSearch))
    }
}

private struct OSMPlayerCoverModifier: ViewModifier {
    @Environment(OSMAppState.self) private var appState
    let inSearch: Bool

    func body(content: Content) -> some View {
        content.fullScreenCover(item: Binding(
            get: { appState.searchPresented == inSearch ? appState.activePlayback : nil },
            set: { appState.activePlayback = $0 }
        )) { playback in
            OSMFullScreenPlayerView(playback: playback)
                // Started from a search result's menu while the keyboard is up, the controls would stay raised.
                .ignoresSafeArea(.keyboard)
                .id(playback.id)
                .environment(appState)
        }
    }
}

/// Adaptive shell:
/// - **iPhone**: MoviePilot-inspired 4+1 Floating Liquid Glass bottom dock + standalone Search pill
/// - **iPad**: Native `NavigationSplitView` sidebar workbench + top search toolbar
struct OSMMainShellView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var visitedTabs: Set<OSMRootTab> = []

    var body: some View {
        // Large iPhones are horizontally regular in landscape too; switching shells there would drop
        // every tab's state each time a video is played in landscape.
        if sizeClass == .regular && verticalSizeClass == .regular {
            iPadSplitShell
        } else {
            iPhoneFloatingDockShell
        }
    }

    /// Keeps one split view alive per visited tab. A `TabView` does not work here: inside the detail column
    /// it loses the navigation path, and around the split views it breaks their safe area.
    private var iPadSplitShell: some View {
        ZStack {
            ForEach(appState.visibleTabs) { tab in
                let isSelected = appState.selectedTab == tab
                if isSelected || visitedTabs.contains(tab) {
                    splitView(for: tab)
                        .opacity(isSelected ? 1 : 0)
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                }
            }
        }
        .onChange(of: appState.selectedTab, initial: true) { _, tab in
            visitedTabs.insert(tab)
        }
    }

    private func splitView(for tab: OSMRootTab) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(appState.visibleTabs, selection: Binding<OSMRootTab?>(
                get: { tab },
                set: { if let v = $0 { appState.selectedTab = v } }
            )) { row in
                Label(row.title, systemImage: row.icon)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .tag(row)
                    // The list does not report a tap on the row that is selected already, and none at all under a gesture.
                    .onTapGesture {
                        if row == tab { appState.select(tab) } else { appState.selectedTab = row }
                    }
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
                tabContent(for: tab)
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
            persistentTabs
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
                                    appState.select(tab)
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

    /// Keeps every visited tab alive (navigation path, scroll position, loaded items). The system tab bar
    /// stays hidden in favor of the floating dock.
    private var persistentTabs: some View {
        TabView(selection: Binding(
            get: { appState.selectedTab },
            set: { appState.selectedTab = $0 }
        )) {
            ForEach(appState.visibleTabs) { tab in
                tabContent(for: tab)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(tab)
            }
        }
    }

    private func tabContent(for tab: OSMRootTab) -> some View {
        NavigationStack(path: Binding(
            get: { appState.tabPaths[tab] ?? NavigationPath() },
            set: { appState.tabPaths[tab] = $0 }
        )) {
            switch tab {
            case .home: HomeView()
            case .library: LibraryOverviewView()
            case .discover: DiscoverHubView()
            case .manage: ManageAndProfileView()
            }
        }
    }
}
