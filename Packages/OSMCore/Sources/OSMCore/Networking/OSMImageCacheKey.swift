import Foundation

public enum OSMImageCacheKey {
    private static let credentialNames: Set<String> = ["x-emby-token", "api_key"]

    /// Cache identity of a server image: independent of the token and of the (dynamic) host and port,
    /// but partitioned by server and user so accounts never read each other's cached images.
    /// Returns `nil` when there is no account scope, in which case the image must not be cached.
    public static func make(url: URL, scope: OSMPreferenceScope) -> String? {
        guard scope != .global,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let query = (components.percentEncodedQueryItems ?? [])
            .filter { !credentialNames.contains($0.name.lowercased()) }
            .map { "\($0.name)=\($0.value ?? "")" }
            .sorted()
            .joined(separator: "&")
        return "\(scope.key)|\(components.percentEncodedPath)?\(query)"
    }
}
