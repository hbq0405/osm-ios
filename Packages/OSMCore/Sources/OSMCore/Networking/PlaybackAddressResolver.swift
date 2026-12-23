import Foundation

public enum OSMPlaybackAddressError: LocalizedError, Sendable, Equatable {
    case missingDirectURL
    case invalidAddress
    case crossOriginStreamRejected
    case crossOriginSubtitleRejected

    public var errorDescription: String? {
        switch self {
        case .missingDirectURL:
            return "服务器未返回可播放流地址"
        case .invalidAddress:
            return "服务器返回了无效播放地址"
        case .crossOriginStreamRejected:
            return "播放地址与当前服务器不同源，已拦截"
        case .crossOriginSubtitleRejected:
            return "字幕地址不属于当前服务器"
        }
    }
}

/// Faithful Swift port of `etkn-tv`'s `PlaybackAddress.java` plus OSM web image/subtitle URL builders.
public enum OSMPlaybackAddressResolver {
    /// Constructs origin-isolated HTTP headers for initial media requests (video, ISO, and audio).
    /// - Same-origin targets (verified OSM endpoint): receive full identity headers + `X-Emby-Token`.
    /// - External targets (e.g. external Blu-ray ISO URLs or direct CDN links): receive ONLY the
    ///   non-sensitive `User-Agent` (preserving 115 UA compatibility while preventing credential leakage).
    public static func mediaRequestHeaders(
        for targetURL: URL,
        serverBaseURL: String,
        identity: OSMClientIdentity,
        token: String
    ) -> [String: String] {
        let normalizedServer = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        guard let serverURL = URL(string: normalizedServer),
              OSMURLNormalizer.sameOrigin(targetURL, serverURL) else {
            return identity.nonSensitiveHeaders
        }
        return identity.headers(token: token)
    }

