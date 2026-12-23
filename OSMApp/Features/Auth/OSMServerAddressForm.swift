import OSMCore
import OSMDesignSystem
import SwiftUI

/// A server address as it is typed in: host, path, port and HTTPS on their own.
struct OSMServerAddress: Equatable {
    var host = ""
    var path = ""
    var port = ""
    var useHTTPS = true

    init() {}

    init(url raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = OSMURLNormalizer.normalizeBaseURL(trimmed)
        if let comps = URLComponents(string: normalized), let parsedHost = comps.host, !parsedHost.isEmpty {
            let isHTTPS = comps.scheme?.lowercased() == "https"
            useHTTPS = isHTTPS
            host = parsedHost
            if let parsedPort = comps.port {
                port = String(parsedPort)
            } else {
                port = isHTTPS ? "" : "80"
            }
            let cleanPath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            path = cleanPath.isEmpty ? "" : "/\(cleanPath)"
        } else {
            host = trimmed
        }
    }

    var isEmpty: Bool { host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var isCleartextPublicHost: Bool {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !useHTTPS, !trimmedHost.isEmpty else { return false }
        let stripped = trimmedHost
            .replacingOccurrences(of: "http://", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "https://", with: "", options: .caseInsensitive)
            .split(separator: "/").first.map(String.init) ?? trimmedHost
        let hostOnly = stripped.split(separator: ":").first.map(String.init) ?? stripped
        return !OSMURLNormalizer.isPrivateOrLocalHost(hostOnly)
    }

    /// Composes canonical server URL from `(host, path, port, useHTTPS)`.
    var url: String {
        var trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return "" }

        var scheme = useHTTPS ? "https" : "http"
        if trimmedHost.lowercased().hasPrefix("https://") {
            scheme = "https"
            trimmedHost = String(trimmedHost.dropFirst(8))
        } else if trimmedHost.lowercased().hasPrefix("http://") {
            scheme = "http"
            trimmedHost = String(trimmedHost.dropFirst(7))
        }
        while trimmedHost.hasSuffix("/") { trimmedHost.removeLast() }

        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostPart: String
        // An IPv6 host in brackets has colons but no port.
        if !trimmedHost.contains(":") || trimmedHost.hasSuffix("]") {
            if !trimmedPort.isEmpty {
                hostPart = "\(trimmedHost):\(trimmedPort)"
            } else if scheme == "http" {
                hostPart = "\(trimmedHost):8097"
            } else {
                hostPart = trimmedHost
            }
        } else {
            hostPart = trimmedHost
        }

        var trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPath.isEmpty {
            if !trimmedPath.hasPrefix("/") { trimmedPath = "/\(trimmedPath)" }
            while trimmedPath.hasSuffix("/") { trimmedPath.removeLast() }
        }
        return "\(scheme)://\(hostPart)\(trimmedPath)"
    }

    /// If Host holds a full URL like `https://example.com:16065/osm`, auto-split it cleanly.
    mutating func splitFullURLIfNeeded() {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("://"),
              let comps = URLComponents(string: trimmed),
              let parsedHost = comps.host, !parsedHost.isEmpty else {
            return
        }
        useHTTPS = comps.scheme?.lowercased() == "https"
        if let parsedPort = comps.port {
            port = String(parsedPort)
        }
        let cleanPath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !cleanPath.isEmpty {
            path = "/\(cleanPath)"
        }
        host = parsedHost
    }
}

/// Host, path, port and HTTPS, with a warning about cleartext connections. The same for adding and editing a server.
struct OSMServerAddressFields: View {
    @Environment(OSMAppState.self) private var appState
    @Binding var address: OSMServerAddress
    /// Called after `address` was replaced by that of a server found in the local network.
    var onDiscover: () -> Void = {}
    @FocusState private var isHostFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                OSMFormRow(label: "主机") {
                    TextField("Host (必填)", text: $address.host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(OSMTheme.textPrimary)
                        .focused($isHostFocused)
                        .onChange(of: isHostFocused) { _, focused in
                            // Not while typing: the address would be split before it is complete.
                            if !focused { address.splitFullURLIfNeeded() }
                        }
                }

                OSMFormRowDivider()

                OSMFormRow(label: "路径") {
                    TextField("Path (可选)", text: $address.path)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(OSMTheme.textPrimary)
                }

                OSMFormRowDivider()

                OSMFormRow(label: "端口") {
                    TextField(address.useHTTPS ? "443 (默认)" : "8097 (默认)", text: $address.port)
                        .keyboardType(.numberPad)
                        .foregroundStyle(OSMTheme.textPrimary)
                }

                OSMFormRowDivider()

                HStack {
                    Text("HTTPS")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(OSMTheme.textPrimary)
                    Spacer()
                    Toggle("HTTPS", isOn: $address.useHTTPS)
                        .labelsHidden()
                        .tint(appState.accentColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .osmGlassCard(cornerRadius: 16)

            if !address.useHTTPS {
                Label(
                    address.isCleartextPublicHost
                        ? "警告：正在使用明文 HTTP 连接非局域网地址，密码与登录令牌将明文传输，建议开启 HTTPS。"
                        : "当前使用明文 HTTP 连接（凭证明文传输），请仅在受信任的局域网内使用。",
                    systemImage: address.isCleartextPublicHost ? "exclamationmark.shield.fill" : "lock.open.fill"
                )
                .font(.caption2)
                .foregroundStyle(address.isCleartextPublicHost ? OSMTheme.crimson : OSMTheme.amber)
                .padding(.horizontal, 4)
            }

            OSMLanSearch { server in
                isHostFocused = false
                address = OSMServerAddress(url: server.address)
                onDiscover()
            }
        }
    }
}

struct OSMFormRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(OSMTheme.textPrimary)
                .frame(width: 58, alignment: .leading)
            content
                .font(.subheadline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }
}

struct OSMFormRowDivider: View {
    var body: some View {
        Divider()
            .overlay(OSMTheme.hairline)
            .padding(.leading, 16)
    }
}
