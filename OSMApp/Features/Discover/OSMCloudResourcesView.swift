import OSMCore
import OSMDesignSystem
import SwiftUI

/// Versions of a title from every source the server knows, to have it get one of them.
struct OSMCloudResourcesView: View {
    @Environment(OSMAppState.self) private var appState
    let item: OSMDiscoveryItem
    let season: Int?

    @State private var results: [OSMResourceSource: OSMResourceResults] = [:]
    @State private var errors: [OSMResourceSource: String] = [:]
    /// Sources with all of their resources shown.
    @State private var expanded: Set<OSMResourceSource> = []
    @State private var showsRejected = false
    @State private var chosen: OSMCloudResource?
    @State private var submitting: OSMCloudResource.ID?
    @State private var submitted: Set<OSMCloudResource.ID> = []
    @State private var outcome: Outcome?

    private struct Outcome {
        let title: String
        let message: String
    }

    private static let previewCount = 5

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(OSMResourceSource.allCases) { section($0) }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
        }
        .navigationTitle(season.map { "\(item.title) 第 \($0) 季" } ?? item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await withTaskGroup(of: Void.self) { group in
                for source in OSMResourceSource.allCases where results[source] == nil {
                    group.addTask { await load(source) }
                }
            }
        }
        .alert("确认获取", isPresented: isPresented($chosen), presenting: chosen) { resource in
            Button("获取") { Task { await acquire(resource) } }
            Button("取消", role: .cancel) {}
        } message: { Text(confirmation(for: $0)) }
        .alert(outcome?.title ?? "", isPresented: isPresented($outcome), presenting: outcome) { _ in
            Button("知道了", role: .cancel) {}
        } message: { Text($0.message) }
    }

    @ViewBuilder
    private func section(_ source: OSMResourceSource) -> some View {
        let all = results[source]?.resources ?? []
        let rejectedCount = all.count { $0.rejection != nil }
        let resources = showsRejected ? all : all.filter { $0.rejection == nil }
        let shown = expanded.contains(source) ? resources : Array(resources.prefix(Self.previewCount))

        HStack(spacing: 8) {
            Text(source.label)
                .font(.headline.weight(.bold))
                .foregroundStyle(OSMTheme.textPrimary)
            if results[source] != nil, !resources.isEmpty {
                Text("\(resources.count) 个")
                    .font(.caption)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
        }
        .padding(.top, 8)

        if let error = errors[source] {
            OSMDiscoveryErrorRow(message: error) { await load(source) }
        } else if let result = results[source] {
            if resources.isEmpty {
                Text(result.disabledReason ?? "没有找到资源")
                    .font(.footnote)
                    .foregroundStyle(OSMTheme.textSecondary)
            }
        } else {
            HStack(spacing: 10) {
                ProgressView().tint(appState.accentColor)
                Text("正在搜索…").font(.footnote).foregroundStyle(OSMTheme.textSecondary)
            }
        }

        ForEach(shown) { row($0) }

        if shown.count < resources.count {
            Button("显示全部 \(resources.count) 个") { expanded.insert(source) }
                .font(.footnote.weight(.semibold))
        }
        if rejectedCount > 0 {
            Button(showsRejected ? "隐藏被规则过滤的种子" : "显示被规则过滤的 \(rejectedCount) 个种子") {
                showsRejected.toggle()
                if showsRejected { expanded.insert(source) }
            }
            .font(.footnote.weight(.semibold))
        }
    }

    private func row(_ resource: OSMCloudResource) -> some View {
        Button {
            chosen = resource
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(resource.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(OSMTheme.textPrimary)
                        .lineLimit(2)
                    tags(of: resource).font(.caption)
                    if !resource.detail.isEmpty {
                        Text(resource.detail)
                            .font(.caption)
                            .foregroundStyle(OSMTheme.textSecondary)
                            .lineLimit(2)
                    }
                    if let rejection = resource.rejection {
                        Label("已过滤：\(rejection)", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption)
                            .foregroundStyle(OSMTheme.crimson)
                    }
                }
                Spacer(minLength: 0)
                if submitting == resource.id {
                    ProgressView().tint(appState.accentColor)
                } else if submitted.contains(resource.id) {
                    Label("已提交", systemImage: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(appState.accentColor)
                } else {
                    Image(systemName: "icloud.and.arrow.down").foregroundStyle(OSMTheme.textSecondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(13)
            .contentShape(Rectangle())
            .osmGlassCard(cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .disabled(submitting != nil || submitted.contains(resource.id))
    }

    private func tags(of resource: OSMCloudResource) -> Text {
        resource.tags.enumerated().reduce(Text("")) { text, element in
            let color = switch element.element.tone {
            case .plain: OSMTheme.textSecondary
            case .good: OSMTheme.emerald
            case .info: OSMTheme.sky
            case .warning: OSMTheme.amber
            }
            let separator = Text(element.offset == 0 ? "" : " · ").foregroundStyle(OSMTheme.textSecondary)
            return text + separator + Text(element.element.text).foregroundStyle(color)
        }
    }

    private func confirmation(for resource: OSMCloudResource) -> String {
        var lines = [resource.title, resource.tags.map(\.text).joined(separator: " · ")]
        lines += resource.warnings
        if let rejection = resource.rejection { lines.append("服务器的规则过滤了它：\(rejection)。") }
        lines.append(resource.source == .pt ? "将推送到服务器的下载器，下载完成后自动入库。" : "服务器会获取并入库，可能消耗资源积分。")
        return lines.joined(separator: "\n")
    }

    private func load(_ source: OSMResourceSource) async {
        guard let api = appState.api else { return }
        do {
            let loaded = try await api.fetchResources(from: source, for: item, season: season)
            guard !Task.isCancelled else { return }
            results[source] = loaded
            errors[source] = nil
        } catch {
            if !Task.isCancelled { errors[source] = error.localizedDescription }
        }
    }

    private func acquire(_ resource: OSMCloudResource) async {
        guard let api = appState.api, let sessionID = appState.sessionID,
              submitting == nil, !submitted.contains(resource.id) else { return }
        submitting = resource.id
        defer { submitting = nil }
        do {
            let acquisition = try await api.acquire(resource, for: item, season: season)
            guard appState.sessionID == sessionID else { return }
            submitted.insert(resource.id)
            if let runId = acquisition.runId, runId > 0 {
                appState.ingestMonitor.track(OSMAcquireRun(id: runId, item: item))
                outcome = Outcome(title: "已提交", message: "服务器正在获取，入库或失败时会在 App 内提醒。")
            } else if resource.source == .pt {
                let downloader = acquisition.downloader.map { "「\($0)」" } ?? ""
                outcome = Outcome(title: "已推送到下载器\(downloader)", message: "下载完成后自动整理入库。")
            } else {
                outcome = Outcome(title: "已提交", message: "服务器正在获取。")
            }
        } catch OSMAPIError.transportError(let reason) {
            // Whether the request arrived is unknown, so it is not called a failure either.
            outcome = Outcome(title: "没有收到服务器的答复", message: "\(reason)\n任务可能已经提交，重试前请先确认。")
        } catch {
            outcome = Outcome(title: "获取失败", message: error.localizedDescription)
        }
    }
}
