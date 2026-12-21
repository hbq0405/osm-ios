import OSMCore
import OSMDesignSystem
import SwiftUI
import WebKit

/// Authenticated `WKWebView` bridge for low-frequency OSM admin/settings workflows.
/// Exchanges the active `X-Emby-Token` via `POST /api/tv/auth/browser-session` and injects
/// the issued session cookies into an account-isolated non-persistent `WKWebsiteDataStore`
/// so sessions never leak across account switches.
struct OSMWebBridgeSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let destination: OSMWebBridgeDestination
    @State private var targetURL: URL?
    @State private var originURL: URL?
    @State private var cookies: [HTTPCookie] = []
    @State private var errorMessage: String?
    @State private var reloadNonce = UUID()

    var body: some View {
        NavigationStack {
            ZStack {
                OSMTheme.canvas.ignoresSafeArea()
                if let url = targetURL, let originURL {
                    AuthenticatedWKWebView(url: url, allowedOrigin: originURL, cookies: cookies)
                        .id(reloadNonce)
                        .ignoresSafeArea(edges: .bottom)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("无法打开管理页面", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") {
                            Task { await prepareSession() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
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
            .task(id: appState.sessionID) {
                await prepareSession()
            }
        }
    }

    private func prepareSession() async {
        targetURL = nil
        originURL = nil
        cookies = []
        errorMessage = nil

        guard let sessionId = appState.sessionID, let api = appState.api else {
            errorMessage = "未登录 OSM 服务器"
            return
        }
        do {
            let endpoint = try await api.currentEndpoint()
            let issued = try await api.issueBrowserSessionCookies()
            guard !Task.isCancelled, appState.sessionID == sessionId else { return }

            guard !issued.isEmpty else {
                errorMessage = "服务器未签发有效的后台浏览器会话，请重新登录后重试"
                return
            }

            let normalizedPath = destination.path.hasPrefix("/") ? destination.path : "/\(destination.path)"
            guard let baseOrigin = URL(string: endpoint),
                  let url = URL(string: endpoint + normalizedPath),
                  OSMURLNormalizer.sameOrigin(url, baseOrigin) else {
                errorMessage = "页面地址无效或与当前服务器不同源"
                return
            }

            self.originURL = baseOrigin
            self.cookies = issued
            self.targetURL = url
            self.reloadNonce = UUID()
        } catch is CancellationError {
            return
        } catch {
            guard appState.sessionID == sessionId else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct AuthenticatedWKWebView: UIViewRepresentable {
    let url: URL
    let allowedOrigin: URL
    let cookies: [HTTPCookie]

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedOrigin: allowedOrigin)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Ephemeral per-bridge data store prevents cookies or storage from leaking across accounts.
        let isolatedStore = WKWebsiteDataStore.nonPersistent()
        config.websiteDataStore = isolatedStore

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black

        let cookieStore = isolatedStore.httpCookieStore
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            cookieStore.setCookie(cookie) { group.leave() }
        }
        group.notify(queue: .main) {
            // Rely strictly on the issued session cookies for the initial request; do not inject X-Emby-Token.
            let req = URLRequest(url: url)
            webView.load(req)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let allowedOrigin: URL

        init(allowedOrigin: URL) {
            self.allowedOrigin = allowedOrigin
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetURL = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = targetURL.scheme?.lowercased() ?? ""
            if scheme == "about" || scheme == "blob" || scheme == "data" {
                decisionHandler(.allow)
                return
            }
            // Enforce strict same-origin navigation (also blocks HTTPS -> HTTP downgrade) within authenticated WebView.
            if OSMURLNormalizer.isTrustedSameOriginRedirect(from: allowedOrigin, to: targetURL) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}
