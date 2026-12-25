import OSMCore
import OSMDesignSystem
import SwiftUI

struct ManageAndProfileView: View {
    @Environment(OSMAppState.self) private var appState

    @State private var resourceUsage: OSMSystemResourceUsage?
    @State private var subscriptionOverview: OSMSubscriptionOverview?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Identity Glass Card (MoviePilot Dashboard inspired, OSM Emerald styled)
                identityCard

                // Admin Bento Telemetry Dashboard
                if appState.isAdmin {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("服务态势")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(OSMTheme.textPrimary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            OSMBentoMetricCard(
                                title: "容器 CPU",
                                value: resourceUsage?.cpuPercent.map { String(format: "%.1f%%", $0) } ?? "--",
                                subtitle: "实时负载",
                                icon: "cpu",
                                tint: appState.accentColor
                            )
                            OSMBentoMetricCard(
                                title: "内存占用",
                                value: resourceUsage?.memoryUsedBytes.map(formatBytes) ?? "--",
                                subtitle: resourceUsage?.memoryPercent.map { String(format: "%.0f%% 已用", $0) },
                                icon: "memorychip",
                                tint: OSMTheme.sky
                            )
                            OSMBentoMetricCard(
                                title: "在追 / 洗版",
                                value: subscriptionOverview.map { "\($0.resolvingCount) / \($0.washingCount)" } ?? "--",
                                subtitle: subscriptionOverview.map { "总计 \($0.totalCount) 项" },
                                icon: "heart.text.square",
                                tint: OSMTheme.amber
                            )
                            OSMBentoMetricCard(
                                title: "连续在线",
                                value: resourceUsage?.uptimeSeconds.map(formatUptime) ?? "--",
                                subtitle: "OSM 服务正常",
                                icon: "bolt.shield",
                                tint: OSMTheme.emerald
                            )
                        }
                    }

                    // High-frequency Admin Shortcuts (Authenticated WebView Bridge for low-freq heavy forms)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("管理工作台")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(OSMTheme.textPrimary)

