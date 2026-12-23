import Foundation

/// Stable client identity and 115-compatible User-Agent contract.
/// OSM resolves 115 direct-play 302 URLs keyed by request User-Agent; every API
/// and media-stream request (including 302 redirects) MUST carry the exact same UA.
public struct OSMClientIdentity: Sendable, Codable, Equatable {
    public let clientName: String
    public let appVersion: String
    public let deviceId: String
    public let deviceName: String
    public let userAgent: String

    public init(
        clientName: String = "OSM iOS",
        appVersion: String = "0.2.0",
        deviceId: String,
        deviceName: String = "iPhone",
        userAgent: String? = nil
    ) {
        self.clientName = clientName
        self.appVersion = appVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.userAgent = userAgent ?? "OSM-iOS/\(appVersion) (\(deviceName))"
    }

    public var nonSensitiveHeaders: [String: String] {
        ["User-Agent": userAgent]
    }

    public func headers(token: String? = nil) -> [String: String] {
        var result: [String: String] = [
            "User-Agent": userAgent,
            "X-Emby-Client": clientName,
            "X-Emby-Device-Id": deviceId,
            "X-Emby-Device-Name": deviceName,
            "X-Emby-Version": appVersion
        ]
        if let token, !token.isEmpty {
            result["X-Emby-Token"] = token
        }
        return result
    }
}

/// Persisted server endpoint metadata so users can quickly pick or switch between multiple OSM servers.
public struct OSMSavedServer: Sendable, Codable, Identifiable, Equatable, Hashable {
    public var id: String { serverEntry.lowercased() }
    public let serverEntry: String
    public let serverId: String
    public let serverName: String
    public let lastUsedAt: Date

    public init(
        serverEntry: String,
        serverId: String,
        serverName: String,
        lastUsedAt: Date = Date()
    ) {
        self.serverEntry = OSMURLNormalizer.normalizeBaseURL(serverEntry)
        self.serverId = serverId
        self.serverName = serverName
        self.lastUsedAt = lastUsedAt
    }
}

/// Persisted server + user session metadata (token itself is stored in Keychain).
public struct OSMSavedAccount: Sendable, Codable, Identifiable, Equatable, Hashable {
    public var id: String { "\(serverEntry.lowercased())::\(userId)" }

    /// Canonical user-entered server entry URL (e.g. `https://media.example.com`).
    /// Never replaced by transient Cloudflare dynamic-port addresses.
    public let serverEntry: String
    public let serverId: String
    public let serverName: String
    public let userId: String
    public let username: String
    public let primaryImageTag: String?
    public let isAdministrator: Bool
    public let canDiscover: Bool
    public let hasMusicLibrary: Bool
    public let privateAccount: Bool
    public let lastUsedAt: Date

    public init(
        serverEntry: String,
        serverId: String,
        serverName: String,
        userId: String,
        username: String,
        primaryImageTag: String? = nil,
        isAdministrator: Bool = false,
        canDiscover: Bool = false,
        hasMusicLibrary: Bool = false,
        privateAccount: Bool = false,
        lastUsedAt: Date = Date()
    ) {
        self.serverEntry = OSMURLNormalizer.normalizeBaseURL(serverEntry)
        self.serverId = serverId
        self.serverName = serverName
        self.userId = userId
        self.username = username
        self.primaryImageTag = primaryImageTag
        self.isAdministrator = isAdministrator
        self.canDiscover = canDiscover
        self.hasMusicLibrary = hasMusicLibrary
        self.privateAccount = privateAccount
        self.lastUsedAt = lastUsedAt
    }

    /// The same account after its server was given another address or name.
    public func moved(to server: OSMSavedServer) -> OSMSavedAccount {
        OSMSavedAccount(
            serverEntry: server.serverEntry,
            serverId: server.serverId,
            serverName: server.serverName,
            userId: userId,
            username: username,
            primaryImageTag: primaryImageTag,
            isAdministrator: isAdministrator,
            canDiscover: canDiscover,
            hasMusicLibrary: hasMusicLibrary,
            privateAccount: privateAccount,
            lastUsedAt: lastUsedAt
        )
    }
}

public enum OSMURLNormalizer {
    public static func normalizeBaseURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") {
            value.removeLast()
        }
        if !value.isEmpty && !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://\(value)"
        }
        return value
    }

    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let ls = lhs.scheme?.lowercased(), let rs = rhs.scheme?.lowercased(), ls == rs,
              let lh = lhs.host?.lowercased(), let rh = rhs.host?.lowercased(), lh == rh else {
            return false
        }
        return effectivePort(lhs) == effectivePort(rhs)
    }

    /// Strict redirect validation for credentialed requests (auth, API, SSE, browser-session).
    /// Disallows scheme downgrades (HTTPS -> HTTP), cross-host redirects, port changes, and embedded userinfo.
    public static func isTrustedSameOriginRedirect(from source: URL, to destination: URL) -> Bool {
        guard let destScheme = destination.scheme?.lowercased(),
              destScheme == "http" || destScheme == "https",
              destination.user == nil,
              destination.password == nil else {
            return false
        }
        return sameOrigin(source, destination)
    }

    public static func effectivePort(_ url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "https" ? 443 : 80
    }

    /// Heuristic check to distinguish LAN/loopback/VPN hosts from public domains for UI cleartext warnings.
    public static func isPrivateOrLocalHost(_ rawHost: String) -> Bool {
        let trimmed = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !trimmed.isEmpty else { return false }

        if trimmed == "localhost" || trimmed == "::1" || trimmed.hasSuffix(".local") || trimmed.hasSuffix(".lan") || trimmed.hasSuffix(".internal") {
            return true
        }
        if trimmed.hasPrefix("fe80:") || trimmed.hasPrefix("fc") || trimmed.hasPrefix("fd") {
            return trimmed.contains(":")
        }

        let octets = trimmed.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
            let a = octets[0], b = octets[1]
            if a == 10 || a == 127 { return true }
            if a == 192 && b == 168 { return true }
            if a == 169 && b == 254 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            // RFC 6598 CGNAT / Tailscale 100.64.0.0/10
            if a == 100 && (64...127).contains(b) { return true }
        }
        return false
    }
}
