import OSMCore
import OSMDesignSystem
import SwiftUI
import WebKit

/// Authenticated `WKWebView` bridge for low-frequency OSM admin/settings workflows.
/// Exchanges the active `X-Emby-Token` via `POST /api/tv/auth/browser-session` and injects
/// the `etkn_session` cookie into `WKHTTPCookieStore` so users never have to re-login.
struct OSMWebBridgeSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let destination: OSMWebBridgeDestination
    @State private var targetURL: URL?
    @State private var cookies: [HTTPCookie] = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                OSMTheme.canvas.ignoresSafeArea()
                if let url = targetURL {
                    AuthenticatedWKWebView(url: url, cookies: cookies, token: appState.accessToken)
                        .ignoresSafeArea(edges: .bottom)
                } else if let errorMessage {
                    ContentUnavailableView("无法打开管理页面", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(appState.accentColor)
                        Text("正在同步 OSM 登录会话…")
                            .font(.caption)
                            .foregroundStyle(OSMTheme.textSecondary)
                    }
                }
            }
            .navigationTitle(destination.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                await prepareSession()
            }
        }
    }

    private func prepareSession() async {
        guard let api = appState.api else {
            errorMessage = "未登录 OSM 服务器"
            return
        }
        do {
            let endpoint = try await api.currentEndpoint()
            let issued = (try? await api.issueBrowserSessionCookies()) ?? []
            self.cookies = issued
            let normalizedPath = destination.path.hasPrefix("/") ? destination.path : "/\(destination.path)"
            guard let url = URL(string: endpoint + normalizedPath) else {
                errorMessage = "页面地址无效"
                return
            }
            self.targetURL = url
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct AuthenticatedWKWebView: UIViewRepresentable {
    let url: URL
    let cookies: [HTTPCookie]
    let token: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black

        let cookieStore = config.websiteDataStore.httpCookieStore
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            cookieStore.setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) {
            var req = URLRequest(url: url)
            if !token.isEmpty {
                req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
            }
            webView.load(req)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
