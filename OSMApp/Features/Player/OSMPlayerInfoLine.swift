import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// Brand, time of day and download speed for the full screen, where the system hides its status bar.
struct OSMPlayerInfoLine: View {
    /// Data comes in bursts: over a few seconds they add up to the speed of the connection as it is used.
    private static let window = 5

    let backend: AetherPlayerBackend?
    @State private var samples: [Int64] = []

    private var speed: String? {
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return nil }
        let bytes = Double(last - first) / Double(samples.count - 1)
        guard bytes >= 1024 else { return nil }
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
                if let bytes = backend?.downloadedBytes {
                    // Counting starts over with every load.
                    if let last = samples.last, bytes < last { samples = [] }
                    samples = (samples + [bytes]).suffix(Self.window + 1)
                } else if !samples.isEmpty {
                    samples = []
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
