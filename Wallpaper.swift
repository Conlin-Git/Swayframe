import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct Wallpaper: Equatable {
    let title: String
    let url: URL

    func playableAsset() async throws -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        let (playable, duration) = try await asset.load(.isPlayable, .duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard playable, duration.seconds.isFinite, duration.seconds > 0, !tracks.isEmpty else {
            throw WallpaperError.unplayable
        }
        return asset
    }

    func download(from remote: URL, require4K: Bool, session: URLSession,
                  progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws -> Wallpaper {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) { return self }

        let (temporary, response): (URL, URLResponse)
        if let progress {
            let transfer = TrackedTransfer(report: progress)
            (temporary, response) = try await transfer.download(from: remote, configuration: session.configuration)
        } else {
            (temporary, response) = try await session.download(from: remote)
        }
        defer { try? fileManager.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, remote.scheme == "https",
              response.url?.scheme == "https", response.url?.host == remote.host else {
            throw WallpaperError.downloadFailed
        }

        let folder = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        try fileManager.moveItem(at: temporary, to: staging)
        defer { try? fileManager.removeItem(at: staging) }
        let asset = try await Wallpaper(title: title, url: staging).playableAsset()
        if require4K {
            let size = try await asset.displayVideoSize()
            guard size == CGSize(width: 3840, height: 2160) else { throw WallpaperError.sourceUnavailable }
        }
        try Task.checkCancellation()

        do {
            try fileManager.moveItem(at: staging, to: url)
        } catch CocoaError.fileWriteFileExists {
            // Another request already saved this video.
        }
        return self
    }
}

enum WallpaperError: LocalizedError {
    case unplayable
    case sourceUnavailable
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .unplayable: "macOS 无法播放这个视频。请选一个有效的 MP4、MOV 或 M4V 文件。"
        case .sourceUnavailable: "来源未提供可播放的 4K 文件。可以稍后重试。"
        case .downloadFailed: "下载未完成。请检查网络后重试。"
        }
    }
}

extension AVURLAsset {
    func displayVideoSize() async throws -> CGSize {
        guard let track = try await loadTracks(withMediaType: .video).first else { throw WallpaperError.unplayable }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw WallpaperError.unplayable
        }
        return bounds.size
    }
}

enum WallpaperFraming: String, CaseIterable, Identifiable {
    case fit = "完整显示"
    case fill = "填满屏幕"
    case original = "原始像素"

    var id: Self { self }

    func scaleFactor(screenPixels: CGSize, videoPixels: CGSize) -> CGFloat {
        let horizontal = screenPixels.width / videoPixels.width
        let vertical = screenPixels.height / videoPixels.height
        return switch self {
        case .fit: min(horizontal, vertical)
        case .fill: max(horizontal, vertical)
        case .original: min(1, horizontal, vertical)
        }
    }

