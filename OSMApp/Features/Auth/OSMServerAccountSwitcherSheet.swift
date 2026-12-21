import OSMCore
import OSMDesignSystem
import SwiftUI

/// Lightweight iOS bottom sheet for one-tap switching across saved OSM servers and accounts
/// (SenPlayer / Streamyfin style — no extra tab needed).
struct OSMServerAccountSwitcherSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var switchingAccountId: String?
    @State private var errorMessage: String?
    @State private var reauthAccount: OSMSavedAccount?

    private var servers: [OSMSavedServer] {
        appState.savedServers
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(OSMTheme.crimson)
                            if let reauthAccount {
                                Button {
                                    let serverEntry = reauthAccount.serverEntry
                                    let username = reauthAccount.username
                                    dismiss()
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(250))
                                        appState.presentAddAccount(forServer: serverEntry, username: username)
                                    }
                                } label: {
                                    Label("重新登录 \(reauthAccount.username)", systemImage: "key.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(appState.accentColor)
                                }
                            }
                        }
                    }
                }

                // Current Active Server & User Banner
                if let active = appState.activeAccount {
                    Section("当前连接") {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(appState.accentColor)
                                .frame(width: 10, height: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(active.serverName)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(OSMTheme.textPrimary)
                                    Text("· \(active.username)")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(appState.accentColor)
                                }
                                Text(active.serverEntry)
                                    .font(.caption)
                                    .foregroundStyle(OSMTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(appState.accentColor)
                        }
                        .padding(.vertical, 2)
                    }
                }

                // Saved Servers & Their Remembered Accounts
                ForEach(servers) { server in
                    let accounts = appState.savedAccounts.filter {
                        $0.serverEntry.caseInsensitiveCompare(server.serverEntry) == .orderedSame
                    }
                    let isCurrentServer = appState.activeAccount?.serverEntry.caseInsensitiveCompare(server.serverEntry) == .orderedSame

                    Section {
                        ForEach(accounts) { account in
                            let isCurrent = appState.activeAccount?.id == account.id
                            let isBusy = switchingAccountId == account.id

                            Button {
                                guard !isCurrent else {
                                    dismiss()
                                    return
                                }
                                Task { await switchTo(account) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: account.isAdministrator ? "person.badge.shield.checkmark.fill" : "person.crop.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(isCurrent ? appState.accentColor : OSMTheme.textSecondary)
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.username)
                                            .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                            .foregroundStyle(OSMTheme.textPrimary)
                                        Text(account.isAdministrator ? "管理员" : "成员")
                                            .font(.caption2)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                    }

                                    Spacer()

                                    if isBusy {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(appState.accentColor)
                                    } else if isCurrent {
                                        Text("当前")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(appState.accentColor, in: Capsule())
                                    } else {
                                        Image(systemName: "arrow.right.circle")
                                            .font(.callout)
                                            .foregroundStyle(OSMTheme.textSecondary)
                                    }
                                }
                            }
                            .disabled(switchingAccountId != nil)
                            .swipeActions(edge: .trailing) {
                                if !isCurrent {
                                    Button(role: .destructive) {
                                        Task { await appState.forgetAccount(account) }
                                    } label: {
                                        Label("忘记", systemImage: "trash")
                                    }
                                }
                            }
                        }

                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(250))
                                appState.presentAddAccount(forServer: server.serverEntry)
                            }
                        } label: {
                            Label("在此服务器登录其他账号", systemImage: "person.badge.plus")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(appState.accentColor)
                        }
                    } header: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.serverName)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(OSMTheme.textPrimary)
                                Text(server.serverEntry)
                                    .font(.caption2)
                                    .foregroundStyle(OSMTheme.textSecondary)
                                    .textCase(nil)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if !isCurrentServer {
                                Button(role: .destructive) {
                                    Task { await appState.removeSavedServer(server) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(OSMTheme.textSecondary)
                            }
                        }
                    }
                }

                // Add New Server
                Section {
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            appState.presentAddAccount(forServer: "")
                        }
                    } label: {
                        Label("添加新服务器 / 账号", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appState.accentColor)
                    }
                }
            }
            .navigationTitle("切换服务器与账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func switchTo(_ account: OSMSavedAccount) async {
        errorMessage = nil
        reauthAccount = nil
        switchingAccountId = account.id
        defer { switchingAccountId = nil }
        do {
            try await appState.quickLogin(account: account)
            dismiss()
        } catch let apiError as OSMAPIError {
            if case .unauthorized = apiError {
                reauthAccount = account
            }
            errorMessage = apiError.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
