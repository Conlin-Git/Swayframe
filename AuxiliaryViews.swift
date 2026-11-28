import AppKit
import SwiftUI

let panelBackground = Color(red: 0.073, green: 0.082, blue: 0.106)
let panelAccent = Color(red: 0.67, green: 0.73, blue: 1)
let panelSeparator = Color.white.opacity(0.09)

struct TransferProgress: Sendable {
    let received: Int64
    let expected: Int64
}

final class TrackedTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private typealias Download = (URL, URLResponse)
    private let report: @Sendable (TransferProgress) -> Void
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var completion: CheckedContinuation<Download, any Error>?
    private var downloaded: Result<Download, any Error>?
    private var canceled = false

    init(report: @escaping @Sendable (TransferProgress) -> Void) { self.report = report }

    func download(from url: URL, configuration: URLSessionConfiguration) async throws -> (URL, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                let task = session.downloadTask(with: url)
                let shouldStart = lock.withLock {
                    guard !canceled else { return false }
                    self.task = task
                    completion = continuation
                    return true
                }
                if shouldStart {
                    task.resume()
                } else {
                    session.invalidateAndCancel()
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let task = self.lock.withLock {
                self.canceled = true
                return self.task
            }
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let manager = FileManager.default
        let saved = manager.temporaryDirectory.appendingPathComponent("wallpaper-\(UUID().uuidString).download")
        let result = Result<Download, any Error> {
            guard let response = downloadTask.response else { throw WallpaperError.downloadFailed }
            try manager.moveItem(at: location, to: saved)
            return (saved, response)
        }
        lock.withLock { downloaded = result }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report(TransferProgress(received: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, result, wasCanceled) = lock.withLock {
            let state = (completion, downloaded, canceled)
            completion = nil
            downloaded = nil
            self.task = nil
            return state
        }
        session.finishTasksAndInvalidate()
        if wasCanceled || error != nil {
            if case let .success((saved, _)) = result { try? FileManager.default.removeItem(at: saved) }
            continuation?.resume(throwing: error ?? CancellationError())
        } else {
            continuation?.resume(with: result ?? .failure(WallpaperError.downloadFailed))
        }
    }
}

@MainActor
final class DownloadCenter: ObservableObject {
    enum Status: Equatable {
        case running, completed, canceled, failed(String)

        var label: String {
            switch self {
            case .running: "下载中"
            case .completed: "已下载"
            case .canceled: "已取消"
            case .failed: "下载失败"
            }
        }
    }

    struct Entry: Identifiable {
        let id = UUID()
        var title: String
        var status: Status = .running
        var received: Int64 = 0
        var expected: Int64 = 0
        var file: URL?

        var fraction: Double? {
            guard expected > 0 else { return nil }
            return min(1, Double(received) / Double(expected))
        }
    }

    @Published private(set) var entries: [Entry] = []
    private var lastProgressUpdate: [UUID: ContinuousClock.Instant] = [:]

    func begin(_ title: String) -> UUID {
        let entry = Entry(title: title)
        var retainedHistory = 0
        let previous = entries.filter {
            if $0.status == .running { return true }
            retainedHistory += 1
            return retainedHistory < 30
        }
        entries = [entry] + previous
        return entry.id
    }

    func rename(_ id: UUID, to title: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].status == .running else { return }
        entries[index].title = title
    }

    func update(_ id: UUID, _ progress: TransferProgress) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].status == .running,
              progress.received >= entries[index].received,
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

    func finish(_ id: UUID, as status: Status, finalBytes: Int64? = nil, file: URL? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].status == .running else { return }
        var entry = entries[index]
        entry.status = status
        entry.file = file
        if let finalBytes, status == .completed {
            entry.received = finalBytes
            entry.expected = finalBytes
        }
        entries[index] = entry
        lastProgressUpdate[id] = nil
    }

    func forgetFile(_ file: URL) {
        for index in entries.indices where entries[index].file?.standardizedFileURL.path == file.standardizedFileURL.path {
            entries[index].file = nil
        }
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
                Label("下载", systemImage: "arrow.down.to.line").font(.title2.weight(.semibold))
                Spacer()
                Picker("下载", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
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
                                   description: Text("选择「下载 4K 并应用」后，进度会显示在这里。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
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
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entry.status == .completed ? "checkmark.circle.fill" : "film")
                .foregroundStyle(entry.status == .completed ? Color.green : Color.secondary)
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
                if case let .failed(message) = entry.status {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if entry.status == .running {
                Button { cancel(entry.id) } label: {
                    Text("取消").font(.caption.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            } else if let file = entry.file {
                Button("显示文件") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    .buttonStyle(.borderless)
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
            Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable().scaledToFit()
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
                }
                GridRow {
                    Text("项目地址").foregroundStyle(.secondary)
                    Link(ReleaseUpdater.repository, destination: ReleaseUpdater.repositoryPage)
                }
                GridRow {
                    Text("问题反馈").foregroundStyle(.secondary)
                    Link("GitHub Issues", destination: ReleaseUpdater.repositoryPage.appendingPathComponent("issues"))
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
        if updater.isChecking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检查更新…").foregroundStyle(.secondary)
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
                    .buttonStyle(.plain)
                    if let page = updater.notice?.releasePage {
                        Link("打开发布页", destination: page)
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
