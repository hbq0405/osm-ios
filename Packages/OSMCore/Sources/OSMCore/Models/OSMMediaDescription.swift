import Foundation

/// How sizes and streams of a media file are put into words.
public enum OSMMediaFormat {
    /// Two decimals below 10 and one above, without trailing zeros. `nil` while the bitrate is unknown.
    public static func bitrate(_ bitsPerSecond: Int64?) -> String? {
        guard let bitsPerSecond, bitsPerSecond > 0 else { return nil }
        let megabits = Double(bitsPerSecond) / 1_000_000
        guard megabits >= 1 else { return "\(Int((Double(bitsPerSecond) / 1000).rounded())) kbps" }
        return "\(number(megabits, digits: megabits < 10 ? 2 : 1)) Mbps"
    }

    public static func fileSize(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    static func number(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func codec(_ codec: String?) -> String? {
        guard let codec, !codec.isEmpty else { return nil }
        switch codec.lowercased() {
        case "h264", "avc": return "H.264"
        case "hevc", "h265": return "HEVC"
        case "mpeg2video": return "MPEG-2"
        case "vc1": return "VC-1"
        case "truehd": return "TrueHD"
        case "eac3": return "E-AC-3"
        case "ac3": return "AC-3"
        default: return codec.uppercased()
        }
    }
}

extension OSMMediaStream {
    /// Such as "3840×2160 HEVC Main 10 · HDR10 · 23.98 fps".
    public var videoSummary: String {
        var picture: [String] = []
        if let width, let height, width > 0, height > 0 { picture.append("\(width)×\(height)") }
        if let codec = OSMMediaFormat.codec(codec) { picture.append(codec) }
        if let profile, !profile.isEmpty { picture.append(profile) }
        let range = videoRangeType ?? videoRange ?? ""
        return [
            picture.joined(separator: " "),
            range.replacingOccurrences(of: "DolbyVision", with: "Dolby Vision"),
            frameRate.map { "\(OSMMediaFormat.number($0, digits: 2)) fps" } ?? ""
        ].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Such as "DTS-HD MA 5.1". The language is left to the caller, as a converted track keeps it.
    public var audioSummary: String {
        let name: String?
        // DTS is the only codec whose variants are told apart by the profile alone.
        if codec?.lowercased() == "dts", let profile, profile.uppercased().hasPrefix("DTS") {
            name = profile
        } else {
            name = OSMMediaFormat.codec(codec)
        }
        let layout: String?
        switch channels ?? 0 {
        case ...0: layout = nil
        case 1: layout = "单声道"
        case 2: layout = "立体声"
        case 6: layout = "5.1"
        case 8: layout = "7.1"
        case let count: layout = "\(count) 声道"
        }
        return [name, layout].compactMap { $0 }.joined(separator: " ")
    }
}