    func playerFrame(in bounds: CGRect, videoPixels: CGSize, backingScale: CGFloat) -> CGRect {
        guard self == .original else { return bounds }
        let screenPixels = CGSize(width: bounds.width * backingScale, height: bounds.height * backingScale)
        let factor = scaleFactor(screenPixels: screenPixels, videoPixels: videoPixels)
        let width = (videoPixels.width * factor).rounded(.down) / backingScale
        let height = (videoPixels.height * factor).rounded(.down) / backingScale
        let x = ((bounds.midX - width / 2) * backingScale).rounded() / backingScale
        let y = ((bounds.midY - height / 2) * backingScale).rounded() / backingScale
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor
private final class PlayerView: NSView {
    let videoLayer: AVPlayerLayer
    private let videoSize: CGSize
    private let initialScale: CGFloat
    var framing: WallpaperFraming { didSet { updateVideoGeometry() } }

    init(player: AVPlayer, videoSize: CGSize, scale: CGFloat, framing: WallpaperFraming) {
        videoLayer = AVPlayerLayer(player: player)
        self.videoSize = videoSize
        initialScale = scale
        self.framing = framing
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(videoLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        updateVideoGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateVideoGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateVideoGeometry()
    }

    private func updateVideoGeometry() {
        let scale = window?.backingScaleFactor ?? initialScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contentsScale = scale
        videoLayer.videoGravity = framing == .fill ? .resizeAspectFill : .resizeAspect
        videoLayer.frame = framing.playerFrame(in: bounds, videoPixels: videoSize, backingScale: scale)
        CATransaction.commit()
    }
}

@MainActor
final class DesktopPlayback {
    let window: NSWindow
    let player = AVQueuePlayer()
    let looper: AVPlayerLooper
    private let playerView: PlayerView

    init(screen: NSScreen, asset: AVURLAsset, videoSize: CGSize, framing: WallpaperFraming) {
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
        playerView = PlayerView(player: player, videoSize: videoSize, scale: screen.backingScaleFactor, framing: framing)

        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = playerView
    }

    func setFraming(_ framing: WallpaperFraming) {
        playerView.framing = framing
    }

    func close() {
        player.pause()
        window.orderOut(nil)
    }
}

enum LibraryCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case anime = "二次元 4K"
    case local = "本地"
    case orbit = "地球轨道"
    case deepSpace = "深空"
    case nightSky = "星空延时"

    var id: Self { self }
}

struct OnlineVideo: Equatable {
    enum Provider: String {
        case hubble = "ESA/Hubble"
        case eso = "ESO"

        var website: URL {
            URL(string: self == .hubble ? "https://esahubble.org/videos/" : "https://eso.org/public/videos/")!
        }

        var media: URL {
            URL(string: self == .hubble ? "https://cdn.esahubble.org/archives/videos/" : "https://cdn.eso.org/videos/")!
        }
    }

    let id: String
    let title: String
    let category: LibraryCategory
    var provider: Provider = .hubble
    var previewFormat = "medium_podcast"
    var previewExtension = "m4v"
    let credit: String
    let approximateSize: String

    static let collection = [
        OnlineVideo(id: "hubble_earth_4k_flyby", title: "飞越哈勃望远镜", category: .orbit,
                    credit: "M. Kornmesser (ESA/Hubble)", approximateSize: "144 MB"),
        OnlineVideo(id: "heic1425b", title: "地球轨道日出", category: .orbit,
                    credit: "M. Kornmesser (ESA/Hubble)", approximateSize: "115 MB"),
        OnlineVideo(id: "hubble_earth_4k_hubble", title: "地球上空的哈勃", category: .orbit,
                    credit: "M. Kornmesser (ESA/Hubble)", approximateSize: "204 MB"),
        OnlineVideo(id: "hubble_earth_4k_rising", title: "哈勃掠过太阳", category: .orbit,
                    credit: "M. Kornmesser (ESA/Hubble)", approximateSize: "224 MB"),
        OnlineVideo(id: "heic2608d", title: "飞越三裂星云", category: .deepSpace, previewFormat: "hd_1080p25_screen", previewExtension: "mp4",
                    credit: "NASA, ESA, STScI, Leah Hustak (STScI), Christian Nieves (STScI). Image Processing: J. DePasquale (STScI), A. Pagan (STScI). Contributors: Subaru Telescope, R. Gendler. Acknowledgement: G. Bacon (STScI), J. Muzerolle (STScI), F. Summers (STScI)",
                    approximateSize: "159 MB"),
        OnlineVideo(id: "heic1511a", title: "超大质量黑洞喷流", category: .deepSpace,
                    credit: "ESA/Hubble, L. Calçada (ESO)", approximateSize: "132 MB"),
        OnlineVideo(id: "heic1620c", title: "穿行遥远星系", category: .deepSpace, previewExtension: "mp4",
                    credit: "ESA/Hubble, M. Kornmesser", approximateSize: "178 MB"),
        OnlineVideo(id: "eso1825e", title: "银河中心的恒星轨迹", category: .deepSpace, provider: .eso, previewExtension: "mp4",
                    credit: "ESO/MPE", approximateSize: "74 MB"),
        OnlineVideo(id: "Geminidstimelapse2", title: "双子座流星雨", category: .nightSky, provider: .eso,
                    credit: "ESO/Gianluca Lombardi (glphoto.it)", approximateSize: "39 MB"),
        OnlineVideo(id: "bt_lasilla2_ntt", title: "拉西拉天文台银河", category: .nightSky, provider: .eso, previewExtension: "mp4",
                    credit: "ESO/B. Tafreshi (twanight.org)", approximateSize: "82 MB"),
        OnlineVideo(id: "uhd_cm_paranal_cc", title: "帕拉纳尔日落", category: .nightSky, provider: .eso, previewFormat: "hd_and_apple",
                    credit: "ESO/C. Malin (christophmalin.com)", approximateSize: "164 MB"),
        OnlineVideo(id: "uhd-cm-vlt2014-4", title: "阿塔卡马星空", category: .nightSky, provider: .eso, previewExtension: "mp4",
                    credit: "ESO/C. Malin (christophmalin.com)", approximateSize: "338 MB")
    ]

    var filename: String { "\(id).mp4" }
    var sourceURL: URL { provider.website.appendingPathComponent(id, isDirectory: true) }
    var thumbnailURL: URL { provider.media.appendingPathComponent("videoframe/\(id).jpg") }

    func videoURL(preview: Bool) -> URL {
        let path = preview ? "\(previewFormat)/\(id).\(previewExtension)" : "ultra_hd/\(filename)"
        return provider.media.appendingPathComponent(path)
    }

    func cachedWallpaper(in cache: URL, preview: Bool = false) -> Wallpaper {
        let name = preview ? "preview-\(id).\(previewExtension)" : filename
        return Wallpaper(title: title, url: cache.appendingPathComponent(name))
    }

    func localWallpaper(cache: URL, session: URLSession, preview: Bool = false,
                        progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws -> Wallpaper {
        let wallpaper = cachedWallpaper(in: cache, preview: preview)
        return try await wallpaper.download(from: videoURL(preview: preview), require4K: !preview, session: session, progress: progress)
    }
}

@MainActor
final class WallpaperApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, ObservableObject {
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Swayframe"

    private var statusItem: NSStatusItem?
    private var libraryWindow: NSWindow?
    private var downloadsWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var playback: [DesktopPlayback] = []
    private var asset: AVURLAsset?
    private var videoSize: CGSize?
    private var request: Task<Void, Never>?
    private var displaysAreAwake = true
    private let defaults: UserDefaults
    @Published private(set) var currentWallpaper: Wallpaper?
    @Published private(set) var loadingTitle: String?
    @Published private(set) var activeDownloadID: UUID?
    @Published private(set) var isPaused = false
    @Published private(set) var libraryIsVisible = false
    @Published private(set) var imports: [Wallpaper] = []
    @Published var category: LibraryCategory = .all
    @Published var searchText = ""
    @Published private(set) var screenPixelSize = CGSize.zero
    @Published var framing: WallpaperFraming = .fit {
        didSet {
            guard framing != oldValue else { return }
            defaults.set(framing.rawValue, forKey: "wallpaperFraming")
            playback.forEach { $0.setFraming(framing) }
        }
    }
    @Published var previewSelection: LibraryItem?
    @Published var playbackError: String?
    @Published private(set) var downloadDirectory: URL
    private var previousDownloadDirectories: [URL]
    let updater = ReleaseUpdater()
    let downloads = DownloadCenter()
    private lazy var browserDownloads = WallpaperBrowserDownloads(center: downloads)

    let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.codex.desktopwallpaper/ESA-Hubble", isDirectory: true)
    static let defaultDownloadDirectory = URL.downloadsDirectory.appendingPathComponent("Swayframe", isDirectory: true)

    var canRestoreSystemWallpaper: Bool { currentWallpaper != nil || loadingTitle != nil }
    var visibleItems: [LibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = imports.map(LibraryItem.local) + OnlineVideo.collection.map(LibraryItem.online)
        return items.filter { $0.matches(category: category, query: query) }
    }

    var visibleSelection: LibraryItem? {
        let items = visibleItems
        if let previewSelection, items.contains(previewSelection) { return previewSelection }
        return items.first
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        downloadDirectory = defaults.string(forKey: "downloadDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultDownloadDirectory
        previousDownloadDirectories = (defaults.stringArray(forKey: "previousDownloadDirectories") ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        super.init()
        imports = (defaults.stringArray(forKey: "importedVideoPaths") ?? []).map {
            let url = URL(fileURLWithPath: $0)
            return Wallpaper(title: url.deletingPathExtension().lastPathComponent, url: url)
        }
        framing = defaults.string(forKey: "wallpaperFraming").flatMap(WallpaperFraming.init(rawValue:)) ?? .fit
        refreshScreenSize()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: Self.displayName)
        item.button?.toolTip = Self.displayName
        let menu = NSMenu(title: Self.displayName)
        menu.delegate = self
        item.menu = menu
        statusItem = item

        let windows = NotificationCenter.default
        windows.addObserver(self, selector: #selector(rebuildDesktop), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displaysDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        showLibrary()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelRequest()
        browserDownloads.cancelAll()
        playback.forEach { $0.close() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        add("打开素材库", action: #selector(openLibrary), to: menu)
        add("下载…", action: #selector(openDownloads), to: menu)
        menu.addItem(.separator())
        if let loadingTitle {
            menu.addItem(NSMenuItem(title: "正在读取 \(loadingTitle)…", action: nil, keyEquivalent: ""))
            add("取消", action: #selector(cancelRequest), to: menu)
        }
        if currentWallpaper != nil {
            add(isPaused ? "继续播放" : "暂停播放", action: #selector(togglePause), to: menu)
        }
        add("恢复系统壁纸", action: #selector(restoreSystemWallpaper), to: menu)
        add("设置…", action: #selector(openSettings), to: menu).keyEquivalent = ","
        add("退出 \(Self.displayName)", action: #selector(quit), to: menu)
    }

    @discardableResult
    private func add(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func openLibrary() { showLibrary() }

    @objc private func openDownloads() { showDownloads() }
    @objc private func openSettings() { showSettings() }

    func showDownloads(activate: Bool = true) {
        if downloadsWindow == nil {
            let view = DownloadsView(center: downloads) { [weak self] id in self?.cancelDownload(id) }
            downloadsWindow = auxiliaryWindow("下载", width: 520, height: 360, content: view, resizable: true)
        }
        if activate {
            NSApp.activate()
            downloadsWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func startSourceDownload(_ download: WKDownload, source: AnimeSource) {
        browserDownloads.start(download, from: source, directory: downloadDirectory)
    }

    private func cancelDownload(_ id: UUID) {
        if id == activeDownloadID { cancelRequest() }
        else { browserDownloads.cancel(id) }
    }

    func showSettings(activate: Bool = true) {
        if settingsWindow == nil {
            settingsWindow = auxiliaryWindow("Swayframe 设置", width: 700, height: 478,
                                             content: WallpaperSettingsView(app: self), resizable: false)
        }
        if activate {
            NSApp.activate()
            settingsWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private func auxiliaryWindow<Content: View>(_ title: String, width: CGFloat, height: CGFloat,
                                                content: Content, resizable: Bool) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: style,
                              backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.073, green: 0.082, blue: 0.106, alpha: 1)
        window.contentViewController = NSHostingController(rootView: content)
        window.setContentSize(CGSize(width: width, height: height))
        window.center()
        return window
    }

    func showLibrary(activate: Bool = true) {
        if libraryWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 680),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = Self.displayName
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 800, height: 555)
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(red: 0.073, green: 0.082, blue: 0.106, alpha: 1)
            window.contentViewController = NSHostingController(rootView: LibraryView(app: self))
            let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1100, height: 720)
            window.setContentSize(NSSize(width: min(1060, visible.width - 32), height: min(690, visible.height - 40)))
            window.delegate = self
            window.center()
            libraryWindow = window
        }
        libraryIsVisible = true
        if activate {
            NSApp.activate()
            libraryWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) { libraryIsVisible = false }
    func windowDidMiniaturize(_ notification: Notification) { libraryIsVisible = false }
    func windowDidDeminiaturize(_ notification: Notification) { libraryIsVisible = true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLibrary()
        return true
    }

    func apply(_ item: LibraryItem) {
        let directory = downloadDirectory
        let cached = existingDownload(of: item)
        let needsDownload = cached == nil && item.cachedOriginal(in: directory) != nil
        load(item.title, trackDownload: needsDownload) { progress in
            if let cached { return cached }
            switch item {
            case let .local(wallpaper): return wallpaper
            case let .online(video): return try await video.localWallpaper(cache: directory, session: .shared, progress: progress)
            case let .anime(video): return try await video.localWallpaper(cache: directory, session: .shared, progress: progress)
            }
        }
    }

    func existingDownload(of item: LibraryItem) -> Wallpaper? {
        for directory in [downloadDirectory] + previousDownloadDirectories + [cache] {
            if let original = item.cachedOriginal(in: directory), FileManager.default.fileExists(atPath: original.url.path) {
                return original
            }
        }
        return nil
    }

    func changeDownloadDirectory(to directory: URL) {
        let directory = directory.standardizedFileURL
        guard directory.path != downloadDirectory.path else { return }
        previousDownloadDirectories = [downloadDirectory] + previousDownloadDirectories.filter { $0.path != directory.path }
        defaults.set(previousDownloadDirectories.map(\.path), forKey: "previousDownloadDirectories")
        defaults.set(directory.path, forKey: "downloadDirectory")
        downloadDirectory = directory
    }

    func openVideo() {
        let panel = NSOpenPanel()
        panel.title = "选择视频壁纸"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v")].compactMap { $0 }
        panel.directoryURL = .picturesDirectory
        NSApp.activate()
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url, let self else { return }
            self.category = .local
            self.searchText = ""
            if let existing = self.imports.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                self.previewSelection = .local(existing)
                return
            }
            let item = Wallpaper(title: url.deletingPathExtension().lastPathComponent, url: url)
            self.imports.append(item)
            self.defaults.set(self.imports.map { $0.url.path }, forKey: "importedVideoPaths")
            self.previewSelection = .local(item)
        }
    }

    private func load(_ title: String, trackDownload: Bool,
                      resolve: @escaping ((@Sendable (TransferProgress) -> Void)?) async throws -> Wallpaper) {
        cancelRequest()
        loadingTitle = title
        let progress: (@Sendable (TransferProgress) -> Void)?
        if trackDownload {
            let id = downloads.begin(title)
            let center = downloads
            activeDownloadID = id
            progress = { event in Task { @MainActor in center.update(id, event) } }
        } else {
            progress = nil
        }
        request = Task { [weak self] in
            do {
                let wallpaper = try await resolve(progress)
                let asset = try await wallpaper.playableAsset()
                let size = try await asset.displayVideoSize()
                try Task.checkCancellation()
                guard let self else { return }
                self.currentWallpaper = wallpaper
                self.asset = asset
                self.videoSize = size
                self.isPaused = false
                self.rebuildDesktop()
                let bytes = (try? wallpaper.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
                self.endRequest(.completed, finalBytes: bytes, file: wallpaper.url)
            } catch {
                guard !Task.isCancelled else { return }
                self?.endRequest(.failed(error.localizedDescription))
                self?.playbackError = "无法应用「\(title)」\n\(error.localizedDescription)"
            }
        }
    }

    @objc func cancelRequest() {
        request?.cancel()
        endRequest(.canceled)
    }

    private func endRequest(_ status: DownloadCenter.Status, finalBytes: Int64? = nil, file: URL? = nil) {
        if let id = activeDownloadID { downloads.finish(id, as: status, finalBytes: finalBytes, file: file) }
        activeDownloadID = nil
        request = nil
        loadingTitle = nil
    }

    @objc private func rebuildDesktop() {
        refreshScreenSize()
        playback.forEach { $0.close() }
        playback = []
        guard let asset, let videoSize else { return }
        playback = NSScreen.screens.map { DesktopPlayback(screen: $0, asset: asset, videoSize: videoSize, framing: framing) }
        playback.forEach { $0.window.orderFrontRegardless() }
        syncPlayback()
    }

    private func refreshScreenSize() {
        guard let screen = NSScreen.screens.first else { return }
        screenPixelSize = CGSize(width: screen.frame.width * screen.backingScaleFactor,
                                 height: screen.frame.height * screen.backingScaleFactor)
    }

    @objc private func displaysDidSleep() {
        displaysAreAwake = false
        syncPlayback()
    }

    @objc private func displaysDidWake() {
        displaysAreAwake = true
        syncPlayback()
    }

    @objc func togglePause() {
        isPaused.toggle()
        syncPlayback()
    }

    private func syncPlayback() {
        for surface in playback {
            if displaysAreAwake && !isPaused {
                surface.player.play()
            } else {
                surface.player.pause()
            }
        }
    }

    @objc func restoreSystemWallpaper() {
        cancelRequest()
        currentWallpaper = nil
        asset = nil
        videoSize = nil
        isPaused = false
        playbackError = nil
        playback.forEach { $0.close() }
        playback.removeAll()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
