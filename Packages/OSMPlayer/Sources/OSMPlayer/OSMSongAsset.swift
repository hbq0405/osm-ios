import AVFoundation
import OSMCore

/// Opens songs, including those the server has to convert first.
@MainActor
public enum OSMSongAsset {
    /// Emptied once per launch: whoever plays a song deletes it, unless the app is closed first.
    private static let directory: URL = {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ConvertedSongs")
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    /// Loads a converted song into a file. The server sends it as it converts it, without ranges, which `AVPlayer` refuses
    /// to play. The file belongs to the caller, see `delete`.
    public static func download(from url: URL, headers: [String: String]) async throws -> URL {
        let endBackgroundTime = OSMPlayerSession.beginBackgroundTime()
        defer { endBackgroundTime() }
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (download, response) = try await URLSession.shared.download(for: request, delegate: OSMSameOriginRedirectDelegate())
        guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: download)
            throw OSMAPIError.transportError("歌曲转换失败")
        }
        let file = directory.appending(path: "\(UUID().uuidString).flac")
        try FileManager.default.moveItem(at: download, to: file)
        return file
    }

    public static func asset(for url: URL, headers: [String: String]) -> AVURLAsset {
        // A converted file does not say how long it is and could not be searched without this.
        AVURLAsset(url: url, options: url.isFileURL
            ? [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            : ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }

    /// Does nothing for a song that is streamed.
    public static func delete(_ url: URL) {
        if url.isFileURL { try? FileManager.default.removeItem(at: url) }
    }
}
