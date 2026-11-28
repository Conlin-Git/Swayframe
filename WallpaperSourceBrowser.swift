import AppKit
import SwiftUI
import WebKit

enum AnimeSource: String, CaseIterable, Identifiable {
    case catalog = "LiveWallpapers4Free"
    case moeWalls = "MoeWalls"
    case myLiveWallpapers = "MyLiveWallpapers"

    var id: Self { self }

    var host: String {
        switch self {
        case .catalog: "livewallpapers4free.com"
        case .moeWalls: "moewalls.com"
        case .myLiveWallpapers: "mylivewallpapers.com"
        }
    }

    func contains(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let actualHost = url.host?.lowercased() else { return false }
        return actualHost == host || actualHost.hasSuffix("." + host)
    }

    func page(for query: AnimeQuery) -> URL {
        var address = URLComponents()
        address.scheme = "https"
        address.host = host
        if query.sourceText.isEmpty {
            address.path = self == .moeWalls ? "/anime/" : "/category/anime/"
        } else {
            address.path = "/"
            address.queryItems = [URLQueryItem(name: "s", value: query.sourceText)]
        }
        return address.url!
    }
}

struct WallpaperSourceBrowser: View {
    let source: AnimeSource
    let query: AnimeQuery
    let startDownload: (WKDownload, AnimeSource) -> Void
    @StateObject private var browser = WallpaperBrowserSession()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { browser.view.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack).help("返回上一页").accessibilityLabel("返回上一页")
                Button { browser.retry() } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新来源").accessibilityLabel("刷新来源")
                Text(source.host).foregroundStyle(.secondary)
                Spacer()
                if browser.isLoading { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.borderless)
            .font(.caption).padding(.horizontal, 14).frame(height: 32)
            BrowserWebView(view: browser.view).overlay {
                if let failure = browser.failure {
                    ContentUnavailableView {
                        Label("暂时无法打开来源", systemImage: "globe")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("重试") { browser.retry() }
                    }
                    .background(panelBackground)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(panelSeparator).allowsHitTesting(false) }
        .padding(.horizontal, 24).padding(.bottom, 18)
        .task(id: query) {
            browser.startDownload = startDownload
            do {
                if !query.sourceText.isEmpty { try await Task.sleep(for: .milliseconds(360)) }
                try Task.checkCancellation()
                browser.open(source, query: query)
            } catch { return }
        }
    }
}

private struct BrowserWebView: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor
final class WallpaperBrowserSession: NSObject, ObservableObject, WKNavigationDelegate {
    let view = WKWebView()
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var failure: String?
    var startDownload: ((WKDownload, AnimeSource) -> Void)?
    private var source: AnimeSource?
    private var browsePage: URL?

