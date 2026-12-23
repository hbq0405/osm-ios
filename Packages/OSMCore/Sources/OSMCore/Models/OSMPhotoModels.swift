import Foundation

// MARK: - OSM Photos API Models (`/api/tv/Users/{uid}/Photos*`)

public struct OSMPhotoAsset: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: Int
    public let libraryId: Int?
    public let filename: String
    public let path: String?
    public let width: Int?
    public let height: Int?
    public let orientation: Int?
    public let mimeType: String?
    public let fileSize: Int64?
    public let takenAt: String?
    public let takenAtSource: String?
    public let createdAt: String?
    public let locCountry: String?
    public let locAdmin1: String?
    public let locCity: String?
    public let locLat: Double?
    public let locLon: Double?
    public let cameraMake: String?
    public let cameraModel: String?
    public let lensModel: String?
    public let focalLength: Double?
    public let aperture: Double?
    public let exposureTime: String?
    public let iso: Int?
    public let personNames: [String]?
    public let score: Double?
    public let isHidden: Bool

    public var displayDateText: String? {
        guard let raw = takenAt ?? createdAt, raw.count >= 10 else { return nil }
        return String(raw.prefix(10))
    }

    public var locationLabel: String? {
        let parts = [locCity, locAdmin1, locCountry].compactMap { val -> String? in
            guard let v = val?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return v
        }
        if let city = locCity, !city.isEmpty { return city }
        return parts.first
    }

    public var fullLocationLabel: String? {
        let parts = [locCountry, locAdmin1, locCity].compactMap { val -> String? in
            guard let v = val?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return v
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var primaryBadgeText: String? {
        if let firstPerson = personNames?.first, !firstPerson.isEmpty {
            return firstPerson
        }
        return locationLabel
    }

    enum CodingKeys: String, CodingKey {
        case id
        case libraryId = "library_id"
        case filename
        case path
        case width
        case height
        case orientation
        case mimeType = "mime_type"
        case fileSize = "file_size"
        case takenAt = "taken_at"
        case takenAtSource = "taken_at_source"
        case createdAt = "created_at"
        case locCountry = "loc_country"
        case locAdmin1 = "loc_admin1"
        case locCity = "loc_city"
        case locLat = "loc_lat"
        case locLon = "loc_lon"
        case cameraMake = "camera_make"
        case cameraModel = "camera_model"
        case lensModel = "lens_model"
        case focalLength = "focal_length"
        case aperture
        case exposureTime = "exposure_time"
        case iso
        case personNames = "person_names"
        case score
        case isHidden = "is_hidden"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        libraryId = try c.decodeIfPresent(Int.self, forKey: .libraryId)
        filename = try c.decodeIfPresent(String.self, forKey: .filename) ?? "IMG_\(id)"
        path = try c.decodeIfPresent(String.self, forKey: .path)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        orientation = try c.decodeIfPresent(Int.self, forKey: .orientation)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        takenAt = try c.decodeIfPresent(String.self, forKey: .takenAt)
        takenAtSource = try c.decodeIfPresent(String.self, forKey: .takenAtSource)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        locCountry = try c.decodeIfPresent(String.self, forKey: .locCountry)
        locAdmin1 = try c.decodeIfPresent(String.self, forKey: .locAdmin1)
        locCity = try c.decodeIfPresent(String.self, forKey: .locCity)
        locLat = try c.decodeIfPresent(Double.self, forKey: .locLat)
        locLon = try c.decodeIfPresent(Double.self, forKey: .locLon)
        cameraMake = try c.decodeIfPresent(String.self, forKey: .cameraMake)
        cameraModel = try c.decodeIfPresent(String.self, forKey: .cameraModel)
        lensModel = try c.decodeIfPresent(String.self, forKey: .lensModel)
        focalLength = try c.decodeIfPresent(Double.self, forKey: .focalLength)
        aperture = try c.decodeIfPresent(Double.self, forKey: .aperture)
        exposureTime = try c.decodeIfPresent(String.self, forKey: .exposureTime)
        iso = try c.decodeIfPresent(Int.self, forKey: .iso)
        personNames = try c.decodeIfPresent([String].self, forKey: .personNames)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
    }
}

public struct OSMPhotosPageResponse: Sendable, Codable {
    public let items: [OSMPhotoAsset]
    public let total: Int
    public let start: Int
    public let sort: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([OSMPhotoAsset].self, forKey: .items) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? items.count
        start = try c.decodeIfPresent(Int.self, forKey: .start) ?? 0
        sort = try c.decodeIfPresent(String.self, forKey: .sort)
    }
}

public struct OSMPhotoFace: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: Int
    public let personId: Int?
    public let personName: String?
    public let score: Double?
    public let isHidden: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case personId = "person_id"
        case personName = "person_name"
        case score
        case isHidden = "is_hidden"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        personId = try c.decodeIfPresent(Int.self, forKey: .personId)
        personName = try c.decodeIfPresent(String.self, forKey: .personName)
        score = try c.decodeIfPresent(Double.self, forKey: .score)
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
    }
}