                        adminRow(title: "订阅中心（追更 / 洗版）", icon: "heart.fill", tint: OSMTheme.crimson, path: "/subscriptions")
                        adminRow(title: "任务中心 & 自动化", icon: "wrench.and.screwdriver.fill", tint: appState.accentColor, path: "/tasks")
                        adminRow(title: "正在播放会话", icon: "play.tv.fill", tint: OSMTheme.sky, path: "/playing")
                        adminRow(title: "整理记录", icon: "folder.badge.gearshape", tint: OSMTheme.amber, path: "/organize-records")
                        adminRow(title: "媒体管理与基础设置", icon: "slider.horizontal.3", tint: OSMTheme.textSecondary, path: "/settings")
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("偏好设置")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)

                    NavigationLink(value: OSMPreferencesPage.overview) { preferencesSummary }
                    .buttonStyle(.plain)

                    Toggle(isOn: Binding(
                        get: { appState.pureBlackMode },
                        set: { appState.pureBlackMode = $0 }
                    )) {
                        Label("OLED 纯黑背景（仅本机）", systemImage: "moon.stars.fill")
                            .foregroundStyle(OSMTheme.textPrimary)
                    }
                    .padding(14)
                    .osmGlassCard(cornerRadius: 18)

                    Toggle(isOn: Binding(
                        get: { appState.ingestMonitor.isEnabled },
                        set: { appState.ingestMonitor.setEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("我的订阅与追更入库提醒", systemImage: "bell.badge.fill")
                                .foregroundStyle(OSMTheme.textPrimary)
                            Text("当前账号在本机使用 App 或回到 App 时提醒")
                                .font(.caption)
                                .foregroundStyle(OSMTheme.textSecondary)
                        }
                    }
                    .padding(14)
                    .osmGlassCard(cornerRadius: 18)
                }

                // Logout
                Button(role: .destructive) {
                    Task { await appState.logoutCurrent() }
                } label: {
                    Label("退出当前账号", systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(OSMTheme.crimson)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .osmGlassCard(cornerRadius: 16, tint: OSMTheme.crimson)
                }
                .buttonStyle(.plain)

                Text("OSM iOS \(OSMAppState.appVersion)")
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
        }
        .navigationTitle(appState.isAdmin ? "管理与我的" : "我的")
        .osmPreferencesDestinations()
        .refreshable {
            async let preferences: Void = appState.refreshPreferences()
            async let telemetry: Void = loadAdminTelemetry()
            _ = await (preferences, telemetry)
        }
        .task { await loadAdminTelemetry() }
        .task { await appState.refreshPreferences() }
    }

    private var preferencesSummary: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                if let preferences = appState.preferences {
                    summaryLine("音轨", OSMTrackPreference.audio.summary(
                        personal: preferences.playback.audioPriority,
                        global: preferences.playback.globalAudioPriority
                    ))
                    summaryLine("字幕", OSMTrackPreference.subtitle.summary(
                        personal: preferences.playback.subtitlePriority,
                        global: preferences.playback.globalSubtitlePriority
                    ))
                    summaryLine("片头片尾", preferences.skipMode.label)
                } else {
                    Text(appState.preferencesError.map { "读取失败：\($0)" } ?? "正在读取…")
                        .font(.subheadline)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                Text(appState.preferencesLocked ? "已锁定在本机，不跟随账号变化" : "保存在服务器，网页和其他设备共用")
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(OSMTheme.textSecondary)
        }
        .padding(14)
        .contentShape(Rectangle())
        .osmGlassCard(cornerRadius: 18)
    }

    private func summaryLine(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(OSMTheme.textSecondary)
            Text(value)
                .foregroundStyle(OSMTheme.textPrimary)
                .lineLimit(2)
        }
        .font(.subheadline)
    }

    private var identityCard: some View {
        HStack(spacing: 14) {
            OSMRemoteImage(url: appState.userAvatarURL()) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Circle().fill(appState.accentColor.opacity(0.2))
                        Image(systemName: "person.fill")
                            .font(.title2)
                            .foregroundStyle(appState.accentColor)
                    }
                }
            }
            .frame(width: 58, height: 58)
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(appState.accentColor.opacity(0.45), lineWidth: 1.5)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(appState.currentUser?.name ?? "OSM 用户")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)
                    Text(appState.isAdmin ? "管理员" : "成员")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appState.accentColor, in: Capsule())
                }
                Text(appState.activeAccount?.serverEntry ?? "")
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()

            Button {
                appState.accountSwitcherPresented = true
            } label: {
                HStack(spacing: 4) {
                    Text("切换")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(appState.accentColor)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .osmGlassPill(tint: appState.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .osmGlassCard(cornerRadius: 22, tint: appState.accentColor)
    }

    private func adminRow(title: String, icon: String, tint: Color, path: String) -> some View {
        Button {
            appState.activeWebBridge = OSMWebBridgeDestination(title: title, path: path)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OSMTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(OSMTheme.textSecondary)
            }
            .padding(13)
            .osmGlassCard(cornerRadius: 16)
        }
        .buttonStyle(.plain)
    }

    private func loadAdminTelemetry() async {
        guard appState.isAdmin, let api = appState.api else { return }
        let sessionID = appState.sessionID
        async let usage = api.fetchSystemResourceUsage()
        async let subs = api.fetchSubscriptionOverview()
        let loadedUsage = try? await usage
        let loadedSubs = try? await subs
        guard !Task.isCancelled, appState.sessionID == sessionID else { return }
        resourceUsage = loadedUsage
        subscriptionOverview = loadedSubs
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: bytes)
    }

    private func formatUptime(_ seconds: Int64) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        if days > 0 { return "\(days)天 \(hours)时" }
        let mins = (seconds % 3600) / 60
        return "\(hours)时 \(mins)分"
    }
}
