import Foundation

public enum OSMHomeEvent: Sendable, Equatable {
    case home(revision: String)
    case items(rawJSON: String)
    case authExpired
}

/// Foreground SSE client mirroring `hbq0405/etkn-tv`'s `HomeUpdates.java`.
/// Connects to `GET /api/tv/Users/{user_id}/Home/Events` (optionally scoped by `ItemId`)
/// and yields live server-push refresh events without polling.
public struct OSMHomeEventsStream: Sendable {
    private let api: OSMAPIClient
    private let session: URLSession

    public init(api: OSMAPIClient, session: URLSession = .shared) {
        self.api = api
        self.session = session
    }

    public func events(itemId: String? = nil) -> AsyncStream<OSMHomeEvent> {
        AsyncStream { continuation in
            let redirectDelegate = OSMSameOriginRedirectDelegate()
            let task = Task {
                while !Task.isCancelled {
                    var attemptedBase: String?
                    do {
                        let base = try await api.currentEndpoint()
                        attemptedBase = base
                        let userPath = await api.encodedUserPath
                        let token = await api.accessToken
                        let identity = api.identity

                        guard !token.isEmpty else {
                            continuation.yield(.authExpired)
                            continuation.finish()
                            return
                        }

                        var comps = URLComponents(string: "\(base)\(userPath)/Home/Events")
                        if let itemId, !itemId.isEmpty {
                            comps?.queryItems = [URLQueryItem(name: "ItemId", value: itemId)]
                        }
                        guard let url = comps?.url else { break }

                        var req = URLRequest(url: url)
                        req.httpMethod = "GET"
                        req.timeoutInterval = 30
                        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                        for (k, v) in identity.headers(token: token) {
                            req.setValue(v, forHTTPHeaderField: k)
                        }

                        let (bytes, response) = try await session.bytes(for: req, delegate: redirectDelegate)
                        guard let http = response as? HTTPURLResponse else {
                            _ = await api.invalidateEndpoint(failedTarget: base, force: false)
                            try await Task.sleep(for: .seconds(3))
                            continue
                        }
                        if http.statusCode == 401 {
                            continuation.yield(.authExpired)
                            continuation.finish()
                            return
                        }
                        guard http.statusCode == 200 else {
                            _ = await api.invalidateEndpoint(failedTarget: base, force: false)
                            try await Task.sleep(for: .seconds(3))
                            continue
                        }

                        var currentEvent = ""
                        var currentData = ""
                        // Not `bytes.lines`: that leaves out the empty lines which end an event.
                        var lineBytes: [UInt8] = []
                        for try await byte in bytes {
                            if Task.isCancelled { break }
                            guard byte == UInt8(ascii: "\n") else {
                                if byte != UInt8(ascii: "\r") { lineBytes.append(byte) }
                                continue
                            }
                            let line = String(decoding: lineBytes, as: UTF8.self)
                            lineBytes.removeAll()
                            if line.hasPrefix("event:") {
                                currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                            } else if line.hasPrefix("data:") {
                                let chunk = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                                currentData = currentData.isEmpty ? chunk : "\(currentData)\n\(chunk)"
                            } else if line.isEmpty {
                                if let parsed = Self.parseEvent(event: currentEvent, data: currentData, scopedItemId: itemId) {
                                    continuation.yield(parsed)
                                    if parsed == .authExpired {
                                        continuation.finish()
                                        return
                                    }
                                }
                                currentEvent = ""
                                currentData = ""
                            }
                        }
                        if !Task.isCancelled {
                            // Stream closed cleanly (e.g. server restart or dynamic port switch); allow throttled re-probe.
                            _ = await api.invalidateEndpoint(failedTarget: base, force: false)
                        }
                    } catch {
                        if Task.isCancelled { break }
                        if let failedBase = attemptedBase {
                            _ = await api.invalidateEndpoint(failedTarget: failedBase, force: false)
                        }
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static func parseEvent(event: String, data: String, scopedItemId: String?) -> OSMHomeEvent? {
        if event == "auth-expired" {
            return .authExpired
        }
        guard !data.isEmpty else { return nil }
        let expected = (scopedItemId ?? "").isEmpty ? "home" : "items"
        guard event == expected else { return nil }

        if expected == "home" {
            struct RevisionPayload: Decodable { let revision: String? }
            let revision = (try? JSONDecoder().decode(RevisionPayload.self, from: Data(data.utf8)))?.revision ?? data
            return .home(revision: revision)
        }
        return .items(rawJSON: data)
    }
}
