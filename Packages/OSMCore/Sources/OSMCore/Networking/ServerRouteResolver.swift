import Foundation

public enum OSMServerRouteError: LocalizedError, Sendable, Equatable {
    case invalidEntryURL
    case untrustedRedirect(String)
    case missingServerIdentity
    case serverIdentityMismatch(expected: String, actual: String)
    case probeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEntryURL:
            return "服务器入口地址无效"
        case .untrustedRedirect:
            return "重定向地址不可信，请检查 HTTPS 媒体入口和直连域名"
        case .missingServerIdentity:
            return "缺少媒体服务器身份标识"
        case .serverIdentityMismatch:
            return "媒体服务器身份不一致，请核对入口地址"
        case .probeFailed(let detail):
            return detail
        }
    }
}

public struct OSMProbedInstance: Sendable, Equatable {
    public let address: String
    public let serverId: String
    public let serverName: String
    public let isOSM: Bool

    public init(address: String, serverId: String, serverName: String, isOSM: Bool = true) {
        self.address = OSMURLNormalizer.normalizeBaseURL(address)
        self.serverId = serverId
        self.serverName = serverName
        self.isOSM = isOSM
    }
}

/// Faithful Swift 6 port of `hbq0405/etkn-tv`'s `ServerRoute.java`.
///
/// Accounts and saved URIs always keep the stable user-facing entry URL
/// (e.g. `https://media.example.com`). Only the transport layer tracks transient
/// Cloudflare dynamic-port redirects (`https://direct.media.example.com:12345`,
/// `https://direct-media.example.com:12345`, or same-host port changes), while
/// strictly blocking untrusted redirect targets so tokens never leak.
public actor OSMServerRouteResolver {
    public typealias ProbeHandler = @Sendable (_ entry: String) async throws -> OSMProbedInstance
    public typealias EndpointChangeHandler = @Sendable (_ entry: String, _ endpoint: String) -> Void

    private struct RouteEntry {
        let entry: String
        let serverId: String
        var target: String?
        var checkedAt: Date?
        var lastInvalidatedAt: Date?
        var lastNotifiedTarget: String?
    }

    private let ttl: TimeInterval
    private let minReprobeInterval: TimeInterval
    private let probe: ProbeHandler
    private var onEndpointChange: EndpointChangeHandler?
    private var routes: [String: RouteEntry] = [:]

    public init(
        ttl: TimeInterval = 120,
        minReprobeInterval: TimeInterval = 5,
        onEndpointChange: EndpointChangeHandler? = nil,
        probe: @escaping ProbeHandler
    ) {
        self.ttl = ttl
        self.minReprobeInterval = minReprobeInterval
        self.onEndpointChange = onEndpointChange
        self.probe = probe
    }

    public func setEndpointChangeHandler(_ handler: EndpointChangeHandler?) {
        self.onEndpointChange = handler
    }

    /// Validates a public `/api/health` redirect target against `etkn-tv`'s strict rules:
    /// - Both entry and redirect target must be `https://`
    /// - No userinfo, query, or fragment
    /// - Explicit valid port (`1...65535`)
    /// - Target host must equal entry host, `direct.<host>`, or (for multi-label hosts) `direct-<host>`
    /// - Target path must equal `<entryPath>/api/health`
    /// - Resulting origin must differ from entry origin
    public static func validatedRedirectDestination(entry: String, location: String) throws -> String {
        let normalizedEntry = OSMURLNormalizer.normalizeBaseURL(entry)
        guard let from = URL(string: normalizedEntry),
              let to = URL(string: location),
              from.scheme?.lowercased() == "https",
              to.scheme?.lowercased() == "https",
              let fromHost = from.host?.lowercased(), !fromHost.isEmpty,
              let toHost = to.host?.lowercased(), !toHost.isEmpty,
              to.user == nil, to.password == nil,
              to.query == nil, to.fragment == nil,
              let port = to.port, (1...65535).contains(port) else {
            throw OSMServerRouteError.untrustedRedirect(location)
        }

        let hostAllowed: Bool = {
            if fromHost == toHost { return true }
            if "direct.\(fromHost)" == toHost { return true }
            if fromHost.firstIndex(of: ".") != fromHost.lastIndex(of: "."),
               "direct-\(fromHost)" == toHost {
                return true
            }
            return false
        }()

        let fromBasePath = from.path == "/" ? "" : from.path
        let expectedPath = "\(fromBasePath)/api/health"
        guard hostAllowed, to.path == expectedPath else {
            throw OSMServerRouteError.untrustedRedirect(location)
        }

        let destination = "https://\(toHost):\(port)\(fromBasePath)"
        guard let destURL = URL(string: destination), !OSMURLNormalizer.sameOrigin(from, destURL) else {
            throw OSMServerRouteError.untrustedRedirect(location)
        }
        return destination
    }

    public func restore(entry: String, serverId: String) {
        let normalized = OSMURLNormalizer.normalizeBaseURL(entry)
        guard !serverId.isEmpty, normalized.lowercased().hasPrefix("https://") else { return }
        if routes[normalized] == nil {
            routes[normalized] = RouteEntry(
                entry: normalized,
                serverId: serverId,
                target: nil,
                checkedAt: nil,
                lastInvalidatedAt: nil,
                lastNotifiedTarget: nil
            )
        }
    }

    public func register(entry: String, instance: OSMProbedInstance) throws {
        let normalized = OSMURLNormalizer.normalizeBaseURL(entry)
        if !instance.serverId.isEmpty && normalized.lowercased().hasPrefix("https://") {
            restore(entry: normalized, serverId: instance.serverId)
        } else if normalized != instance.address {
            guard !instance.serverId.isEmpty else {
                throw OSMServerRouteError.missingServerIdentity
            }
            restore(entry: normalized, serverId: instance.serverId)
        }
        guard var route = routes[normalized] else { return }
        if route.serverId != instance.serverId {
            route.target = nil
            route.checkedAt = nil
            routes[normalized] = route
            throw OSMServerRouteError.serverIdentityMismatch(expected: route.serverId, actual: instance.serverId)
        }
        let changed = route.lastNotifiedTarget != instance.address
        route.target = instance.address
        route.checkedAt = Date()
        route.lastNotifiedTarget = instance.address
        routes[normalized] = route
        if changed {
            onEndpointChange?(normalized, instance.address)
        }
    }

    public func endpoint(for entry: String, failedTarget: String? = nil, now: Date = Date()) async throws -> String {
        let normalized = OSMURLNormalizer.normalizeBaseURL(entry)
        guard var route = routes[normalized] else {
            return normalized
        }
        if let failedTarget, route.target == failedTarget {
            route.target = nil
            route.checkedAt = nil
            route.lastInvalidatedAt = now
            routes[normalized] = route
        }
        if let cached = route.target, let checkedAt = route.checkedAt, now.timeIntervalSince(checkedAt) < ttl {
            return cached
        }
        let instance = try await probe(normalized)
        if instance.serverId != route.serverId {
            route.target = nil
            route.checkedAt = nil
            routes[normalized] = route
            throw OSMServerRouteError.serverIdentityMismatch(expected: route.serverId, actual: instance.serverId)
        }
        let changed = route.lastNotifiedTarget != instance.address
        route.target = instance.address
        route.checkedAt = now
        route.lastNotifiedTarget = instance.address
        routes[normalized] = route
        if changed {
            onEndpointChange?(normalized, instance.address)
        }
        return instance.address
    }

    @discardableResult
    public func invalidate(
        entry: String,
        failedTarget: String,
        force: Bool = true,
        now: Date = Date()
    ) -> Bool {
        let normalized = OSMURLNormalizer.normalizeBaseURL(entry)
        guard var route = routes[normalized] else { return false }
        if let current = route.target, current != failedTarget {
            return false
        }
        if !force, let lastInv = route.lastInvalidatedAt, now.timeIntervalSince(lastInv) < minReprobeInterval {
            return false
        }
        route.target = nil
        route.checkedAt = nil
        route.lastInvalidatedAt = now
        routes[normalized] = route
        return true
    }
}
