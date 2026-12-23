import Observation
import OSMCore
import OSMPhotoAI
import UIKit

/// Restores one photo on this device. The model comes from the server and is kept in the caches folder.
@MainActor
@Observable
final class OSMPhotoEnhancer {
    struct Activity: Equatable {
        let title: String
        /// From 0 to 1, or `nil` while that is unknown.
        var fraction: Double?
    }

    struct Output {
        let before: UIImage
        let after: UIImage
        /// The restored photo as a JPEG, deleted together with the screen.
        let file: URL
        let photoSize: OSMPhotoUpscale.Size
        let size: OSMPhotoUpscale.Size
    }

    let photo: OSMPhotoAsset
    private(set) var status: OSMPhotoEnhanceStatus?
    private(set) var activity: Activity?
    private(set) var output: Output?
    private(set) var errorText: String?
    private(set) var isSavingCopy = false
    /// The name the restored photo got in the library.
    private(set) var savedCopyName: String?
    var scale = 2

    /// That of the account the photo was opened with, also for saving.
    @ObservationIgnored private let api: OSMAPIClient?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Always the same one, so that what is left after the app was ended is removed the next time.
    @ObservationIgnored private let folder = FileManager.default.temporaryDirectory.appending(path: "osm-enhanced")

    init(photo: OSMPhotoAsset, api: OSMAPIClient?) {
        self.photo = photo
        self.api = api
    }

    /// What the photo will be like with the chosen scale, as far as the server knows its size.
    var expectedSize: (photo: OSMPhotoUpscale.Size, output: OSMPhotoUpscale.Size)? {
        guard let width = photo.width, let height = photo.height, width > 0, height > 0 else { return nil }
        let size = OSMPhotoUpscale.Size(width: width, height: height)
        return (size, OSMPhotoUpscale.outputSize(of: size, scale: scale))
    }

    func loadStatus() async {
        guard let api else { return }
        errorText = nil
        do {
            status = try await api.fetchPhotoEnhanceStatus()
        } catch OSMAPIError.httpError(404, _) {
            errorText = "服务器版本较旧，还不支持照片修复"
        } catch {
            if !Task.isCancelled { errorText = error.localizedDescription }
        }
    }

    func installModel() {
        run(Activity(title: "服务器正在下载 AI 模型（约 4.9 MB）…")) { [self] in
            status = try await api?.installPhotoUpscaleModel()
        }
    }

    func start() {
        discardOutput()
        run(Activity(title: "正在读取原图…")) { [self] in
            guard let api, let status else { return }
            async let file = api.fetchPhotoFile(photoId: photo.id)
            let model = try await Self.model(bytes: status.upscaleModelBytes, api: api)
            let data = try await file
            activity = Activity(title: "正在修复…", fraction: 0)
            let result = try await OSMPhotoUpscaler.upscale(photo: data, scale: scale, model: model) { [weak self] fraction in
                Task { @MainActor in self?.showProgress(fraction) }
            }
            try Task.checkCancellation()
            try present(result)
        }
    }

    func cancel() {
        task?.cancel()
        activity = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Ends everything and removes the restored photo from this device.
    func close() {
        cancel()
        discardOutput()
    }

    func saveCopy() async {
        guard let api, let output, !isSavingCopy, savedCopyName == nil else { return }
        isSavingCopy = true
        errorText = nil
        defer { isSavingCopy = false }
        do {
            let name = try await api.saveEnhancedCopy(photoId: photo.id, jpeg: Data(contentsOf: output.file))
            // Another try may have been started meanwhile.
            if self.output?.file == output.file { savedCopyName = name ?? "AI 修复副本" }
        } catch {
            errorText = "没有存到照片库：\(error.localizedDescription)"
        }
    }

    // MARK: - Steps

    private func run(_ first: Activity, _ work: @escaping () async throws -> Void) {
        task?.cancel()
        errorText = nil
        activity = first
        UIApplication.shared.isIdleTimerDisabled = true
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancel()
                self?.errorText = "设备内存不足，已停止修复。可以先关闭其他应用再试。"
            }
        }
        task = Task {
            var failure: String?
            do {
                try await work()
            } catch {
                failure = error.localizedDescription
            }
            NotificationCenter.default.removeObserver(observer)
            // A cancelled one has been replaced or closed already.
            guard !Task.isCancelled else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            activity = nil
            errorText = failure
        }
    }

    private func showProgress(_ fraction: Double) {
        // Late ones arrive after the end, or after another start.
        guard let current = activity?.fraction, fraction > current else { return }
        activity?.fraction = fraction
    }

    private func present(_ result: OSMPhotoUpscaler.Result) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = (photo.filename as NSString).deletingPathExtension
        let file = folder.appending(path: "\(stem.isEmpty ? "photo" : stem)_AI修复.jpg")
        try result.jpeg.write(to: file, options: .atomic)
        guard let after = UIImage(data: result.jpeg) else { throw OSMPhotoUpscaler.Failure.unwritableResult }
        output = Output(
            before: UIImage(cgImage: result.before), after: after, file: file, photoSize: result.photoSize, size: result.size
        )
    }

    private func discardOutput() {
        output = nil
        savedCopyName = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// The size tells whether the one kept on this device is complete and still the one the server has.
    private static func model(bytes: Int, api: OSMAPIClient) async throws -> Data {
        let file = URL.cachesDirectory.appending(path: "osm-photo-upscale.onnx")
        if let kept = try? Data(contentsOf: file), kept.count == bytes { return kept }
        let data = try await api.fetchPhotoUpscaleModel()
        try? data.write(to: file, options: .atomic)
        return data
    }
}
