import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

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

    func download(from remote: URL, expectedSize: CGSize?, session: URLSession,
                  progress: (@Sendable (TransferProgress) -> Void)? = nil,
                  headers: [String: String] = [:], acceptedHost: String? = nil) async throws -> Wallpaper {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) { return self }

        var request = URLRequest(url: remote)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (temporary, response): (URL, URLResponse)
        if let progress {
            let transfer = TrackedTransfer(report: progress)
            (temporary, response) = try await transfer.download(request, configuration: session.configuration)
        } else {
            (temporary, response) = try await session.download(for: request)
        }
        defer { try? fileManager.removeItem(at: temporary) }
        try Task.checkCancellation()
        let host = response.url?.host
        let matchesSource = host == remote.host || acceptedHost.map { source in
            host == source || host?.hasSuffix("." + source) == true
        } == true
        guard (response as? HTTPURLResponse)?.statusCode == 200, remote.scheme == "https",
              response.url?.scheme == "https", matchesSource else {
            throw WallpaperError.downloadFailed
        }

        let folder = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        defer { try? fileManager.removeItem(at: staging) }
        if acceptedHost != nil, try VideoArchive.isZIP(temporary) {
            try VideoArchive.extract(from: temporary, to: staging)
        } else {
            try fileManager.moveItem(at: temporary, to: staging)
        }
        let asset = try await Wallpaper(title: title, url: staging).playableAsset()
        if let expectedSize {
            let size = try await asset.displayVideoSize()
            guard size == expectedSize else { throw WallpaperError.sourceUnavailable }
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
        case .sourceUnavailable: "来源未提供符合要求的可播放原片。可以稍后重试。"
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

enum LibraryCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case local = "本地"
    case anime = "二次元"
    case orbit = "地球轨道"
    case deepSpace = "深空"
    case nightSky = "星空延时"
    case animals = "动物"
    case landscape = "风景"
    case cyberpunk = "赛博朋克"
    case fantasy = "奇幻"

    case abstract = "抽象"
    case cartoon = "卡通"
    case cgi = "CGI"
    case game = "游戏"
    case girls = "女性角色"
    case guys = "男性角色"
    case medieval = "中世纪"
    case memes = "梗图"
    case mmd = "MMD"
    case music = "音乐"
    case nature = "自然"
    case pixelArt = "像素艺术"
    case relaxing = "放松"
    case retro = "复古"
    case sciFi = "科幻"
    case sports = "运动"
    case technology = "科技"
    case television = "电视"
    case vehicle = "载具"
    case unspecified = "未指定"

    // Genre order from the Wallpaper Engine workshop.
    static let genres: [Self] = [
        .abstract, .animals, .anime, .cartoon, .cgi, .cyberpunk, .fantasy, .game, .girls,
        .guys, .landscape, .medieval, .memes, .mmd, .music, .nature, .pixelArt, .relaxing,
        .retro, .sciFi, .sports, .technology, .television, .vehicle
    ]

    // WordPress category and tag IDs from the public wallpaper catalog.
    enum CatalogTerm {
        case category(Int)
        case tags([Int])
        case unclassified
    }

    var catalogTerm: CatalogTerm? {
        switch self {
        case .abstract: .category(3)
        case .animals: .category(11)
        case .anime: .category(4)
        case .cartoon: .tags([2438, 2030])
        case .cgi: .category(7)
        case .cyberpunk: .tags([705])
        case .fantasy: .category(9)
        case .game: .category(1)
        case .girls: .tags([697, 415, 372, 4144])
        case .guys: .tags([1237, 1310])
        case .landscape: .tags([1191, 3171])
        case .medieval: .tags([1938, 325])
        case .memes: .tags([2849])
        case .mmd: .tags([1846])
        case .music: .tags([498])
        case .nature: .category(5)
        case .pixelArt: .tags([6562, 752])
        case .relaxing: .tags([615])
        case .retro: .tags([2275, 4015])
        case .sciFi: .category(8)
        case .sports: .tags([3675, 584])
        case .technology: .category(10)
        case .television: .tags([3322])
        case .vehicle: .category(14)
        case .unspecified: .unclassified
        case .local, .orbit, .deepSpace, .nightSky: nil
        }
    }

    var id: Self { self }
}

struct OnlineVideo: Equatable {
    enum Provider: String, CaseIterable {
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
        return try await wallpaper.download(from: videoURL(preview: preview), expectedSize: preview ? nil : CGSize(width: 3840, height: 2160), session: session, progress: progress)
    }
}

@MainActor
final class WallpaperApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, ObservableObject {
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Swayframe"

