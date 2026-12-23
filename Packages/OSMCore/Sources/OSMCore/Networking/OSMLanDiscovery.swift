import Darwin
import Foundation

public struct OSMDiscoveredServer: Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let address: String
}

/// Finds servers by asking every address of the local network, as the TV app does. They do not announce themselves.
public enum OSMLanDiscovery {
    typealias Reader = @Sendable (_ url: String) async throws -> Data

    /// The media service in its usual places, then the admin page, which knows where the media service is.
    static let ports = [8097, 8096, 5257]

    /// The addresses of the local networks this device is in. Empty without one, e.g. on cellular.
    public static func localHosts() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var hosts: [String] = []
        for interface in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let interface = interface?.pointee,
                  // Neither cellular nor VPN, which also have private addresses; "bridge" is the personal hotspot.
                  case let name = String(cString: interface.ifa_name), name.hasPrefix("en") || name.hasPrefix("bridge"),
                  interface.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = ipv4(interface.ifa_addr), let mask = ipv4(interface.ifa_netmask) else { continue }
            for host in Self.hosts(around: address, prefix: mask.nonzeroBitCount) where !hosts.contains(host) {
                hosts.append(host)
            }
        }
        return hosts
    }

    private static func ipv4(_ address: UnsafeMutablePointer<sockaddr>?) -> UInt32? {
        guard let address, address.pointee.sa_family == UInt8(AF_INET) else { return nil }
        return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
    }

    /// At most the 254 addresses next to it: a larger network would take minutes.
    static func hosts(around address: UInt32, prefix: Int) -> [String] {
        func text(_ ip: UInt32) -> String { "\(ip >> 24).\(ip >> 16 & 255).\(ip >> 8 & 255).\(ip & 255)" }
        guard (1...30).contains(prefix), OSMURLNormalizer.isPrivateOrLocalHost(text(address)),
              address >> 16 != 0xA9FE else { return [] } // 169.254: no network has given it an address.
        let mask = UInt32.max << (32 - max(24, prefix))
        let base = address & mask
        return (base + 1..<base | ~mask).map(text)
    }

    /// Each server once, as soon as it is found. Cancelling the consumer ends the search.
    public static func servers(on hosts: [String]) -> AsyncStream<OSMDiscoveredServer> {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
        return AsyncStream { continuation in
            let task = Task {
                await search(hosts, read: { url in
                    guard let url = URL(string: url) else { throw OSMServerRouteError.invalidEntryURL }
                    let (data, response) = try await session.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw OSMServerRouteError.probeFailed("") }
                    return data
                }, found: { continuation.yield($0) })
                session.invalidateAndCancel()
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func search(_ hosts: [String], read: @escaping Reader, found: (OSMDiscoveredServer) -> Void) async {
        await withTaskGroup(of: [OSMDiscoveredServer].self) { group in
            var waiting = hosts.makeIterator()
            func searchNext() {
                guard !Task.isCancelled, let host = waiting.next() else { return }
                group.addTask {
                    await withTaskGroup(of: OSMDiscoveredServer?.self) { group in
                        for port in ports {
                            group.addTask { try? await server(at: host, port: port, read: read) }
                        }
                        return await group.reduce(into: []) { if let server = $1 { $0.append(server) } }
                    }
                }
            }
            for _ in 0..<32 { searchNext() }
            // The same server answers on several ports, and perhaps on several addresses.
            var ids: Set<String> = []
            while let servers = await group.next() {
                for server in servers where ids.insert(server.id).inserted { found(server) }
                searchNext()
            }
        }
    }

    private static func server(at host: String, port: Int, read: Reader) async throws -> OSMDiscoveredServer {
        let entry = "http://\(host):\(port)"
        let server = try await identify(entry, read: read)
        guard let data = try? await read(entry + "/api/system/tv-discovery"),
              let connection = try? JSONDecoder().decode(OSMTVDiscoveryInfo.self, from: data) else { return server }
        let media: String
        if let advertised = connection.mediaServerAddress, URL(string: advertised)?.host == host {
            media = OSMURLNormalizer.normalizeBaseURL(advertised)
        } else if port == connection.apiPort ?? 5257, let mediaPort = connection.mediaServerPort {
            media = "http://\(host):\(mediaPort)"
        } else {
            return server
        }
        guard media != entry else { return server }
        let target = try await identify(media, read: read)
        guard target.id == server.id else {
            throw OSMServerRouteError.serverIdentityMismatch(expected: server.id, actual: target.id)
        }
        return target
    }

    private static func identify(_ address: String, read: Reader) async throws -> OSMDiscoveredServer {
        struct Health: Decodable { let status: String }
        let health = try JSONDecoder().decode(Health.self, from: await read(address + "/api/health"))
        let info = try JSONDecoder().decode(OSMServerPublicInfo.self, from: await read(address + "/api/tv/System/Info/Public"))
        guard health.status == "ok", info.isOSMServer, !info.id.isEmpty else { throw OSMServerRouteError.missingServerIdentity }
        return OSMDiscoveredServer(id: info.id, name: info.serverName, address: address)
    }
}
