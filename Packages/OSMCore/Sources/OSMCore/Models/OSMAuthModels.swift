import Foundation

public struct OSMServerPublicInfo: Sendable, Codable, Equatable {
    public let id: String
    public let serverName: String
    public let productName: String?
    public let version: String?
    public let localAddress: String?
    public let tvApiVersion: Int?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case serverName = "ServerName"
        case productName = "ProductName"
        case version = "Version"
        case localAddress = "LocalAddress"
        case tvApiVersion = "TvApiVersion"
    }

    public var isOSMServer: Bool {
        guard let product = productName?.lowercased() else { return tvApiVersion != nil }
        return product == "etkn" || product.contains("osm") || product.contains("onestop") || tvApiVersion != nil
    }
}

public struct OSMTVDiscoveryInfo: Sendable, Codable, Equatable {
    public let productName: String?
    public let mediaServerAddress: String?
    public let mediaServerPort: Int?
    public let apiPort: Int?

    enum CodingKeys: String, CodingKey {
        case productName = "ProductName"
        case mediaServerAddress = "MediaServerAddress"
        case mediaServerPort = "MediaServerPort"
        case apiPort = "ApiPort"
    }
}

public struct OSMServerBranding: Sendable, Codable, Equatable {
    public let serverName: String?
    public let mode: String?
    public let themeColor: String?

    enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
        case mode
        case themeColor = "theme_color"
    }
}

public struct OSMServerAppearance: Sendable, Codable, Equatable {
    public let revision: String?
    public let mode: String?
    public let themeColor: String?
    public let backgroundUrl: String?
    public let glassOpacity: Double?

    enum CodingKeys: String, CodingKey {
        case revision
        case mode
        case themeColor = "theme_color"
        case backgroundUrl = "background_url"
        case glassOpacity = "glass_opacity"
    }
}

public struct OSMUserPolicy: Sendable, Codable, Equatable {
    public let isAdministrator: Bool
    public let isDisabled: Bool
    public let enableAllFolders: Bool
    public let enableMediaPlayback: Bool
    public let enableContentDeletion: Bool

    enum CodingKeys: String, CodingKey {
        case isAdministrator = "IsAdministrator"
        case isDisabled = "IsDisabled"
        case enableAllFolders = "EnableAllFolders"
        case enableMediaPlayback = "EnableMediaPlayback"
        case enableContentDeletion = "EnableContentDeletion"
    }

    public init(
        isAdministrator: Bool = false,
        isDisabled: Bool = false,
        enableAllFolders: Bool = false,
        enableMediaPlayback: Bool = true,
        enableContentDeletion: Bool = false
    ) {
        self.isAdministrator = isAdministrator
        self.isDisabled = isDisabled
        self.enableAllFolders = enableAllFolders
        self.enableMediaPlayback = enableMediaPlayback
        self.enableContentDeletion = enableContentDeletion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isAdministrator = try c.decodeIfPresent(Bool.self, forKey: .isAdministrator) ?? false
        isDisabled = try c.decodeIfPresent(Bool.self, forKey: .isDisabled) ?? false
        enableAllFolders = try c.decodeIfPresent(Bool.self, forKey: .enableAllFolders) ?? false
        enableMediaPlayback = try c.decodeIfPresent(Bool.self, forKey: .enableMediaPlayback) ?? true
        enableContentDeletion = try c.decodeIfPresent(Bool.self, forKey: .enableContentDeletion) ?? false
    }
}

public struct OSMTVPermissions: Sendable, Codable, Equatable {
    public let canDiscover: Bool
    public let canRefreshMetadata: Bool
    public let canDeleteMedia: Bool

    enum CodingKeys: String, CodingKey {
        case canDiscover = "CanDiscover"
        case canRefreshMetadata = "CanRefreshMetadata"
        case canDeleteMedia = "CanDeleteMedia"
    }

    public init(canDiscover: Bool = false, canRefreshMetadata: Bool = false, canDeleteMedia: Bool = false) {
        self.canDiscover = canDiscover
        self.canRefreshMetadata = canRefreshMetadata
        self.canDeleteMedia = canDeleteMedia
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        canDiscover = try c.decodeIfPresent(Bool.self, forKey: .canDiscover) ?? false
        canRefreshMetadata = try c.decodeIfPresent(Bool.self, forKey: .canRefreshMetadata) ?? false
        canDeleteMedia = try c.decodeIfPresent(Bool.self, forKey: .canDeleteMedia) ?? false
    }
}

public struct OSMUser: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let serverId: String?
    public let primaryImageTag: String?
    public let policy: OSMUserPolicy
    public let tvPermissions: OSMTVPermissions?
    public let privateAccount: Bool
    public let hasMusicLibrary: Bool

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case serverId = "ServerId"
        case primaryImageTag = "PrimaryImageTag"
        case policy = "Policy"
        case tvPermissions = "TvPermissions"
        case privateAccount = "PrivateAccount"
        case hasMusicLibrary = "HasMusicLibrary"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "OSM"
        serverId = try c.decodeIfPresent(String.self, forKey: .serverId)
        primaryImageTag = try c.decodeIfPresent(String.self, forKey: .primaryImageTag)
        policy = try c.decodeIfPresent(OSMUserPolicy.self, forKey: .policy) ?? OSMUserPolicy()
        tvPermissions = try c.decodeIfPresent(OSMTVPermissions.self, forKey: .tvPermissions)
        privateAccount = try c.decodeIfPresent(Bool.self, forKey: .privateAccount) ?? false
        hasMusicLibrary = try c.decodeIfPresent(Bool.self, forKey: .hasMusicLibrary) ?? false
    }
}

public struct OSMAuthResponse: Sendable, Codable, Equatable {
    public let user: OSMUser
    public let accessToken: String
    public let serverId: String?
    public let privateAccount: Bool?

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
        case serverId = "ServerId"
        case privateAccount = "PrivateAccount"
    }
}
