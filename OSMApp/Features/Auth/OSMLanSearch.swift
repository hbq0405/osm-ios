import Network
import OSMCore
import OSMDesignSystem
import SwiftUI

/// "Search the local network", with what it found below. Nothing is asked before the button is tapped.
struct OSMLanSearch: View {
    private enum Phase { case idle, searching, finished, offline, denied }

    @Environment(OSMAppState.self) private var appState
    @Environment(\.openURL) private var openURL
    let onSelect: (OSMDiscoveredServer) -> Void

    @State private var phase = Phase.idle
    @State private var servers: [OSMDiscoveredServer] = []
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if phase == .searching {
                    stop()
                } else {
                    search()
                }
            } label: {
                HStack(spacing: 6) {
                    if phase == .searching {
                        ProgressView().controlSize(.mini).tint(appState.accentColor)
                        Text("正在搜索局域网 · 点击停止")
                    } else {
                        Image(systemName: "wifi")
                        Text(phase == .idle ? "搜索局域网中的服务器" : "重新搜索")
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(appState.accentColor)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .osmGlassPill()
            }
            .buttonStyle(.plain)

            if !servers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(servers) { server in
                        if server != servers.first { OSMFormRowDivider() }
                        Button {
                            stop()
                            onSelect(server)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(appState.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                    Text(server.address)
                                        .font(.caption2)
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .osmGlassCard(cornerRadius: 16)
            }

            Group {
                switch phase {
                case .idle, .searching:
                    EmptyView()
                case .finished:
                    if servers.isEmpty {
                        Text("没有找到服务器。请确认设备和服务器在同一网络，使用了其他端口的服务器需要手动填写。")
                    }
                case .offline:
                    Text("当前没有连接局域网，请连接 Wi-Fi 后再搜索，或手动填写地址。")
                case .denied:
                    Text("OSM 没有「本地网络」权限，无法搜索。可以在系统设置中允许，或手动填写地址。")
                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .foregroundStyle(appState.accentColor)
                }
            }
            .font(.caption2)
            .foregroundStyle(OSMTheme.textSecondary)
            .padding(.horizontal, 4)
        }
        .onDisappear(perform: stop)
    }

    private func stop() {
        task?.cancel()
        task = nil
        if phase == .searching { phase = servers.isEmpty ? .idle : .finished }
    }

    private func search() {
        servers = []
        let hosts = OSMLanDiscovery.localHosts()
        guard let first = hosts.first else {
            phase = .offline
            return
        }
        phase = .searching
        task = Task {
            guard await Self.mayUseLocalNetwork(asking: first) else {
                if !Task.isCancelled { phase = .denied }
                return
            }
            for await server in OSMLanDiscovery.servers(on: hosts) {
                servers.append(server)
            }
            if !Task.isCancelled { phase = .finished }
        }
    }

    /// The first connection makes the system ask for permission, and every request fails until the answer: without
    /// waiting for it the first search would find nothing. The system only tells "not allowed", asked or not, so that
    /// counts once its question is gone, which is when the app is active again.
    private static func mayUseLocalNetwork(asking host: String) async -> Bool {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 8097, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        var allowed = 0, denied = 0
        while !Task.isCancelled, allowed < 3, denied < 8 {
            try? await Task.sleep(for: .milliseconds(250))
            if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                allowed = 0
                denied = UIApplication.shared.applicationState == .active ? denied + 1 : 0
            } else {
                allowed += 1
            }
        }
        return allowed >= 3 && !Task.isCancelled
    }
}
