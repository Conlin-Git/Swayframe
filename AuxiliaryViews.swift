import AppKit
import SwiftUI


struct TransferProgress: Sendable {
    let received: Int64
    let expected: Int64
}

@MainActor
final class DownloadCenter: ObservableObject {
    enum Status: Codable, Equatable {
        case queued, running, pausing, paused, completed, failed(String)

        var isActive: Bool { self == .queued || self == .running || self == .pausing }
        var canResume: Bool {
            if case .failed = self { return true }
            return self == .paused
        }

        var label: String {
            switch self {
            case .queued: "等待下载"
            case .running: "下载中"
            case .completed: "已下载"
            case .pausing: "正在暂停"
            case .paused: "已暂停"
            case .failed: "下载失败"
            }
        }
    }

    struct Entry: Codable, Identifiable {
        var id = UUID()
        let item: LibraryItem
        let directory: URL
        var title: String { item.title }
        var checkpoint: DownloadCheckpoint? { item.cachedOriginal(in: directory).map { DownloadCheckpoint($0.url) } }
        var status: Status = .queued
        var received: Int64 = 0
        var expected: Int64 = 0

        var fraction: Double? {
            guard expected > 0 else { return nil }
            return min(1, Double(received) / Double(expected))
        }
    }

    @Published private(set) var entries: [Entry] = []
    private var lastProgressUpdate: [UUID: ContinuousClock.Instant] = [:]

    private let defaults: UserDefaults
    init(defaults: UserDefaults) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: "downloadTasks"),
              let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = saved.compactMap { entry in
            guard entry.status != .completed else { return nil }
            var entry = entry
            if entry.status.isActive { entry.status = .paused }
            if entry.status.canResume { Self.readCheckpoint(&entry) }
            return entry
        }
        if entries.count != saved.count { persist() }
    }

    private static func readCheckpoint(_ entry: inout Entry) {
        guard let cp = entry.checkpoint else { return }
        entry.received = cp.size
        entry.expected = cp.record?.total ?? 0
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: "downloadTasks") }
    }

    func begin(_ item: LibraryItem, directory: URL) -> UUID {
        let entry = Entry(item: item, directory: directory)
        entries.insert(entry, at: 0)
        persist()
        return entry.id
    }

    func requeue(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.status.canResume }) else { return }
        entries[i].status = .queued
        lastProgressUpdate[id] = nil
        persist()
    }

    func pausing(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.status == .running }) else { return }
        entries[i].status = .pausing
    }

    func discard(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.status.canResume }) else { return }
        entries[i].checkpoint?.discard()
        entries.remove(at: i)
        persist()
    }

    func start(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].status == .queued else { return }
        entries[i].status = .running
    }

    func update(_ id: UUID, _ progress: TransferProgress) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].status == .running,
              progress.received != entries[index].received || max(0, progress.expected) != entries[index].expected else { return }
        let now = ContinuousClock.now
        if let previous = lastProgressUpdate[id], now - previous < .milliseconds(160),
           progress.expected <= 0 || progress.received < progress.expected { return }
        lastProgressUpdate[id] = now
        var entry = entries[index]
        entry.received = progress.received
        entry.expected = max(0, progress.expected)
        entries[index] = entry
    }

    func finish(_ id: UUID, as status: Status) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].status.isActive else { return }
        if status == .completed {
            entries.remove(at: index)
        } else {
            var entry = entries[index]
            entry.status = status
            if status.canResume { Self.readCheckpoint(&entry) }
            entries[index] = entry
        }
        lastProgressUpdate[id] = nil
        persist()
    }
}

struct DownloadsView: View {
    private enum Tab: String, CaseIterable {
        case transfers = "下载任务"
        case saved = "已下载"
    }

