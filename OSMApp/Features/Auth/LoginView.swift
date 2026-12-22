import OSMCore
import OSMDesignSystem
import SwiftUI

struct LoginView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var initialServerURL: String? = nil
    var initialUsername: String? = nil
    var isModalSheet: Bool = false

    @State private var serverNameInput = ""
    @State private var host = ""
    @FocusState private var isHostFocused: Bool
    @State private var path = ""
    @State private var port = ""
    @State private var useHTTPS = true

    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var keepSignedIn = true
    @State private var savePassword = false

    @State private var isLoading = false
    @State private var quickLoggingAccountId: String?
    @State private var errorText: String?

    private var isCleartextPublicHost: Bool {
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
    private var composedServerURL: String {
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
        if !trimmedHost.contains(":") {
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

    /// Remembered accounts matching the current composed server URL (or all remembered accounts if host is empty).
    private var matchingRememberedAccounts: [OSMSavedAccount] {
        let normalized = OSMURLNormalizer.normalizeBaseURL(composedServerURL)
        guard !normalized.isEmpty else { return appState.savedAccounts }
        let exact = appState.savedAccounts.filter {
            OSMURLNormalizer.normalizeBaseURL($0.serverEntry).caseInsensitiveCompare(normalized) == .orderedSame
        }
        return exact.isEmpty ? appState.savedAccounts : exact
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                // Official OSM Brand Header
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.388, green: 0.467, blue: 0.855).opacity(0.16))
                            .frame(width: 78, height: 78)
                            .overlay {
                                Circle()
                                    .strokeBorder(Color(red: 0.388, green: 0.467, blue: 0.855).opacity(0.38), lineWidth: 1)
                            }
                        OSMBrandReelIcon(size: 46)
                    }

                    Text("OneStop Media")
                        .font(.title.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)

                    Text("原生硬解影音 · 一站式私人影院")
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .padding(.top, isModalSheet ? 16 : 32)

                VStack(alignment: .leading, spacing: 18) {
                    // Section 1: Server Display Name (Optional)
                    VStack(spacing: 0) {
                        formRow(label: "名称") {
                            TextField("Name (可选)", text: $serverNameInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .foregroundStyle(OSMTheme.textPrimary)
                        }
                    }
                    .osmGlassCard(cornerRadius: 16)

                    // Section 2: Server Address (Host / Path / Port / HTTPS)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("服务器地址")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(OSMTheme.textSecondary)
                                .padding(.leading, 4)

                            Spacer()

                            if !appState.savedServers.isEmpty {
                                Menu {
                                    ForEach(appState.savedServers) { server in
                                        let selected = OSMURLNormalizer.normalizeBaseURL(composedServerURL)
                                            .caseInsensitiveCompare(server.serverEntry) == .orderedSame
                                        Button {
                                            applyServerURL(server.serverEntry, customName: server.serverName)
                                            username = ""
                                            password = ""
                                            errorText = nil
                                        } label: {
                                            HStack {
                                                Text("\(server.serverName) · \(server.serverEntry)")
                                                if selected { Image(systemName: "checkmark") }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text("历史服务器")
                                        Image(systemName: "chevron.down")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(appState.accentColor)
                                }
                            }
                        }

                        VStack(spacing: 0) {
                            formRow(label: "主机") {
                                TextField("Host (必填)", text: $host)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .foregroundStyle(OSMTheme.textPrimary)
                                    .focused($isHostFocused)
                                    .onChange(of: isHostFocused) { _, focused in
                                        // Not while typing: the address would be split before it is complete.
                                        if !focused { splitFullURLIfNeeded(host) }
                                    }
                            }

                            rowDivider

                            formRow(label: "路径") {
                                TextField("Path (可选)", text: $path)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .foregroundStyle(OSMTheme.textPrimary)
                            }

                            rowDivider

                            formRow(label: "端口") {
                                TextField(useHTTPS ? "443 (默认)" : "8097 (默认)", text: $port)
                                    .keyboardType(.numberPad)
                                    .foregroundStyle(OSMTheme.textPrimary)
                            }

                            rowDivider

                            HStack {
                                Text("HTTPS")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(OSMTheme.textPrimary)
                                Spacer()
                                Toggle("", isOn: $useHTTPS)
                                    .labelsHidden()
                                    .tint(appState.accentColor)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                        .osmGlassCard(cornerRadius: 16)

                        if !useHTTPS {
                            Label(
                                isCleartextPublicHost
                                    ? "警告：正在使用明文 HTTP 连接非局域网地址，密码与登录令牌将明文传输，建议开启 HTTPS。"
                                    : "当前使用明文 HTTP 连接（凭证明文传输），请仅在受信任的局域网内使用。",
                                systemImage: isCleartextPublicHost ? "exclamationmark.shield.fill" : "lock.open.fill"
                            )
                            .font(.caption2)
                            .foregroundStyle(isCleartextPublicHost ? OSMTheme.crimson : OSMTheme.amber)
                            .padding(.horizontal, 4)
                        }
                    }

                    // Section 3: Login Credentials (User / Password with eye toggle / Session persistence)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("登录信息")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(OSMTheme.textSecondary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            formRow(label: "用户") {
                                TextField("Username (必填)", text: $username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .foregroundStyle(OSMTheme.textPrimary)
                            }

                            rowDivider

                            formRow(label: "密码") {
                                HStack(spacing: 8) {
                                    Group {
                                        if showPassword {
                                            TextField("Password", text: $password)
                                                .textInputAutocapitalization(.never)
                                                .autocorrectionDisabled()
                                        } else {
                                            SecureField("Password", text: $password)
                                        }
                                    }
                                    .foregroundStyle(OSMTheme.textPrimary)

                                    Button {
                                        showPassword.toggle()
                                    } label: {
                                        Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill")
                                            .font(.callout)
                                            .foregroundStyle(appState.accentColor)
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            rowDivider

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("保持登录")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                    Text(keepSignedIn ? "在钥匙串保存登录令牌，关闭则为临时会话" : "临时会话：重启 App 后不自动恢复")
                                        .font(.caption2)
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                                Spacer()
                                Toggle("", isOn: $keepSignedIn)
                                    .labelsHidden()
                                    .tint(appState.accentColor)
                                    .onChange(of: keepSignedIn) { _, newValue in
                                        if !newValue { savePassword = false }
                                    }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            if keepSignedIn {
                                rowDivider

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("记住密码")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(OSMTheme.textPrimary)
                                        Text("默认不保存原密码；开启后将加密存于本机钥匙串")
                                            .font(.caption2)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                    }
                                    Spacer()
                                    Toggle("", isOn: $savePassword)
                                        .labelsHidden()
                                        .tint(appState.accentColor)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                            }
                        }
                        .osmGlassCard(cornerRadius: 16)
                    }

                    if let err = errorText ?? appState.authErrorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(OSMTheme.crimson)
                            .padding(.horizontal, 4)
                    }

                    // Primary Connect Button
                    Button {
                        Task { await submitLogin() }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoading && quickLoggingAccountId == nil {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: "bolt.fill")
                            }
                            Text(isLoading && quickLoggingAccountId == nil ? "正在连接并核验实例…" : "连接并登录")
                                .fontWeight(.bold)
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(appState.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(isLoading || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Text("支持局域网直连、反代路径及 Cloudflare HTTPS 动态端口，也可直接在「主机」中粘贴完整网址自动拆分。")
                        .font(.caption2)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .padding(.horizontal, 4)
                }
                .frame(maxWidth: 460)

                // Subtle Remembered Account Chips Below Form (tap username to re-enter directly)
                if !matchingRememberedAccounts.isEmpty {
                    VStack(spacing: 8) {
                        Text("已记住账号 · 点击快速进入")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(OSMTheme.textSecondary.opacity(0.8))

                        FlowWrapHStack(spacing: 8) {
                            ForEach(matchingRememberedAccounts) { account in
                                let busy = quickLoggingAccountId == account.id
                                Button {
                                    Task { await submitQuickLogin(account) }
                                } label: {
                                    HStack(spacing: 6) {
                                        if busy {
                                            ProgressView()
                                                .controlSize(.mini)
                                                .tint(appState.accentColor)
                                        } else {
                                            Image(systemName: "person.crop.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(appState.accentColor)
                                        }
                                        Text(account.username)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(OSMTheme.textPrimary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .osmGlassPill()
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoading)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        Task { await appState.forgetAccount(account) }
                                    } label: {
                                        Label("忘记此账号", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 460)
                    .padding(.top, -4)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if let initialServerURL {
                let matched = appState.savedServers.first {
                    $0.serverEntry.caseInsensitiveCompare(OSMURLNormalizer.normalizeBaseURL(initialServerURL)) == .orderedSame
                }
                applyServerURL(initialServerURL, customName: matched?.serverName ?? "")
            } else if host.isEmpty && !appState.lastServerEntry.isEmpty {
                let matched = appState.savedServers.first {
                    $0.serverEntry.caseInsensitiveCompare(OSMURLNormalizer.normalizeBaseURL(appState.lastServerEntry)) == .orderedSame
                }
                applyServerURL(appState.lastServerEntry, customName: matched?.serverName ?? "")
            }
            keepSignedIn = appState.rememberAccountDefault
            savePassword = keepSignedIn && appState.savePasswordDefault
            username = initialUsername ?? ""
            password = ""
        }
        .toolbar {
            if isModalSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await submitLogin() }
                    }
                    .disabled(isLoading || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var rowDivider: some View {
        Divider()
            .overlay(OSMTheme.hairline)
            .padding(.leading, 16)
    }

    private func formRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(OSMTheme.textPrimary)
                .frame(width: 58, alignment: .leading)
            content()
                .font(.subheadline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func applyServerURL(_ raw: String, customName: String? = nil) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if let customName { serverNameInput = customName }
            host = ""
            path = ""
            port = ""
            useHTTPS = true
            return
        }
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
        if let customName {
            serverNameInput = customName
        }
    }

    /// If Host holds a full URL like `https://example.com:16065/osm`, auto-split it cleanly.
    private func splitFullURLIfNeeded(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private func submitLogin() async {
        errorText = nil
        splitFullURLIfNeeded(host)
        let targetURL = composedServerURL
        guard !targetURL.isEmpty else {
            errorText = "请输入服务器主机地址"
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let trimmedName = serverNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
            try await appState.login(
                serverEntry: targetURL,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                keepSignedIn: keepSignedIn,
                savePassword: keepSignedIn && savePassword,
                customServerName: trimmedName.isEmpty ? nil : trimmedName
            )
            if isModalSheet { dismiss() }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func submitQuickLogin(_ account: OSMSavedAccount) async {
        errorText = nil
        isLoading = true
        quickLoggingAccountId = account.id
        defer {
            isLoading = false
            quickLoggingAccountId = nil
        }
        do {
            try await appState.quickLogin(account: account)
            if isModalSheet { dismiss() }
        } catch let apiError as OSMAPIError {
            if case .unauthorized = apiError {
                applyServerURL(account.serverEntry, customName: account.serverName)
                username = account.username
                password = ""
            }
            errorText = apiError.localizedDescription
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// Simple centered wrapping row for compact remembered-username chips.
private struct FlowWrapHStack: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + spacing + size.width > maxWidth {
                widest = max(widest, rowWidth)
                totalHeight += rowHeight + spacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = rowWidth == 0 ? size.width : rowWidth + spacing + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        widest = max(widest, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: min(maxWidth, widest), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(LayoutSubview, CGSize)]] = [[]]
        var rowWidths: [CGFloat] = [0]

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let currentWidth = rowWidths[rowWidths.count - 1]
            if currentWidth > 0 && currentWidth + spacing + size.width > bounds.width {
                rows.append([(subview, size)])
                rowWidths.append(size.width)
            } else {
                rows[rows.count - 1].append((subview, size))
                rowWidths[rowWidths.count - 1] = currentWidth == 0 ? size.width : currentWidth + spacing + size.width
            }
        }

        var y = bounds.minY
        for (idx, row) in rows.enumerated() {
            let rowHeight = row.map(\.1.height).max() ?? 0
            var x = bounds.minX + max(0, (bounds.width - rowWidths[idx]) / 2)
            for (subview, size) in row {
                subview.place(at: CGPoint(x: x, y: y + (rowHeight - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}
