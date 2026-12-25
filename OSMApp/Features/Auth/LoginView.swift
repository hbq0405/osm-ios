import OSMCore
import OSMDesignSystem
import SwiftUI

struct LoginView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var initialServerURL: String? = nil
    var isModalSheet: Bool = false

    @State private var serverNameInput = ""
    @State private var address = OSMServerAddress()

    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var keepSignedIn = true
    @State private var savePassword = false

    @State private var isLoading = false
    @State private var quickLoggingAccountId: String?
    @State private var errorText: String?
    @State private var passwordPrompt: OSMPasswordPrompt?

    /// Remembered accounts of the server whose address is entered.
    private var matchingRememberedAccounts: [OSMSavedAccount] {
        let normalized = OSMURLNormalizer.normalizeBaseURL(address.url)
        return appState.savedAccounts.filter {
            $0.serverEntry.caseInsensitiveCompare(normalized) == .orderedSame
        }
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

                // Saved accounts, above the form: tap one to sign in, with its password where that is not saved
                if !matchingRememberedAccounts.isEmpty {
                    VStack(spacing: 8) {
                        Text("已保存的账号 · 点击登录")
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
                }

                VStack(alignment: .leading, spacing: 18) {
                    // Section 1: Server Display Name (Optional)
                    VStack(spacing: 0) {
                        OSMFormRow(label: "名称") {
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
                                        let selected = OSMURLNormalizer.normalizeBaseURL(address.url)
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

                        OSMServerAddressFields(address: $address) {
                            // Those typed or filled in belong to another server.
                            serverNameInput = ""
                            username = ""
                            password = ""
                            errorText = nil
                        }
                    }

                    // Section 3: Login Credentials (User / Password with eye toggle / Session persistence)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("登录信息")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(OSMTheme.textSecondary)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            OSMFormRow(label: "用户") {
                                TextField("Username (必填)", text: $username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .foregroundStyle(OSMTheme.textPrimary)
                            }

                            OSMFormRowDivider()

                            OSMFormRow(label: "密码") {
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

                            OSMFormRowDivider()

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
                                OSMFormRowDivider()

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

                        if keepSignedIn {
                            Text("管理员需在「偏好设置」中开启「保存管理员账号」，以上选项才会生效。")
                                .font(.caption2)
                                .foregroundStyle(OSMTheme.textSecondary)
                                .padding(.horizontal, 4)
                        }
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
                    .disabled(isLoading || address.isEmpty || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Text("支持局域网直连、反代路径及 Cloudflare HTTPS 动态端口，也可直接在「主机」中粘贴完整网址自动拆分。")
                        .font(.caption2)
                        .foregroundStyle(OSMTheme.textSecondary)
                        .padding(.horizontal, 4)
                }
                .frame(maxWidth: 460)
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
            } else if address.host.isEmpty && !appState.lastServerEntry.isEmpty {
                let matched = appState.savedServers.first {
                    $0.serverEntry.caseInsensitiveCompare(OSMURLNormalizer.normalizeBaseURL(appState.lastServerEntry)) == .orderedSame
                }
                applyServerURL(appState.lastServerEntry, customName: matched?.serverName ?? "")
            }
            keepSignedIn = appState.rememberAccountDefault
            savePassword = keepSignedIn && appState.savePasswordDefault
            username = ""
            password = ""
        }
        .osmPasswordPrompt($passwordPrompt) { account, password in
            await submitQuickLogin(account, password: password)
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
                    .disabled(isLoading || address.isEmpty || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func applyServerURL(_ raw: String, customName: String? = nil) {
        address = OSMServerAddress(url: raw)
        if let customName {
            serverNameInput = customName
        }
    }

    private func submitLogin() async {
        errorText = nil
        address.splitFullURLIfNeeded()
        let targetURL = address.url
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

    private func submitQuickLogin(_ account: OSMSavedAccount, password: String? = nil) async {
        errorText = nil
        isLoading = true
        quickLoggingAccountId = account.id
        defer {
            isLoading = false
            quickLoggingAccountId = nil
        }
        do {
            if let password {
                try await appState.login(to: account, password: password)
            } else {
                try await appState.quickLogin(account: account)
            }
            if isModalSheet { dismiss() }
        } catch OSMAPIError.unauthorized(let reason) {
            passwordPrompt = OSMPasswordPrompt(account: account, error: password == nil ? nil : reason)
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

/// Asks for the password of a saved account.
struct OSMPasswordPrompt {
    let account: OSMSavedAccount
    /// Why the previous password was not accepted.
    var error: String?
}

extension View {
    func osmPasswordPrompt(
        _ prompt: Binding<OSMPasswordPrompt?>, login: @escaping (OSMSavedAccount, String) async -> Void
    ) -> some View {
        modifier(OSMPasswordPromptModifier(prompt: prompt, login: login))
    }
}

private struct OSMPasswordPromptModifier: ViewModifier {
    @Binding var prompt: OSMPasswordPrompt?
    let login: (OSMSavedAccount, String) async -> Void
    @State private var password = ""

    func body(content: Content) -> some View {
        content.alert(
            "登录「\(prompt?.account.username ?? "")」",
            isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
            presenting: prompt
        ) { prompt in
            SecureField("密码", text: $password)
            Button("取消", role: .cancel) { password = "" }
            Button("登录") {
                let entered = password
                password = ""
                Task { await login(prompt.account, entered) }
            }
        } message: { prompt in
            Text("\(prompt.account.serverName)\n\(prompt.account.serverEntry)\n\n\(prompt.error ?? "请输入密码")")
        }
    }
}