public struct OSMPhotoDetailResponse: Sendable, Codable {
    public let asset: OSMPhotoAsset
    public let faces: [OSMPhotoFace]

    enum CodingKeys: String, CodingKey {
        case asset
        case faces
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asset = try c.decode(OSMPhotoAsset.self, forKey: .asset)
        faces = try c.decodeIfPresent([OSMPhotoFace].self, forKey: .faces) ?? []
    }
}

public struct OSMPhotoTimelineMonth: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var id: String { month }
    public let month: String
    public let count: Int
    public let coverAssetId: Int?

    enum CodingKeys: String, CodingKey {
        case month
        case count
        case coverAssetId = "cover_asset_id"
    }

    /// Computes `(dateFrom, dateTo)` in `YYYY-MM-DD` format for a `"YYYY-MM"` month key.
    public var dateRange: (from: String, to: String)? {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let m = Int(parts[1]), (1...12).contains(m) else {
            return nil
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = m
        comps.day = 1
        let cal = Calendar(identifier: .gregorian)
        guard let date = cal.date(from: comps), let range = cal.range(of: .day, in: .month, for: date) else {
            return nil
        }
        let lastDay = range.count
        return (
            String(format: "%04d-%02d-01", year, m),
            String(format: "%04d-%02d-%02d", year, m, lastDay)
        )
    }
}

public struct OSMPhotoTimelineResponse: Sendable, Codable {
    public let items: [OSMPhotoTimelineMonth]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([OSMPhotoTimelineMonth].self, forKey: .items) ?? []
    }
}

public struct OSMPhotoPerson: Sendable, Codable, Equatable, Hashable, Identifiable {
    public let id: Int
    public let libraryId: Int?
    public let name: String
    public let photoCount: Int
    public let coverAssetId: Int?
    public let coverFaceId: Int?
    public let isHidden: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case libraryId = "library_id"
        case name
        case photoCount = "photo_count"
        case coverAssetId = "cover_asset_id"
        case coverFaceId = "cover_face_id"
        case isHidden = "is_hidden"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        libraryId = try c.decodeIfPresent(Int.self, forKey: .libraryId)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名人物"
        photoCount = try c.decodeIfPresent(Int.self, forKey: .photoCount) ?? 0
        coverAssetId = try c.decodeIfPresent(Int.self, forKey: .coverAssetId)
        coverFaceId = try c.decodeIfPresent(Int.self, forKey: .coverFaceId)
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
    }
}

public struct OSMPhotoPeopleResponse: Sendable, Codable {
    public let items: [OSMPhotoPerson]
    public let total: Int

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([OSMPhotoPerson].self, forKey: .items) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? items.count
    }
}

public struct OSMPhotoPlace: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var id: String { "\(country ?? "")|\(admin1 ?? "")|\(city ?? "")" }
    public let country: String?
    public let admin1: String?
    public let city: String?
    public let count: Int
    public let coverAssetId: Int?
    public let lat: Double?
    public let lon: Double?

    public var title: String {
        if let city, !city.isEmpty { return city }
        if let admin1, !admin1.isEmpty { return admin1 }
        return country ?? "未知地点"
    }

    public var subtitle: String {
        [country, admin1].compactMap { val -> String? in
            guard let v = val, !v.isEmpty, v != title else { return nil }
            return v
        }.joined(separator: " · ")
    }

    enum CodingKeys: String, CodingKey {
        case country
        case admin1
        case city
        case count
        case coverAssetId = "cover_asset_id"
        case lat
        case lon
    }
}

public struct OSMPhotoPlacesResponse: Sendable, Codable {
    public let cities: [OSMPhotoPlace]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cities = try c.decodeIfPresent([OSMPhotoPlace].self, forKey: .cities) ?? []
    }
}

/// Whether the server has the model for restoring photos, and what the account may do.
public struct OSMPhotoEnhanceStatus: Sendable, Decodable, Equatable {
    public let isUpscaleModelReady: Bool
    public let upscaleModelBytes: Int
    public let canInstallModels: Bool
    public let canSaveCopy: Bool

    private enum CodingKeys: String, CodingKey {
        case isUpscaleModelReady = "sr_ready"
        case upscaleModelBytes = "sr_bytes"
        case canInstallModels = "can_download"
        case canSaveCopy = "can_save_copy"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isUpscaleModelReady = try c.decodeIfPresent(Bool.self, forKey: .isUpscaleModelReady) ?? false
        upscaleModelBytes = try c.decodeIfPresent(Int.self, forKey: .upscaleModelBytes) ?? 0
        canInstallModels = try c.decodeIfPresent(Bool.self, forKey: .canInstallModels) ?? false
        canSaveCopy = try c.decodeIfPresent(Bool.self, forKey: .canSaveCopy) ?? false
    }
}

public enum OSMPhotoImageSize: String, Sendable {
    case small
    case preview
    case original
}
