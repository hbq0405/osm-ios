import OSMPlayer
import SwiftUI

/// The titles of a disc image and the chapters of the running one.
struct OSMDiscMenuSheet: View {
    @Environment(OSMAppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let session: OSMPlayerSession

    var body: some View {
        NavigationStack {
            List {
                if let disc = session.disc {
                    Section("标题") {
                        ForEach(disc.titles) { title in
                            Button {
                                session.playDiscTitle(title.id)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(title.id == disc.featureTitleId ? "正片" : "标题 \(title.id + 1)")
                                        if let playlist = title.playlist {
                                            Text(playlist).font(.caption2).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text(osmPlayerTime(title.duration))
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if title.id == disc.activeTitleId {
                                        Image(systemName: "checkmark").foregroundStyle(appState.accentColor)
                                    }
                                }
                                .contentShape(.rect)
                            }
                        }
                    }
                    if disc.chapters.count > 1 {
                        Section("章节") {
                            ForEach(Array(disc.chapters.enumerated()), id: \.element.id) { number, chapter in
                                Button {
                                    session.seek(to: chapter)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text("第 \(number + 1) 章")
                                        Spacer()
                                        Text(osmPlayerTime(chapter.start))
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(.rect)
                                }
                            }
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationTitle("原盘菜单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
