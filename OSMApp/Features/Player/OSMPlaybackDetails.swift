import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// What plays and what the server makes of it, one block each for the file, its picture, its sound and this device.
struct OSMPlaybackDetails: View {
    let session: OSMPlayerSession
    let accent: Color
    @State private var measurements = OSMPlaybackMeasurements()
    @State private var download = OSMDownloadSpeed()

    private var source: OSMMediaSource? { session.activeSource }
    private var transcode: OSMActiveTranscode? { session.transcode }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headline
            streams
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.white.opacity(0.92))
        .padding(12)
        .osmGlassCard(cornerRadius: 14)
        .task {
            while !Task.isCancelled {
                measurements = session.aetherBackend?.measurements ?? OSMPlaybackMeasurements()
                download.add(session.aetherBackend?.downloadedBytes)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// What matters most: whether the server converts, and what that does to the bitrate.
    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(transcode == nil ? "直接播放" : "转码播放")
                .foregroundStyle(accent)
            Text(joined([
                OSMMediaFormat.bitrate(source?.bitrate), OSMMediaFormat.bitrate(transcode?.output?.bitrate)
            ], separator: " → "))
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
    }

    private var streams: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 7) {
            block("流媒体") {
                Text(source?.container?.uppercased() ?? "未知")
                if let transcode {
                    outcome(joined([transcode.output?.container?.uppercased() ?? "转码", reason(transcode.reason)]))
                }
            }
            if let video = source?.videoStream {
                block("视频") {
                    Text(joined([video.videoSummary, videoBitrate(of: source)]))
                    if let transcode {
                        HStack(spacing: 6) {
                            outcome(joined([
                                transcode.output?.videoStream?.videoSummary ?? "转码", videoBitrate(of: transcode.output)
                            ]))
                            hardwareBadge(transcode)
                        }
                    }
                }
            }
            if let audio = audioText {
                block("音频") {
                    Text(audio.original)
                    if let converted = audio.outcome { outcome(converted) }
                }
            }
            block("本机") {
                Text(joined([
                    decoder,
                    measurements.bufferedSeconds.map { "缓冲 \(Int($0)) 秒" },
                    measurements.droppedFrames.map { "掉帧 \($0)" },
                    download.megabitsPerSecond.map { String(format: "网速 %.1f Mbps", $0) }
                ]))
                if !session.diagnostics.audioDecoder.isEmpty {
                    Text("音频管线 \(session.diagnostics.audioDecoder)")
                }
                if transcode == nil, !session.diagnostics.sourceDynamicRange.isEmpty,
                   session.diagnostics.sourceDynamicRange != session.diagnostics.dynamicRange {
                    Text("画面输出 \(session.diagnostics.dynamicRange)")
                }
            }
            block("其他") {
                Text("弹幕 \(session.danmaku.timeline.comments.count) 条")
                if session.isSubtitleTranslationActive {
                    Text("\(session.subtitleTranslationLabel ?? "实时字幕") \(session.subtitleTranslationCueCount) 条"
                        + (session.subtitleTranslationComplete ? "（已完成）" : "（翻译中）"))
                }
            }
        }
    }

    private var decoder: String {
        guard session.diagnostics.decodeMode == .unknown else { return session.diagnostics.shortDecodeBadge }
        // The engine leaves a converted stream to the system, which does not tell how it decodes.
        return transcode == nil ? "解码待检测" : "系统播放器"
    }

    private func block(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(title)
                .fontWeight(.bold)
                .foregroundStyle(accent)
                .fixedSize()
            VStack(alignment: .leading, spacing: 2, content: content)
        }
    }

    private func outcome(_ text: String) -> some View {
        Text("→ \(text)").foregroundStyle(.white.opacity(0.75))
    }

    /// The graphics device of the server that converts. It only matters when looking into stutter, so it stays in the
    /// background.
    @ViewBuilder
    private func hardwareBadge(_ transcode: OSMActiveTranscode) -> some View {
        if !transcode.method.isEmpty {
            HStack(spacing: 2) {
                Image(systemName: "cpu").imageScale(.small)
                Text(transcode.method)
            }
            .foregroundStyle(.white.opacity(0.5))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("服务器硬件转码，\(transcode.method)")
        }
    }

    private func reason(_ reason: OSMTranscodeRequest.Reason) -> String {
        switch reason {
        case .userBitrate: "按所选画质"
        case .decoderError: "本机无法播放原画"
        case .networkLimit: "外网自动转码"
        }
    }

    /// Files without a bitrate of their own for the picture come with that of the whole file, which is shown already.
    private func videoBitrate(of source: OSMMediaSource?) -> String? {
        let bitrate = source?.videoStream?.bitRate
        return bitrate == source?.bitrate ? nil : OSMMediaFormat.bitrate(bitrate)
    }

    private var audioText: (original: String, outcome: String?)? {
        guard let source else { return nil }
        let index = session.activeAudioTrackId ?? source.defaultAudioStreamIndex
        guard let stream = source.audioStreams.first(where: { $0.index == index }) ?? source.audioStreams.first else {
            return nil
        }
        let original = joined([
            joined([language(stream.language), stream.audioSummary], separator: " "), OSMMediaFormat.bitrate(stream.bitRate)
        ])
        guard let transcode else { return (original, nil) }
        let converted = transcode.output?.audioStreams.first { $0.index == stream.index }
        return (original, converted.map { joined([$0.audioSummary, OSMMediaFormat.bitrate($0.bitRate)]) } ?? "转码")
    }

    private func language(_ code: String?) -> String? {
        guard let code, !code.isEmpty, code.lowercased() != "und" else { return nil }
        return Locale(identifier: "zh-Hans").localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    private func joined(_ parts: [String?], separator: String = " · ") -> String {
        parts.compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: separator)
    }
}
