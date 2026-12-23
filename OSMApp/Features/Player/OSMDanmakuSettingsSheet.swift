import OSMCore
import OSMPlayer
import SwiftUI

/// How danmaku look. Applies while the sliders move, visible in the part of the picture above the sheet.
struct OSMDanmakuSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let danmaku: OSMDanmaku

    private var settings: Binding<OSMDanmakuSettings> {
        Binding(get: { danmaku.settings }, set: { danmaku.update($0) })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("显示弹幕", isOn: Binding(get: { danmaku.isEnabled }, set: { danmaku.setEnabled($0) }))
                } footer: {
                    Text(danmaku.absence?.message ?? "开关与服务器同步，下面的样式只保存在这台设备。")
                }
                Section {
                    slider("字号", settings.fontSize, in: OSMDanmakuSettings.fontSizes, step: 1) { "\(Int($0))" }
                    slider("不透明度", settings.opacity, in: OSMDanmakuSettings.opacities, step: 0.05, text: percent)
                    slider("密度", settings.density, in: OSMDanmakuSettings.densities, step: 0.1, text: percent)
                    slider("速度", settings.speed, in: OSMDanmakuSettings.speeds, step: 0.1) { String(format: "%.1f×", $0) }
                    Picker("显示区域", selection: settings.area) {
                        Text("1/4 屏").tag(0.25)
                        Text("半屏").tag(0.5)
                        Text("3/4 屏").tag(0.75)
                        Text("全屏").tag(1.0)
                    }
                    Toggle("跟随主题色", isOn: settings.usesThemeColor)
                }
                Section {
                    Button("恢复默认样式") { danmaku.update(OSMDanmakuSettings()) }
                        .disabled(danmaku.settings == OSMDanmakuSettings())
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("弹幕设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    private func slider(
        _ title: String, _ value: Binding<Double>, in range: ClosedRange<Double>, step: Double, text: (Double) -> String
    ) -> some View {
        HStack(spacing: 14) {
            Text(title).frame(width: 72, alignment: .leading)
            Slider(value: value, in: range, step: step) { Text(title) }
            Text(text(value.wrappedValue))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }
}

extension OSMDanmaku.Absence {
    var message: String {
        switch self {
        case .notOffered: "服务器没有开启弹幕服务"
        case .unmatched: "这个视频没有匹配到弹幕"
        }
    }
}