    override init() {
        super.init()
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func open(_ source: AnimeSource, query: AnimeQuery) {
        let page = source.page(for: query)
        guard page != browsePage else { return }
        self.source = source
        browsePage = page
        failure = nil
        view.load(URLRequest(url: page, timeoutInterval: 25))
    }

    func retry() {
        failure = nil
        if view.url != nil { view.reload() }
        else if let browsePage { view.load(URLRequest(url: browsePage, timeoutInterval: 25)) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame == false && !navigationAction.shouldPerformDownload {
            return navigationAction.request.url?.scheme == "https" ? .allow : .cancel
        }
        guard source?.contains(navigationAction.request.url) == true else { return .cancel }
        if navigationAction.shouldPerformDownload { return .download }
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let response = navigationResponse.response as? HTTPURLResponse
        let attachment = response?.value(forHTTPHeaderField: "Content-Disposition")?.localizedCaseInsensitiveContains("attachment") == true
        if !navigationResponse.isForMainFrame && !attachment && navigationResponse.canShowMIMEType {
            return .allow
        }
        guard let source, source.contains(navigationResponse.response.url) else { return .cancel }
        return attachment || !navigationResponse.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        failure = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        canGoBack = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finishFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishFailure(error)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        didBecomeDownload(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        didBecomeDownload(download)
    }

    private func finishFailure(_ error: any Error) {
        guard (error as? URLError)?.code != .cancelled else { return }
        isLoading = false
        failure = error.localizedDescription
    }

    private func didBecomeDownload(_ download: WKDownload) {
        isLoading = false
        if let source { startDownload?(download, source) }
    }
}

@MainActor
final class WallpaperBrowserDownloads: NSObject, WKDownloadDelegate {
    private final class Active {
        let id: UUID
        let download: WKDownload
        let source: AnimeSource
        let directory: URL
        var stagedFile: URL?
        var suggestedName: String?
        var progressTask: Task<Void, Never>?

        init(id: UUID, download: WKDownload, source: AnimeSource, directory: URL) {
            self.id = id
            self.download = download
            self.source = source
            self.directory = directory
        }
    }

    private let center: DownloadCenter
    private let completed: () -> Void
    private var active: [ObjectIdentifier: Active] = [:]
    private let supportedExtensions: Set<String> = ["mp4", "m4v", "mov", "zip"]

    init(center: DownloadCenter, completed: @escaping () -> Void) {
        self.center = center
        self.completed = completed
    }

    func start(_ download: WKDownload, from source: AnimeSource, directory: URL) {
        let record = center.begin(source.rawValue)
        let item = Active(id: record, download: download, source: source, directory: directory)
        let key = ObjectIdentifier(download)
        active[key] = item
        download.delegate = self
        item.progressTask = Task { [weak self] in
            while !Task.isCancelled, let item = self?.active[key] {
                let progress = item.download.progress
                self?.center.update(item.id, TransferProgress(received: progress.completedUnitCount, expected: progress.totalUnitCount))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func cancel(_ id: UUID) {
        guard let item = active.values.first(where: { $0.id == id }) else { return }
        finish(item.download, status: .canceled)
        item.download.cancel { _ in }
    }

    func cancelAll() {
        for id in active.values.map(\.id) { cancel(id) }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let item = active[ObjectIdentifier(download)] else { return completionHandler(nil) }
        let name = (suggestedFilename as NSString).lastPathComponent
        let fileExtension = (name as NSString).pathExtension.lowercased()
        guard item.source.contains(response.url), supportedExtensions.contains(fileExtension) else {
            finish(download, status: .failed("来源未提供可保存的 MP4、MOV、M4V 或 ZIP 文件。"))
            return completionHandler(nil)
        }
        do {
            try FileManager.default.createDirectory(at: item.directory, withIntermediateDirectories: true)
            let staging = item.directory.appendingPathComponent(".download-\(item.id.uuidString).partial")
            item.stagedFile = staging
            item.suggestedName = name
            center.rename(item.id, to: name)
            completionHandler(staging)
        } catch {
            finish(download, status: .failed(error.localizedDescription))
            completionHandler(nil)
        }
    }

    func download(_ download: WKDownload, decidedPolicyForHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        active[ObjectIdentifier(download)]?.source.contains(request.url) == true ? .allow : .cancel
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = active[ObjectIdentifier(download)], let staging = item.stagedFile, let name = item.suggestedName else {
            return finish(download, status: .failed("下载没有生成文件。"))
        }
        let target = item.directory.appendingPathComponent(name)
        let destination = FileManager.default.fileExists(atPath: target.path)
            ? item.directory.appendingPathComponent("\(target.deletingPathExtension().lastPathComponent) \(item.id.uuidString.prefix(8))")
                .appendingPathExtension(target.pathExtension)
            : target
        do {
            try FileManager.default.moveItem(at: staging, to: destination)
            let bytes = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
            finish(download, status: .completed, file: destination, bytes: bytes.map(Int64.init))
        } catch {
            finish(download, status: .failed(error.localizedDescription))
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        finish(download, status: .failed(error.localizedDescription))
    }

    private func finish(_ download: WKDownload, status: DownloadCenter.Status, file: URL? = nil, bytes: Int64? = nil) {
        guard let item = active.removeValue(forKey: ObjectIdentifier(download)) else { return }
        item.progressTask?.cancel()
        if let staging = item.stagedFile { try? FileManager.default.removeItem(at: staging) }
        center.finish(item.id, as: status, finalBytes: bytes, file: file)
        if status == .completed { completed() }
    }
}
