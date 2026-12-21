import OSMCore
import OSMDesignSystem
import SwiftUI

struct LoginView: View {
    @Environment(OSMAppState.self) private var appState

    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var errorText: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                // Brand Header
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(appState.accentColor.opacity(0.18))
                            .frame(width: 84, height: 84)
                            .overlay {
                                Circle()
                                    .strokeBorder(appState.accentColor.opacity(0.4), lineWidth: 1)
                            }
                        Image(systemName: "play.square.stack.fill")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(appState.accentColor)
                    }

                    Text("OneStop Media")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(OSMTheme.textPrimary)

                    Text("原生硬解影音 · 一站式私人影院")
                        .font(.subheadline)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .padding(.top, 44)

                // Login Glass Card
                VStack(alignment: .leading, spacing: 16) {
                    fieldGroup(
                        title: "服务器地址",
                        placeholder: "https://media.example.com 或 http://192.168.1.x:8096",
                        text: $serverURL,
                        isSecure: false,
                        keyboard: .URL
                    )

                    fieldGroup(
                        title: "用户名",
                        placeholder: "输入 OSM 账号",
                        text: $username,
                        isSecure: false,
                        keyboard: .default
                    )

                    fieldGroup(
                        title: "密码",
                        placeholder: "输入密码",
                        text: $password,
                        isSecure: true,
                        keyboard: .default
                    )

                    if let err = errorText ?? appState.authErrorMessage {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(OSMTheme.crimson)
                            .padding(.top, 2)
                    }

                    Button {
                        Task { await submitLogin() }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoading {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: "bolt.fill")
                            }
                            Text(isLoading ? "正在连接并核验实例…" : "连接并登录")
                                .fontWeight(.bold)
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(appState.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .disabled(isLoading || serverURL.trimmingCharacters(in: .whitespaces).isEmpty || username.isEmpty)
                    .padding(.top, 6)

                    Text("支持局域网直连及 Cloudflare HTTPS 动态端口自动跟踪，凭据仅加密存放在本机钥匙串。")
                        .font(.caption)
                        .foregroundStyle(OSMTheme.textSecondary)
                }
                .padding(20)
                .osmGlassCard(cornerRadius: 24)
                .frame(maxWidth: 460)

                // Saved Accounts Quick Switch
                if !appState.savedAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("快速切换已保存账号")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(OSMTheme.textSecondary)

                        ForEach(appState.savedAccounts) { account in
                            Button {
                                Task { await appState.switchAccount(to: account) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: account.isAdministrator ? "person.badge.shield.checkmark.fill" : "person.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(appState.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.username)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(OSMTheme.textPrimary)
                                        Text("\(account.serverName) · \(account.serverEntry)")
                                            .font(.caption)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(OSMTheme.textSecondary)
                                }
                                .padding(14)
                                .osmGlassCard(cornerRadius: 16)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: 460)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func fieldGroup(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isSecure: Bool,
        keyboard: UIKeyboardType
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(OSMTheme.textSecondary)
            Group {
                if isSecure {
                    SecureField(placeholder, text: text)
                } else {
                    TextField(placeholder, text: text)
                        .keyboardType(keyboard)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(OSMTheme.hairline, lineWidth: 0.75)
            }
            .foregroundStyle(OSMTheme.textPrimary)
        }
    }

    private func submitLogin() async {
        errorText = nil
        isLoading = true
        defer { isLoading = false }
        do {
            try await appState.login(
                serverEntry: serverURL,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
        } catch {
            errorText = error.localizedDescription
        }
    }
}