    private var statusItem: NSStatusItem?
    private var libraryWindow: NSWindow?
    private var downloadsWindow: NSWindow?
    private var settingsWindow: NSWindow?
    @Published private var fullScreenPreviewWindow: FullScreenPreviewWindow?
    private var request: Task<Void, Never>?
    private let defaults: UserDefaults
    private let agent: WallpaperAgentController
    private let downloadSession: URLSession
    @Published private(set) var currentWallpaper: Wallpaper?
    @Published private(set) var loadingTitle: String?
    @Published private(set) var activeDownloadID: UUID?
    @Published private(set) var isPaused = false
    @Published private(set) var libraryIsVisible = false
    @Published private(set) var imports: [Wallpaper] = []
    @Published private(set) var downloadedVideos: [Wallpaper] = []
    @Published var category: LibraryCategory = .local
    @Published var searchText = ""
    @Published private(set) var screenPixelSize = CGSize.zero
    @Published var framing: WallpaperFraming = .fit {
        didSet {
            guard framing != oldValue else { return }
            defaults.set(framing.rawValue, forKey: "wallpaperFraming")
            updateAgent(framing: framing, paused: isPaused)
        }
    }
    @Published var previewSelection: LibraryItem?
    @Published var playbackError: String?
    @Published private(set) var downloadDirectory: URL
    @Published private(set) var downloadRevision = 0
    @Published private(set) var previewCacheRevision = 0
    @Published private(set) var isClearingPreviewCache = false
    private var previousDownloadDirectories: [URL]
    let updater = ReleaseUpdater()
    let downloads = DownloadCenter()

    let previewCache: VideoPreviewCache
    static let defaultDownloadDirectory = URL.downloadsDirectory.appendingPathComponent("Swayframe", isDirectory: true)

    var canRestoreSystemWallpaper: Bool { currentWallpaper != nil || loadingTitle != nil }
    var isFullScreenPreviewOpen: Bool { fullScreenPreviewWindow != nil }
    var visibleItems: [LibraryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = (imports + downloadedVideos).map(LibraryItem.local) + OnlineVideo.collection.map(LibraryItem.online)
        return items.filter { $0.matches(category: category, query: query) }
    }