    public static func resolveStreamURL(
        source: OSMMediaSource,
        serverBaseURL: String,
        token: String,
        userId: String
    ) throws -> URL {
        let normalizedServer = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        guard let serverURL = URL(string: normalizedServer) else {
            throw OSMPlaybackAddressError.invalidAddress
        }

        let rawCandidate: String
        if source.isISO, let path = source.path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            rawCandidate = path
        } else if let direct = source.directStreamUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
            rawCandidate = direct
        } else {
            throw OSMPlaybackAddressError.missingDirectURL
        }

        let fullString: String
        if rawCandidate.hasPrefix("/") {
            fullString = normalizedServer + rawCandidate
        } else if rawCandidate.lowercased().hasPrefix("http://") || rawCandidate.lowercased().hasPrefix("https://") {
            fullString = rawCandidate
        } else {
            fullString = normalizedServer + "/" + rawCandidate
        }

        guard let resolved = URL(string: fullString),
              let scheme = resolved.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw OSMPlaybackAddressError.invalidAddress
        }

        if !source.isISO && !OSMURLNormalizer.sameOrigin(resolved, serverURL) {
            throw OSMPlaybackAddressError.crossOriginStreamRejected
        }

        if source.isISO && OSMURLNormalizer.sameOrigin(resolved, serverURL) {
            var components = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
            var queryItems = components?.queryItems ?? []
            if !token.isEmpty && !queryItems.contains(where: { $0.name == "X-Emby-Token" }) {
                queryItems.append(URLQueryItem(name: "X-Emby-Token", value: token))
            }
            if !userId.isEmpty && !queryItems.contains(where: { $0.name == "UserId" }) {
                queryItems.append(URLQueryItem(name: "UserId", value: userId))
            }
            components?.queryItems = queryItems
            if let finalURL = components?.url {
                return finalURL
            }
        }
        return resolved
    }

    public static func resolveSubtitleURL(
        rawPath: String,
        serverBaseURL: String,
        token: String
    ) throws -> URL {
        let normalizedServer = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        guard let serverURL = URL(string: normalizedServer) else {
            throw OSMPlaybackAddressError.invalidAddress
        }
        let fullString: String
        if rawPath.hasPrefix("/") {
            fullString = normalizedServer + rawPath
        } else if rawPath.lowercased().hasPrefix("http://") || rawPath.lowercased().hasPrefix("https://") {
            fullString = rawPath
        } else {
            fullString = normalizedServer + "/" + rawPath
        }
        guard let url = URL(string: fullString), OSMURLNormalizer.sameOrigin(url, serverURL) else {
            throw OSMPlaybackAddressError.crossOriginSubtitleRejected
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw OSMPlaybackAddressError.invalidAddress
        }
        var items = (components.queryItems ?? []).filter { $0.name != "UserId" && $0.name != "X-Emby-Token" }
        if !token.isEmpty {
            items.append(URLQueryItem(name: "X-Emby-Token", value: token))
        }
        components.queryItems = items
        guard let finalURL = components.url else {
            throw OSMPlaybackAddressError.invalidAddress
        }
        return finalURL
    }

    /// Portrait of a cast or crew member; `nil` when the server has none.
    public static func personImageURL(serverBaseURL: String, token: String, person: OSMPersonCredit, maxWidth: Int) -> URL? {
        guard let id = person.rawId, !id.isEmpty, let tag = person.primaryImageTag, !tag.isEmpty else { return nil }
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        return taggedImageURL(base: base, token: token, itemId: id, type: "Primary", tag: tag, maxWidth: maxWidth)
    }

    private static func taggedImageURL(base: String, token: String, itemId: String, type: String, tag: String, maxWidth: Int) -> URL? {
        let encodedId = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        var comps = URLComponents(string: "\(base)/api/tv/Items/\(encodedId)/Images/\(type)")
        var query: [URLQueryItem] = [
            URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90")
        ]
        if !token.isEmpty {
            query.append(URLQueryItem(name: "X-Emby-Token", value: token))
        }
        comps?.queryItems = query
        return comps?.url
    }

    public static func imageURL(
        serverBaseURL: String,
        token: String,
        item: OSMMediaItem,
        type: String = "Primary",
        maxWidth: Int = 480
    ) -> URL? {
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        if type == "Primary", item.type == "Audio", let hash = item.artworkHash, !hash.isEmpty {
            var comps = URLComponents(string: "\(base)/api/image_proxy")
            comps?.queryItems = [
                URLQueryItem(name: "cache", value: hash),
                URLQueryItem(name: "maxWidth", value: String(maxWidth))
            ]
            return comps?.url
        }

        let targetId: String
        let tag: String?
        if type == "Backdrop" {
            if let direct = item.backdropImageTags?.first, !direct.isEmpty {
                targetId = item.id
                tag = direct
            } else if let parentId = item.parentBackdropItemId,
                      let parentTag = item.parentBackdropImageTags?.first, !parentTag.isEmpty {
                targetId = parentId
                tag = parentTag
            } else {
                targetId = item.id
                tag = item.imageTags?["Backdrop"]
            }
        } else if type == "Logo", item.imageTags?["Logo"]?.isEmpty != false, let parentId = item.parentLogoItemId {
            targetId = parentId
            tag = item.parentLogoImageTag
        } else {
            targetId = item.id
            tag = item.imageTags?[type] ?? (type == "Primary" ? item.primaryImageTag : nil)
        }

        if let tag, !tag.isEmpty {
            return taggedImageURL(base: base, token: token, itemId: targetId, type: type, tag: tag, maxWidth: maxWidth)
        }

        // Emby/OSM Photo items may omit `ImageTags["Primary"]` while still serving `/Images/Primary`.
        if type == "Primary", item.type == "Photo" {
            let encodedId = targetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? targetId
            var comps = URLComponents(string: "\(base)/api/tv/Items/\(encodedId)/Images/Primary")
            var query: [URLQueryItem] = [
                URLQueryItem(name: "maxWidth", value: String(maxWidth)),
                URLQueryItem(name: "quality", value: "92")
            ]
            if !token.isEmpty {
                query.append(URLQueryItem(name: "X-Emby-Token", value: token))
            }
            comps?.queryItems = query
            return comps?.url
        }

        return nil
    }

    /// A picture of TMDb, fetched by the server: the phone may have no way to reach TMDb itself.
    /// - Parameters:
    ///   - path: as TMDb gives it. Some posters come from elsewhere and are complete addresses.
    ///   - tmdbSize: one of the sizes TMDb has, like `w342`.
    public static func tmdbProxyImageURL(serverBaseURL: String, path: String, tmdbSize: String, maxWidth: Int) -> URL? {
        if path.isEmpty { return nil }
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        let isComplete = path.hasPrefix("https://") || path.hasPrefix("http://")
        var comps = URLComponents(string: "\(base)/api/image_proxy")
        comps?.queryItems = [
            URLQueryItem(name: "url", value: isComplete ? path : "https://image.tmdb.org/t/p/\(tmdbSize)\(path)"),
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
        ]
        // A plus sign would arrive as a space.
        let query = comps?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        comps?.percentEncodedQuery = query
        return comps?.url
    }

    public static func previewThumbnailURL(
        serverBaseURL: String,
        token: String,
        itemId: String,
        mediaSourceId: String,
        frame: OSMPreviewThumbnails.Frame
    ) -> URL? {
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        let encodedId = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
        var comps = URLComponents(string: "\(base)/api/tv/Items/\(encodedId)/PreviewThumbnails/\(frame.index)")
        var query = [
            URLQueryItem(name: "MediaSourceId", value: mediaSourceId),
            URLQueryItem(name: "tag", value: frame.imageTag)
        ]
        if !token.isEmpty {
            query.append(URLQueryItem(name: "X-Emby-Token", value: token))
        }
        comps?.queryItems = query
        return comps?.url
    }

    public static func musicGroupArtworkURL(
        serverBaseURL: String,
        token: String,
        group: OSMMusicGroup,
        maxWidth: Int = 400
    ) -> URL? {
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        if let hash = group.artworkHash, !hash.isEmpty {
            var comps = URLComponents(string: "\(base)/api/image_proxy")
            var query: [URLQueryItem] = [
                URLQueryItem(name: "cache", value: hash),
                URLQueryItem(name: "maxWidth", value: String(maxWidth))
            ]
            if group.kind == "artists" {
                query.append(URLQueryItem(name: "variantGroup", value: "avatar"))
            }
            comps?.queryItems = query
            return comps?.url
        }
        if group.kind == "artists", let artistImg = group.artistImage {
            let encodedId = artistImg.itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? artistImg.itemId
            var comps = URLComponents(string: "\(base)/api/tv/Items/\(encodedId)/Images/Backdrop/\(artistImg.index)")
            var query: [URLQueryItem] = [
                URLQueryItem(name: "tag", value: artistImg.tag),
                URLQueryItem(name: "maxWidth", value: String(maxWidth))
            ]
            if !token.isEmpty {
                query.append(URLQueryItem(name: "X-Emby-Token", value: token))
            }
            comps?.queryItems = query
            return comps?.url
        }
        if let itemId = group.representativeItemId, !itemId.isEmpty,
           let tag = group.imageTags?["Primary"] ?? group.primaryImageTag, !tag.isEmpty {
            let encodedId = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
            var comps = URLComponents(string: "\(base)/api/tv/Items/\(encodedId)/Images/Primary")
            var query: [URLQueryItem] = [
                URLQueryItem(name: "tag", value: tag),
                URLQueryItem(name: "maxWidth", value: String(maxWidth)),
                URLQueryItem(name: "quality", value: "90")
            ]
            if !token.isEmpty {
                query.append(URLQueryItem(name: "X-Emby-Token", value: token))
            }
            comps?.queryItems = query
            return comps?.url
        }
        return nil
    }

    public static func audioStreamURL(
        serverBaseURL: String,
        token: String,
        userId: String,
        itemId: String,
        source: OSMMediaSource,
        playSessionId: String,
        forceFLAC: Bool = false
    ) throws -> URL {
        if forceFLAC {
            let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
            let encodedId = itemId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemId
            guard var comps = URLComponents(string: "\(base)/api/tv/Audio/\(encodedId)/stream") else {
                throw OSMPlaybackAddressError.invalidAddress
            }
            var query: [URLQueryItem] = [
                URLQueryItem(name: "Format", value: "flac"),
                URLQueryItem(name: "MediaSourceId", value: source.id)
            ]
            if !playSessionId.isEmpty {
                query.append(URLQueryItem(name: "PlaySessionId", value: playSessionId))
            }
            if !token.isEmpty {
                query.append(URLQueryItem(name: "X-Emby-Token", value: token))
            }
            comps.queryItems = query
            guard let url = comps.url else {
                throw OSMPlaybackAddressError.invalidAddress
            }
            return url
        }
        return try resolveStreamURL(
            source: source,
            serverBaseURL: serverBaseURL,
            token: token,
            userId: userId
        )
    }

    public static func photoImageURL(
        serverBaseURL: String,
        token: String,
        userId: String,
        photoId: Int,
        size: OSMPhotoImageSize = .small
    ) -> URL? {
        guard !userId.isEmpty else { return nil }
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        let encodedUser = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        var comps = URLComponents(string: "\(base)/api/tv/Users/\(encodedUser)/Photos/\(photoId)/Image")
        var query: [URLQueryItem] = [
            URLQueryItem(name: "size", value: size.rawValue)
        ]
        if !token.isEmpty {
            query.append(URLQueryItem(name: "api_key", value: token))
        }
        comps?.queryItems = query
        return comps?.url
    }

    public static func photoFaceThumbURL(
        serverBaseURL: String,
        token: String,
        userId: String,
        faceId: Int
    ) -> URL? {
        guard !userId.isEmpty else { return nil }
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        let encodedUser = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        var comps = URLComponents(string: "\(base)/api/tv/Users/\(encodedUser)/Photos/Faces/\(faceId)/Thumb")
        if !token.isEmpty {
            comps?.queryItems = [URLQueryItem(name: "api_key", value: token)]
        }
        return comps?.url
    }

    public static func userAvatarURL(
        serverBaseURL: String,
        token: String,
        userId: String,
        imageTag: String?
    ) -> URL? {
        guard let imageTag, !imageTag.isEmpty else { return nil }
        let base = OSMURLNormalizer.normalizeBaseURL(serverBaseURL)
        let encodedId = userId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userId
        var comps = URLComponents(string: "\(base)/api/tv/Users/\(encodedId)/Images/Primary")
        var query = [URLQueryItem(name: "tag", value: imageTag)]
        if !token.isEmpty {
            query.append(URLQueryItem(name: "X-Emby-Token", value: token))
        }
        comps?.queryItems = query
        return comps?.url
    }
}
