import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// The speed of the connection as it is used, from a reading of the bytes fetched so far every second.
struct OSMDownloadSpeed {
    /// Data comes in bursts: over a few seconds they add up.
    private static let window = 5

    private var samples: [Int64] = []

    /// `nil` while next to nothing arrives.
    var bytesPerSecond: Double? {
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let bytes = Double(last - first) / Double(samples.count - 1)
        return bytes >= 1024 ? bytes : nil
    }

    var megabitsPerSecond: Double? { bytesPerSecond.map { $0 * 8 / 1_000_000 } }

    mutating func add(_ bytes: Int64?) {
        guard let bytes else {
            samples = []
            return
        }
        // Counting starts over with every load.
        if let last = samples.last, bytes < last { samples = [] }
        samples = (samples + [bytes]).suffix(Self.window + 1)
    }
}

/// Brand, time of day and download speed for the full screen, where the system hides its status bar.
struct OSMPlayerInfoLine: View {
    let backend: AetherPlayerBackend?
    @State private var download = OSMDownloadSpeed()

    private var speed: String? {
        guard let bytes = download.bytesPerSecond else { return nil }
        let megabytes = bytes / 1_048_576
        return megabytes >= 0.1 ? String(format: "%.1f MB/s", megabytes) : String(format: "%.0f KB/s", bytes / 1024)
    }

    var body: some View {
        HStack(spacing: 6) {
            OSMBrandReelIcon(size: 14).accessibilityHidden(true)
            Text("OneStop Media")
            TimelineView(.everyMinute) { context in
                Text(verbatim: "· " + context.date.formatted(date: .omitted, time: .shortened))
            }
            if let speed { Text(verbatim: "· \(speed)") }
        }
        .font(.caption2.weight(.semibold).monospacedDigit())
        .foregroundStyle(.white.opacity(0.85))
        .accessibilityElement(children: .combine)
        .task {
            while !Task.isCancelled {
                download.add(backend?.downloadedBytes)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