    @ObservedObject var center: DownloadCenter
    @ObservedObject var app: WallpaperApp
    let cancel: (UUID) -> Void
    @State private var tab = Tab.transfers

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("下载", systemImage: "arrow.down.to.line").labelStyle(CenteredIconLabelStyle(iconWidth: 24)).font(.title2.weight(.semibold))
                Spacer()
                Picker("下载", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .actionPointer()
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            .padding(20)
            Rectangle().fill(panelSeparator).frame(height: 1)
            if tab == .saved {
                DownloadedWallpapersView(app: app)
            } else {
                taskList
            }
        }
        .frame(minWidth: 440, minHeight: 280)
        .background(panelBackground)
        .tint(panelAccent)
    }

    @ViewBuilder private var taskList: some View {
        if center.entries.isEmpty {
            ContentUnavailableView("暂无下载任务", systemImage: "arrow.down.to.line",
                                   description: Text("下载壁纸时，进度会显示在这里。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SlimScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(center.entries) { entry in
                        row(entry)
                        Rectangle().fill(panelSeparator).frame(height: 1).padding(.horizontal, 18)
                    }
                }
            }
        }
    }

    private func row(_ entry: DownloadCenter.Entry) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "film")
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(entry.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
                if entry.status == .running {
                    if let fraction = entry.fraction { ProgressView(value: fraction) } else { ProgressView() }
                }
                HStack(spacing: 7) {
                    Text(entry.status.label)
                    if let fraction = entry.fraction, entry.status == .running { Text("\(Int(fraction * 100))%") }
                    if entry.received > 0 {
                        Text(byteLabel(entry))
                    }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()

            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if entry.status == .queued || entry.status == .running {
                Button { cancel(entry.id) } label: {
                    Text("暂停").font(.caption.weight(.medium)).foregroundStyle(.primary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(SurfaceButtonStyle(radius: 7))
            } else if entry.status.canResume {
                Button(entry.received > 0 ? "继续下载" : "下载") { app.resumeDownload(entry.id) }
                    .buttonStyle(.borderless).actionPointer()
                Button("移除任务") { center.discard(entry.id) }
                    .buttonStyle(.borderless).actionPointer().help("移除任务并清除已缓存的下载分段")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private func byteLabel(_ entry: DownloadCenter.Entry) -> String {
        let received = ByteCountFormatter.string(fromByteCount: entry.received, countStyle: .file)
        guard entry.expected > 0, entry.status == .running else { return received }
        return "\(received) / \(ByteCountFormatter.string(fromByteCount: entry.expected, countStyle: .file))"
    }
}

struct AboutWallpaperView: View {
    @ObservedObject var updater: ReleaseUpdater

    var body: some View {
        VStack(spacing: 0) {
            LibraryBrandMark()
                .frame(width: 86, height: 86)
                .padding(.bottom, 15).accessibilityHidden(true)

            Text(WallpaperApp.displayName).font(.system(size: 26, weight: .semibold))
            Text("版本 \(ReleaseUpdater.currentVersion)（\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")）")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 5)
            updateRow.padding(.top, 11)
            Text("在 macOS 上浏览、收藏并应用视频壁纸")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 15)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 13) {
                GridRow {
                    Text("作者").foregroundStyle(.secondary)
                    Link("Conlin", destination: URL(string: "https://github.com/Conlin-Git")!)
                        .actionPointer()
                }
                GridRow {
                    Text("项目地址").foregroundStyle(.secondary)
                    Link(ReleaseUpdater.repository, destination: ReleaseUpdater.repositoryPage)
                        .actionPointer()
                }
                GridRow {
                    Text("问题反馈").foregroundStyle(.secondary)
                    Link("GitHub Issues", destination: ReleaseUpdater.repositoryPage.appendingPathComponent("issues"))
                        .actionPointer()
                }
            }
            .font(.callout).padding(.top, 25)
            Text("© \(String(Calendar.current.component(.year, from: Date()))) Conlin")
                .font(.caption).foregroundStyle(.tertiary).padding(.top, 24)
        }
        .padding(.horizontal, 32).padding(.vertical, 25)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 430)
        .background(panelBackground)
        .tint(panelAccent)
    }

    @ViewBuilder private var updateRow: some View {
        if updater.isChecking || updater.downloading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(updater.downloading ? "正在下载并校验签名…" : "正在检查更新…").foregroundStyle(.secondary)
            }
            .frame(minHeight: 27)
        } else {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Button(action: updater.check) {
                        Text("检查更新").font(.callout.weight(.medium)).foregroundStyle(panelAccent)
                            .padding(.horizontal, 13).padding(.vertical, 6)
                            .background(panelAccent.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(SurfaceButtonStyle(radius: 7))
                    if updater.downloadURL != nil {
                        Button("下载并验签", action: updater.downloadVerified)
                    }
                    if let page = updater.notice?.releasePage {
                        Link("打开发布页", destination: page)
                            .actionPointer()
                    }
                }
                .frame(minHeight: 27)
                if let notice = updater.notice {
                    Text(notice.title).font(.callout.weight(.medium))
                    if notice.releasePage != nil {
                        Text(notice.message).font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 360)
                    }
                }
            }
        }
    }
}
