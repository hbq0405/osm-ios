import OSMCore
import OSMDesignSystem
import SwiftUI

/// Restores a photo with AI and shows it against the photo as it was.
struct OSMPhotoEnhanceView: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var enhancer: OSMPhotoEnhancer

    init(photo: OSMPhotoAsset, api: OSMAPIClient?) {
        _enhancer = State(initialValue: OSMPhotoEnhancer(photo: photo, api: api))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .osmGlassPill()
                }
                .accessibilityLabel("关闭")
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 画质修复").font(.subheadline.weight(.bold))
                    Text(enhancer.photo.filename).font(.caption2).opacity(0.76)
                }
                .foregroundStyle(.white)
                .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if let output = enhancer.output {
                OSMPhotoComparison(before: output.before, after: output.after)
                    .id(output.file)
            } else {
                OSMRemoteImage(url: appState.photoImageURL(photoId: enhancer.photo.id, size: .preview), decoding: .zoomable) { phase in
                    if let image = phase.image { image.resizable().scaledToFit() }
                }
            }

            controls
                .frame(maxWidth: 520)
                .padding(16)
                .frame(maxWidth: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(appState.accentColor)
        .task { await enhancer.loadStatus() }
        .onDisappear { enhancer.close() }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 12) {
            if let activity = enhancer.activity {
                if let fraction = activity.fraction {
                    ProgressView(value: fraction) {
                        HStack {
                            Text(activity.title)
                            Spacer()
                            Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        }
                        .font(.footnote)
                        .foregroundStyle(OSMTheme.textSecondary)
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                        note(activity.title)
                    }
                }
                Button("取消") { enhancer.cancel() }.buttonStyle(.bordered)
            } else {
                if let error = enhancer.errorText {
                    Text(error).font(.footnote).foregroundStyle(OSMTheme.crimson)
                }
                if let output = enhancer.output {
                    result(output)
                } else if let status = enhancer.status {
                    if status.isUpscaleModelReady { start } else { missingModel(status) }
                } else if enhancer.errorText == nil {
                    ProgressView()
                } else {
                    Button("重试") { Task { await enhancer.loadStatus() } }.buttonStyle(.bordered)
                }
            }
        }
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var start: some View {
        @Bindable var enhancer = enhancer
        Picker("放大倍数", selection: $enhancer.scale) {
            Text("放大 2 倍").tag(2)
            Text("放大 4 倍").tag(4)
        }
        .pickerStyle(.segmented)
        if let size = enhancer.expectedSize {
            if size.output.longEdge < size.photo.longEdge {
                note("这张照片本身已经很大，修复后会缩小到 \(text(size.output))。修复更适合老照片和小图。")
            } else {
                note("\(text(size.photo)) → \(text(size.output))，在本机处理，不会改动原图")
            }
        }
        Button { enhancer.start() } label: { Text("开始修复").frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
    }

    @ViewBuilder private func missingModel(_ status: OSMPhotoEnhanceStatus) -> some View {
        if status.canInstallModels {
            note("服务器上还没有画质修复模型")
            Button { enhancer.installModel() } label: { Text("让服务器下载模型（4.9 MB）").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
        } else {
            note("服务器上还没有画质修复模型，请联系管理员下载")
        }
    }

    @ViewBuilder private func result(_ output: OSMPhotoEnhancer.Output) -> some View {
        if let name = enhancer.savedCopyName {
            note("已存到照片库：\(name)，原图没有改动")
        } else {
            note("\(text(output.photoSize)) → \(text(output.size))，拖动中线对比，双指可放大")
        }
        HStack(spacing: 10) {
            ShareLink(item: output.file) { Label("导出", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
            if enhancer.status?.canSaveCopy == true {
                Button { Task { await enhancer.saveCopy() } } label: {
                    Text(enhancer.savedCopyName != nil ? "已保存" : enhancer.isSavingCopy ? "正在保存…" : "存到照片库")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(enhancer.isSavingCopy || enhancer.savedCopyName != nil)
            }
        }
        Menu("重新修复") {
            Button("放大 2 倍") { restart(scale: 2) }
            Button("放大 4 倍") { restart(scale: 4) }
        }
        .font(.footnote)
        .disabled(enhancer.isSavingCopy)
    }

    private func restart(scale: Int) {
        enhancer.scale = scale
        enhancer.start()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(OSMTheme.textSecondary)
    }

    private func text(_ size: OSMPhotoUpscale.Size) -> String { "\(size.width) × \(size.height)" }
}

/// Two versions of a photo in the same place, divided by a line that can be dragged. Zooms and moves both together.
private struct OSMPhotoComparison: View {
    let before: UIImage
    let after: UIImage

    /// Where the line is, from 0 at the left to 1, without the drag going on.
    @State private var division: CGFloat = 0.5
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @GestureState private var lineDrag: CGFloat = 0

    /// How far from the line a drag may start to still move it.
    private static let lineReach: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let line = min(max(geo.size.width * division + lineDrag, 0), geo.size.width)
            let shown = line / max(geo.size.width, 1)
            ZStack(alignment: .topLeading) {
                photo(before, in: geo.size)
                photo(after, in: geo.size)
                    .mask(alignment: .topLeading) {
                        Rectangle().padding(.leading, line)
                    }
                HStack {
                    label("原图").opacity(shown > 0.2 ? 1 : 0)
                    Spacer()
                    label("修复后").opacity(shown < 0.8 ? 1 : 0)
                }
                .padding(12)
                .allowsHitTesting(false)
                handle(height: geo.size.height)
                    .position(x: line, y: geo.size.height / 2)
            }
            .contentShape(.rect)
            .gesture(
                MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in
                        scale = min(max(scale * value.magnification, 1), 8)
                        offset = bounded(offset, in: geo.size)
                    }
            )
            // One gesture for both: with one on the line and one on the photo, a zoomed photo takes the drag from the line.
            .simultaneousGesture(
                DragGesture()
                    .updating($lineDrag) { value, state, _ in
                        if isOnLine(value, in: geo.size) { state = value.translation.width }
                    }
                    .updating($drag) { value, state, _ in
                        if scale > 1, !isOnLine(value, in: geo.size) { state = value.translation }
                    }
                    .onEnded { value in
                        if isOnLine(value, in: geo.size) {
                            division = min(max(division + value.translation.width / max(geo.size.width, 1), 0), 1)
                        } else if scale > 1 {
                            offset = bounded(
                                CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height),
                                in: geo.size
                            )
                        }
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    scale = scale > 1 ? 1 : 3
                    offset = .zero
                }
            }
        }
        .clipped()
    }

    private func isOnLine(_ drag: DragGesture.Value, in size: CGSize) -> Bool {
        abs(drag.startLocation.x - size.width * division) <= Self.lineReach
    }

    private func photo(_ image: UIImage, in size: CGSize) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: size.width, height: size.height)
            .scaleEffect(min(max(scale * pinch, 1), 8))
            .offset(bounded(CGSize(width: offset.width + drag.width, height: offset.height + drag.height), in: size))
    }

    /// Keeps the photo from being moved out of sight.
    private func bounded(_ offset: CGSize, in size: CGSize) -> CGSize {
        let limit = CGSize(width: size.width * (scale - 1) / 2, height: size.height * (scale - 1) / 2)
        return CGSize(
            width: min(max(offset.width, -limit.width), limit.width),
            height: min(max(offset.height, -limit.height), limit.height)
        )
    }

    private func handle(height: CGFloat) -> some View {
        Rectangle()
            .fill(.white)
            .frame(width: 2, height: height)
            .overlay {
                Image(systemName: "arrow.left.and.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 34)
                    .background(.white, in: Circle())
            }
            .accessibilityElement()
            .accessibilityLabel("对比位置")
            .accessibilityValue(Text(division, format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                division = min(max(division + (direction == .increment ? 0.1 : -0.1), 0), 1)
            }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.55), in: Capsule())
    }
}