    init(defaults: UserDefaults = .standard, agent: WallpaperAgentController = WallpaperAgentController(),
         previewCache: VideoPreviewCache = .shared, downloadSession: URLSession = .shared) {
        self.defaults = defaults
        self.agent = agent
        self.previewCache = previewCache
        self.downloadSession = downloadSession
        downloadDirectory = defaults.string(forKey: "downloadDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultDownloadDirectory
        previousDownloadDirectories = (defaults.stringArray(forKey: "previousDownloadDirectories") ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        super.init()
        imports = (defaults.stringArray(forKey: "importedVideoPaths") ?? []).map {
            let url = URL(fileURLWithPath: $0)
            return Wallpaper(title: url.deletingPathExtension().lastPathComponent, url: url)
        }
        if let active = agent.current, FileManager.default.fileExists(atPath: active.file.path) {
            currentWallpaper = Wallpaper(title: active.title, url: active.file)
            isPaused = active.paused
        }
        framing = defaults.string(forKey: "wallpaperFraming").flatMap(WallpaperFraming.init(rawValue:)) ?? .fit
        refreshScreenSize()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        do { try agent.ensureRunning() }
        catch { playbackError = "无法启动壁纸播放进程。\n\(error.localizedDescription)" }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: Self.displayName)
        item.button?.toolTip = Self.displayName
        let menu = NSMenu(title: Self.displayName)
        menu.delegate = self
        item.menu = menu
        statusItem = item

        let windows = NotificationCenter.default
        windows.addObserver(self, selector: #selector(configureSheetPointers), name: NSWindow.didBecomeKeyNotification, object: nil)
        windows.addObserver(self, selector: #selector(refreshScreenSize), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showLibrary()
    }

    @objc private func configureSheetPointers(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.sheetParent != nil,
              !(window is NSSavePanel), let content = window.contentView else { return }
        ControlCursorView.install(in: content)
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelRequest()
    }

    func applicationDidResignActive(_ notification: Notification) {
        fullScreenPreviewWindow?.close()
    }

    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let application = NSMenu(title: Self.displayName)
        appItem.submenu = application
        main.addItem(appItem)
        add("设置…", action: #selector(openSettings), to: application).keyEquivalent = ","
        application.addItem(.separator())
        add("退出 \(Self.displayName)", action: #selector(quit), to: application).keyEquivalent = "q"

        let edit = NSMenu(title: "编辑")
        let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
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
            let view = DownloadsView(center: downloads, app: self) { [weak self] id in self?.cancelDownload(id) }
            downloadsWindow = auxiliaryWindow("下载", width: 585, height: 405, content: view, resizable: true)
        }
        downloadRevision += 1
        if activate {
            NSApp.activate()
            downloadsWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private func cancelDownload(_ id: UUID) {
        if id == activeDownloadID { cancelRequest() }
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
        window.backgroundColor = .libraryBackground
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
            window.backgroundColor = .libraryBackground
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

    func showFullScreenPreview(_ item: LibraryItem) {
        guard fullScreenPreviewWindow == nil, let screen = libraryWindow?.screen ?? NSScreen.main else { return }
        let window = FullScreenPreviewWindow(contentRect: screen.frame, styleMask: .borderless,
                                             backing: .buffered, defer: false)
        window.title = "全屏预览 · \(item.title)"
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.hasShadow = false
        window.hidesOnDeactivate = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        window.delegate = self
        let view = FullScreenMaterialPreview(item: item, app: self) { [weak window] in window?.close() }
        window.contentViewController = NSHostingController(rootView: view)
        window.setFrame(screen.frame, display: false)
        fullScreenPreviewWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === fullScreenPreviewWindow {
            fullScreenPreviewWindow = nil
            window.contentView = nil
            if NSApp.isActive, libraryIsVisible { libraryWindow?.makeKey() }
        } else if window === libraryWindow {
            libraryIsVisible = false
            fullScreenPreviewWindow?.close()
        }
    }
    func windowDidMiniaturize(_ notification: Notification) { libraryIsVisible = false }
    func windowDidDeminiaturize(_ notification: Notification) { libraryIsVisible = true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLibrary()
        return true
    }

    func apply(_ item: LibraryItem) {
        requestWallpaper(item, applyToDesktop: true)
    }

    func download(_ item: LibraryItem) {
        requestWallpaper(item, applyToDesktop: false)
    }

    private func requestWallpaper(_ item: LibraryItem, applyToDesktop: Bool) {
        let directory = downloadDirectory
        let session = downloadSession
        let cached = existingDownload(of: item)
        let needsDownload = cached == nil && item.cachedOriginal(in: directory) != nil
        guard applyToDesktop || needsDownload else { return }
        load(item.title, trackDownload: needsDownload, applyToDesktop: applyToDesktop) { progress in
            if let cached { return cached }
            switch item {
            case let .local(wallpaper): return wallpaper
            case let .online(video): return try await video.localWallpaper(cache: directory, session: session, progress: progress)
            case let .anime(video): return try await video.localWallpaper(cache: directory, session: session, progress: progress)
            }
        }
    }

    func existingDownload(of item: LibraryItem) -> Wallpaper? {
        for directory in downloadRoots {
            if let original = item.cachedOriginal(in: directory), FileManager.default.fileExists(atPath: original.url.path) {
                return original
            }
        }
        return nil
    }

    private var downloadRoots: [URL] {
        [downloadDirectory] + previousDownloadDirectories + [VideoPreviewCache.legacyRoot, Self.defaultDownloadDirectory]
    }

    private var protectedPreviewPaths: Set<String> {
        let files = imports.map(\.url) + [agent.current?.file ?? currentWallpaper?.url].compactMap { $0 }
        return Set(files.map { $0.standardizedFileURL.path })
    }

    func previewStorageUsage() async throws -> PreviewStorageUsage {
        let protected = protectedPreviewPaths
        let helper = agent.current == nil ? nil : agent.helper
        async let previews = previewCache.diskUsage(protecting: protected)
        async let thumbnails = ThumbnailCache.shared.diskUsage()
        let memory = Task.detached { PreviewStorageUsage.applicationMemory(helper: helper) }
        return try await PreviewStorageUsage(cacheBytes: previews + thumbnails, memoryBytes: memory.value)
    }

    func clearPreviewCache() async throws -> PreviewStorageUsage {
        guard !isClearingPreviewCache else { return try await previewStorageUsage() }
        isClearingPreviewCache = true
        previewCacheRevision += 1
        defer { isClearingPreviewCache = false }
        try await previewCache.clear(protecting: protectedPreviewPaths)
        try await ThumbnailCache.shared.clear()
        return try await previewStorageUsage()
    }

    func downloadedWallpapers() async -> [DownloadedWallpaper] {
        let roots = downloadRoots
        let imported = Set(imports.map { $0.url.standardizedFileURL.path })
        var result = await Task.detached(priority: .utility) {
            DownloadedWallpaper.scan(roots: roots, excluding: imported)
        }.value
        let titles = await AnimeSearchCache.shared.titles(for: Set(result.compactMap(\.animeID)))
        for index in result.indices {
            if let id = result[index].animeID, let title = titles[id] { result[index].title = title }
        }
        return result
    }

    func refreshDownloadedVideos() async {
        let files = await downloadedWallpapers()
        guard !Task.isCancelled else { return }
        downloadedVideos = files.filter(\.isVideo).map { Wallpaper(title: $0.title, url: $0.file) }
    }

    func isWallpaperInUse(_ file: URL) -> Bool {
        let selected = agent.current?.file ?? currentWallpaper?.url
        return selected?.standardizedFileURL.path == file.standardizedFileURL.path
    }

    func trashDownload(_ item: DownloadedWallpaper) throws {
        guard !isWallpaperInUse(item.file) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "请先恢复系统壁纸或切换到其他素材。"])
        }
        let values = try item.file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.trashItem(at: item.file, resultingItemURL: nil)
        downloads.forgetFile(item.file)
        downloadRevision += 1
    }

    func changeDownloadDirectory(to directory: URL) {
        let directory = directory.standardizedFileURL
        guard directory.path != downloadDirectory.path else { return }
        previousDownloadDirectories = [downloadDirectory] + previousDownloadDirectories.filter { $0.path != directory.path }
        defaults.set(previousDownloadDirectories.map(\.path), forKey: "previousDownloadDirectories")
        defaults.set(directory.path, forKey: "downloadDirectory")
        downloadDirectory = directory
        downloadRevision += 1
    }

    func openVideo() {
        let panel = NSOpenPanel()
        panel.title = "选择视频壁纸"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v")].compactMap { $0 }
        panel.directoryURL = .picturesDirectory
        NSApp.activate()
        panel.begin { [weak self] result in
            guard result == .OK else { return }
            self?.importVideos(panel.urls)
        }
    }

    func importVideos(_ urls: [URL]) {
        let known = imports + downloadedVideos
        var existing = Set(known.map { $0.url.standardizedFileURL.path })
        let additions = urls.map(\.standardizedFileURL).filter { existing.insert($0.path).inserted }.map {
            Wallpaper(title: $0.deletingPathExtension().lastPathComponent, url: $0)
        }
        guard let first = additions.first ?? known.first(where: { wallpaper in
            urls.contains { $0.standardizedFileURL.path == wallpaper.url.standardizedFileURL.path }
        }) else { return }
        if !additions.isEmpty {
            imports.append(contentsOf: additions)
            defaults.set(imports.map { $0.url.path }, forKey: "importedVideoPaths")
            downloadRevision += 1
        }
        category = .local
        searchText = ""
        previewSelection = .local(first)
    }

    private func load(_ title: String, trackDownload: Bool, applyToDesktop: Bool,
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
                try Task.checkCancellation()
                guard let self else { return }
                if applyToDesktop {
                    let asset = try await wallpaper.playableAsset()
                    let size = try await asset.displayVideoSize()
                    try Task.checkCancellation()
                    try self.agent.apply(file: wallpaper.url, title: wallpaper.title, size: size, framing: self.framing)
                    self.currentWallpaper = wallpaper
                    self.isPaused = false
                }
                let bytes = (try? wallpaper.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
                self.endRequest(.completed, finalBytes: bytes, file: wallpaper.url)
            } catch {
                guard !Task.isCancelled else { return }
                self?.endRequest(.failed(error.localizedDescription))
                let action = applyToDesktop ? "应用" : "下载"
                self?.playbackError = "无法\(action)「\(title)」\n\(error.localizedDescription)"
            }
        }
    }

    @objc func cancelRequest() {
        request?.cancel()
        endRequest(.canceled)
    }

    private func endRequest(_ status: DownloadCenter.Status, finalBytes: Int64? = nil, file: URL? = nil) {
        if let id = activeDownloadID {
            downloads.finish(id, as: status, finalBytes: finalBytes, file: file)
            downloadRevision += 1
        }
        activeDownloadID = nil
        request = nil
        loadingTitle = nil
    }

    @objc private func refreshScreenSize() {
        guard let screen = NSScreen.screens.first else { return }
        screenPixelSize = CGSize(width: screen.frame.width * screen.backingScaleFactor,
                                 height: screen.frame.height * screen.backingScaleFactor)
        if let preview = fullScreenPreviewWindow {
            preview.setFrame((preview.screen ?? libraryWindow?.screen ?? screen).frame, display: true)
        }
    }

    @objc func togglePause() {
        isPaused.toggle()
        updateAgent(framing: framing, paused: isPaused)
    }

    private func updateAgent(framing: WallpaperFraming, paused: Bool) {
        do { try agent.update(framing: framing, paused: paused) }
        catch { playbackError = "无法更新动态壁纸。\n\(error.localizedDescription)" }
    }

    @objc func restoreSystemWallpaper() {
        cancelRequest()
        do {
            try agent.stop()
            currentWallpaper = nil
            isPaused = false
            playbackError = nil
        } catch {
            playbackError = "无法恢复系统壁纸。\n\(error.localizedDescription)"
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

private final class FullScreenPreviewWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            close()
            return
        }
        super.sendEvent(event)
    }
}
