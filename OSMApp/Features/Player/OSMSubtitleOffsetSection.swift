import OSMCore
import OSMDesignSystem
import OSMPlayer
import SwiftUI

/// Delay of the current subtitle in the track list: tried out at once, saved only on request.
struct OSMSubtitleOffsetSection: View {
    @Environment(OSMAppState.self) private var appState
    let session: OSMPlayerSession

    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Button("-0.5") { adjust(by: -0.5) }
                Button("-0.1") { adjust(by: -0.1) }
                Button("归零") { adjust(by: -session.subtitleOffsetSeconds) }
                Button("+0.1") { adjust(by: 0.1) }
                Button("+0.5") { adjust(by: 0.5) }
            }
            .buttonStyle(.bordered)
            .disabled(!session.canAdjustSubtitleOffset || isSaving)
            .task { await session.refreshSubtitleOffsets() }

            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(OSMTheme.crimson)
            }
            if session.canSaveSubtitleOffset, session.hasUnsavedSubtitleOffset {
                HStack {
                    Button("取消") {
                        errorMessage = nil
                        session.discardSubtitleOffset()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button(isSaving ? "正在保存…" : "保存给所有人") { save() }
                        .buttonStyle(.borderedProminent)
                        .tint(appState.accentColor)
                        .foregroundStyle(.black)
                }
                .disabled(isSaving)
            }
        } header: {
            Text("字幕时间偏移（当前 \(String(format: "%+.1f", session.subtitleOffsetSeconds)) 秒）")
        } footer: {
            if session.canSaveSubtitleOffset {
                Text("正数让字幕延后。调整后立即预览；保存后，所有用户和设备播放这个版本的这条字幕时都会使用。")
            } else if session.canAdjustSubtitleOffset {
                Text("正数让字幕延后。服务器不支持保存这条字幕的偏移，调整只在本次播放有效。")
            }
        }
    }

    private func adjust(by seconds: TimeInterval) {
        errorMessage = nil
        session.adjustSubtitleOffset(deltaSeconds: seconds)
    }

    private func save() {
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await session.saveSubtitleOffset()
            } catch OSMAPIError.httpError(statusCode: 409, _) {
                errorMessage = "字幕已变化，偏移没有保存。请重新选择字幕后再调整"
            } catch {
                errorMessage = "保存失败：\(error.localizedDescription)"
            }
            isSaving = false
        }
    }
}
