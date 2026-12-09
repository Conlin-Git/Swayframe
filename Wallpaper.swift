import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct Wallpaper: Codable, Equatable {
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
        let temporary: URL
        let checkpoint = DownloadCheckpoint(url)
        if let progress {
            let transfer = ResumableTransfer(checkpoint: checkpoint, acceptedHost: acceptedHost, report: progress)
            temporary = try await transfer.download(request, configuration: session.configuration)
        } else {
            let (file, response) = try await session.download(for: request)
            let host = response.url?.host
            let matchesSource = host == remote.host || acceptedHost.map { host == $0 || host?.hasSuffix("." + $0) == true } == true
            guard (response as? HTTPURLResponse)?.statusCode == 200, remote.scheme == "https",
                  response.url?.scheme == "https", matchesSource else {
                try? fileManager.removeItem(at: file)
                throw WallpaperError.downloadFailed
            }
            temporary = file
        }
        defer { if progress == nil { try? fileManager.removeItem(at: temporary) } }
        try Task.checkCancellation()
        let folder = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent("." + UUID().uuidString).appendingPathExtension(url.pathExtension)
        defer { try? fileManager.removeItem(at: staging) }
        do {
            if acceptedHost != nil, try VideoArchive.isZIP(temporary) {
                try VideoArchive.extract(from: temporary, to: staging)
            } else if progress != nil {
                do { try fileManager.linkItem(at: temporary, to: staging) }
                catch { try fileManager.copyItem(at: temporary, to: staging) }
            } else {
                try fileManager.moveItem(at: temporary, to: staging)
            }
            let asset = try await Wallpaper(title: title, url: staging).playableAsset()
            if let expectedSize {
                let size = try await asset.displayVideoSize()
                guard size == expectedSize else { throw WallpaperError.sourceUnavailable }
            }
        } catch {
            if progress != nil && !Task.isCancelled { checkpoint.discard() }
            throw error
        }
        try Task.checkCancellation()
        do {
            try fileManager.moveItem(at: staging, to: url)
        } catch CocoaError.fileWriteFileExists {
            // Another request already saved this video.
        }
        if progress != nil { checkpoint.discard() }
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

struct OnlineVideo: Codable, Equatable {
    enum Provider: String, Codable, CaseIterable {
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
    private var pendingLocalFile: URL? {
        didSet { refreshWallpaperUse() }
    }
    private var persistedWallpaperFile: URL?
    private var wallpaperStateObservation: DispatchSourceFileSystemObject?
    @Published private(set) var wallpaperUse = WallpaperUseSnapshot(files: [])
    private var request: Task<Void, Never>?
    private let defaults: UserDefaults
    private let agent: WallpaperAgentController
    private let downloadSession: URLSession
    @Published private(set) var currentWallpaper: Wallpaper?
    @Published private(set) var applyingItem: LibraryItem?
    private var loadingTitle: String? { applyingItem?.title }
    private struct DownloadJob {
        let id: UUID
        let item: LibraryItem
        let directory: URL
        var task: Task<Void, Never>?
    }
    @Published private var jobs: [DownloadJob] = []
    var hasDownloads: Bool { !jobs.isEmpty }
    func transferStatus(for item: LibraryItem) -> DownloadCenter.Status? {
        guard let job = jobs.first(where: { $0.item.id == item.id }) else { return nil }
        return job.task == nil ? .queued : .running
    }

    @Published private(set) var favorites: [LibraryItem] = []

    func isFavorite(_ item: LibraryItem) -> Bool { favorites.contains { $0.id == item.id } }

    func toggleFavorite(_ item: LibraryItem) {
        if isFavorite(item) { favorites.removeAll { $0.id == item.id } }
        else { favorites.insert(item, at: 0) }
        saveFavorites()
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(favorites) { defaults.set(data, forKey: "libraryFavorites") }
    }

    private func loadFavorites() {
        if let data = defaults.data(forKey: "libraryFavorites"),
           let saved = try? JSONDecoder().decode([LibraryItem].self, from: data) {
            favorites = saved
            return
        }
        let anime = defaults.data(forKey: "animeFavorites").flatMap { try? JSONDecoder().decode([AnimeVideo].self, from: $0) } ?? []
        let local = (defaults.stringArray(forKey: "favoriteLocalPaths") ?? []).map { path in
            let file = URL(fileURLWithPath: path).standardizedFileURL
            return LibraryItem.local(Wallpaper(title: file.deletingPathExtension().lastPathComponent, url: file))
        }
        var seen = Set<String>()
        favorites = (anime.map(LibraryItem.anime) + local).filter { seen.insert($0.id).inserted }
        saveFavorites()
    }

    @Published private(set) var isPaused = false
    @Published private(set) var libraryIsVisible = false
    @Published private(set) var imports: [Wallpaper] = []
    private struct DownloadSnapshot {
        var paths: [String: String] = [:]
        var entries: [DownloadedWallpaper] = []
        var videos: [Wallpaper] = []
    }
    @Published private var downloaded = DownloadSnapshot()
    var downloadedEntries: [DownloadedWallpaper] { downloaded.entries }
    var downloadedVideos: [Wallpaper] { downloaded.videos }
    private var downloadScan: (revision: Int, task: Task<[DownloadedWallpaper], Never>)?
    private var scannedDownloadRevision: Int?
    var hasScannedDownloads: Bool { scannedDownloadRevision != nil }
    @Published var category: LibraryCategory = .local
    @Published var searchText = ""
    @Published private(set) var screenPixelSize = CGSize.zero
    @Published var framing: WallpaperFraming = .fit {
        didSet {
            guard framing != oldValue else { return }
            defaults.set(framing.rawValue, forKey: "wallpaperFraming")
            if currentWallpaper != nil { updateAgent(framing: framing) }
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
    let downloads: DownloadCenter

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
        self.downloads = DownloadCenter(defaults: defaults)
        self.downloadSession = downloadSession
        downloadDirectory = defaults.string(forKey: "downloadDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultDownloadDirectory
        previousDownloadDirectories = (defaults.stringArray(forKey: "previousDownloadDirectories") ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        super.init()
        loadFavorites()
        imports = (defaults.stringArray(forKey: "importedVideoPaths") ?? []).map {
            let url = URL(fileURLWithPath: $0)
            return Wallpaper(title: url.deletingPathExtension().lastPathComponent, url: url)
        }
        framing = defaults.string(forKey: "wallpaperFraming").flatMap(WallpaperFraming.init(rawValue:)) ?? .fit
        refreshWallpaperState()
        refreshScreenSize()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        if #available(macOS 26, *), let iconURL = Bundle.main.url(forResource: "DockIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            let tile = NSApp.dockTile
            let artwork = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
            artwork.image = icon
            artwork.imageScaling = .scaleProportionallyUpOrDown
            tile.contentView = artwork
            tile.display()
        }
        if FileManager.default.fileExists(atPath: ScreenSaverIntegration.installedModule.path) {
            syncScreenSaver(updateModule: true)
        }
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
        wallpaperStateObservation?.cancel()
        downloadScan?.task.cancel()
        for job in jobs { job.task?.cancel() }
        cancelRequest()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshWallpaperState()
        if downloadsWindow?.isVisible == true { downloadRevision += 1 }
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
        refreshWallpaperState()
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
            let view = DownloadsView(center: downloads, app: self) { [weak self] id in self?.pauseDownload(id) }
            downloadsWindow = auxiliaryWindow("下载", width: 585, height: 405, content: view, resizable: true)
        }
        downloadRevision += 1
        if activate {
            NSApp.activate()
            downloadsWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func pauseDownload(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs[index]
        if applyingItem?.id == job.item.id { cancelRequest() }
        if let task = job.task {
            downloads.pausing(id)
            task.cancel()
        } else {
            jobs.remove(at: index)
            downloads.finish(id, as: .paused)
        }
    }

    func resumeDownload(_ id: UUID) {
        guard let entry = downloads.entries.first(where: { $0.id == id && $0.status.canResume }),
              transferStatus(for: entry.item) == nil else { return }
        if let file = existingDownload(of: entry.item) {
            downloads.requeue(id)
            markDownloaded(file)
            downloads.finish(id, as: .completed)
            downloadRevision += 1
            return
        }
        downloads.requeue(id)
        jobs.append(DownloadJob(id: id, item: entry.item, directory: entry.directory))
        startQueuedDownloads()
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
        cancelRequest()
        applyingItem = item
        if case let .local(wallpaper) = item {
            applyFile(wallpaper)
        } else if let cached = existingDownload(of: item) {
            applyFile(cached)
        } else {
            download(item)
        }
    }

    func download(_ item: LibraryItem) {
        guard item.category != .local, transferStatus(for: item) == nil,
              existingDownload(of: item) == nil else { return }
        if let previous = downloads.entries.first(where: { $0.item.id == item.id && $0.status.canResume }) {
            resumeDownload(previous.id)
            return
        }
        jobs.append(DownloadJob(id: downloads.begin(item, directory: downloadDirectory), item: item, directory: downloadDirectory))
        startQueuedDownloads()
    }

    private func startQueuedDownloads() {
        let available = 3 - jobs.filter { $0.task != nil }.count
        for index in jobs.indices.filter({ jobs[$0].task == nil }).prefix(max(0, available)) {
            let job = jobs[index]
            downloads.start(job.id)
            jobs[index].task = Task {
                let progress: @Sendable (TransferProgress) -> Void = { [downloads] event in
                    Task { @MainActor in downloads.update(job.id, event) }
                }
                do {
                    let file: Wallpaper
                    switch job.item {
                    case let .online(video):
                        file = try await video.localWallpaper(cache: job.directory, session: downloadSession, progress: progress)
                    case let .anime(video):
                        file = try await video.localWallpaper(cache: job.directory, session: downloadSession, progress: progress)
                    case .local: throw WallpaperError.sourceUnavailable
                    }
                    markDownloaded(file)
                    downloads.finish(job.id, as: .completed)
                    downloadRevision += 1
                    if applyingItem?.id == job.item.id { applyFile(file) }
                } catch {
                    if Task.isCancelled {
                        downloads.finish(job.id, as: .paused)
                        jobs.removeAll { $0.id == job.id }
                        startQueuedDownloads()
                        return
                    }
                    downloads.finish(job.id, as: .failed(error.localizedDescription))
                    if applyingItem?.id == job.item.id {
                        cancelRequest()
                        playbackError = "无法应用「\(job.item.title)」\n\(error.localizedDescription)"
                    } else if previewSelection?.id == job.item.id {
                        playbackError = "「\(job.item.title)」下载失败"
                    }
                }
                jobs.removeAll { $0.id == job.id }
                startQueuedDownloads()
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

    func isDownloaded(_ item: LibraryItem) -> Bool {
        if case let .local(file) = item {
            let url = file.url
            return downloaded.paths[url.standardizedFileURL.path] != nil ||
                downloaded.paths[url.resolvingSymlinksInPath().standardizedFileURL.path] != nil
        }
        return downloadRoots.contains { directory in
            guard let file = item.cachedOriginal(in: directory) else { return false }
            return downloaded.paths[file.url.standardizedFileURL.path] != nil
        }
    }

    private func markDownloaded(_ wallpaper: Wallpaper) {
        let file = wallpaper.url
        let resolved = file.resolvingSymlinksInPath().standardizedFileURL.path
        downloaded.paths[file.standardizedFileURL.path] = resolved
        downloaded.paths[resolved] = resolved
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

    func refreshDownloadedVideos() async {
        let revision = downloadRevision
        guard scannedDownloadRevision != revision else { return }
        let task: Task<[DownloadedWallpaper], Never>
        if let downloadScan, downloadScan.revision == revision {
            task = downloadScan.task
        } else {
            downloadScan?.task.cancel()
            let roots = downloadRoots
            task = Task.detached(priority: .utility) {
                var result = DownloadedWallpaper.scan(roots: roots)
                guard !Task.isCancelled else { return [] }
                let titles = await AnimeSearchCache.shared.titles(for: Set(result.compactMap(\.animeID)))
                for index in result.indices {
                    if let id = result[index].animeID, let title = titles[id] { result[index].title = title }
                }
                return result
            }
            downloadScan = (revision, task)
        }
        let files = await task.value
        guard !task.isCancelled, revision == downloadRevision, scannedDownloadRevision != revision else { return }
        scannedDownloadRevision = revision
        downloadScan = nil
        let imported = Set(imports.map { $0.url.resolvingSymlinksInPath().standardizedFileURL.path })
        let entries = files.filter { !imported.contains($0.resolvedPath) }
        var paths: [String: String] = [:]
        for file in files {
            paths[file.file.path] = file.resolvedPath
            paths[file.resolvedPath] = file.resolvedPath
        }
        downloaded = DownloadSnapshot(paths: paths, entries: entries,
                                      videos: entries.filter(\.isVideo).map { Wallpaper(title: $0.title, url: $0.file) })
        // Older local favorites only stored a path. Recover catalog titles after the scan.
        let knownFiles = Dictionary(downloadedVideos.map { ($0.url.standardizedFileURL, $0) },
                                    uniquingKeysWith: { first, _ in first })
        let resolved = favorites.map { item -> LibraryItem in
            guard case let .local(file) = item, let known = knownFiles[file.url.standardizedFileURL] else { return item }
            return .local(known)
        }
        if resolved != favorites {
            favorites = resolved
            saveFavorites()
        }
    }

    private func refreshWallpaperState() {
        if wallpaperStateObservation == nil {
            wallpaperStateObservation = agent.store.observeChanges { [weak self] events in
                guard let self else { return }
                if !events.intersection([.delete, .rename, .revoke]).isEmpty {
                    self.wallpaperStateObservation?.cancel()
                    self.wallpaperStateObservation = nil
                }
                self.refreshWallpaperState()
            }
        }
        let persisted = agent.store.current()
        let active = agent.ownedSession(persisted).flatMap {
            FileManager.default.fileExists(atPath: $0.file.path) ? $0 : nil
        }
        let wallpaper = active.map { Wallpaper(title: $0.title, url: $0.file) }
        if currentWallpaper != wallpaper { currentWallpaper = wallpaper }
        let paused = active?.paused ?? false
        if isPaused != paused { isPaused = paused }
        persistedWallpaperFile = persisted?.file
        refreshWallpaperUse()
    }

    private func refreshWallpaperUse() {
        let use = WallpaperUseSnapshot(files: [persistedWallpaperFile, currentWallpaper?.url, pendingLocalFile])
        if wallpaperUse != use { wallpaperUse = use }
    }

    func isListedWallpaperInUse(_ file: URL) -> Bool {
        if let path = downloaded.paths[file.standardizedFileURL.path] {
            return wallpaperUse.contains(resolvedPath: path)
        }
        return wallpaperUse.contains(file)
    }

    func isImported(_ file: URL) -> Bool {
        imports.contains { $0.url.standardizedFileURL == file.standardizedFileURL }
    }

    private func forgetImport(_ file: URL) {
        imports.removeAll { $0.url.standardizedFileURL == file.standardizedFileURL }
        defaults.set(imports.map { $0.url.path }, forKey: "importedVideoPaths")
    }

    private func closeLocalDetail(for file: URL) {
        if case let .local(item) = previewSelection, item.url.standardizedFileURL == file.standardizedFileURL {
            previewSelection = nil
        }
    }

    func removeImport(_ file: URL) {
        guard isImported(file) else { return }
        forgetImport(file)
        closeLocalDetail(for: file)
        downloadRevision += 1
    }

    func trashMaterial(at file: URL) throws {
        let resolvedPath = file.resolvingSymlinksInPath().standardizedFileURL.path
        let live = WallpaperUseSnapshot(files: [agent.store.current()?.file, currentWallpaper?.url, pendingLocalFile])
        guard !live.contains(resolvedPath: resolvedPath) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "素材正在使用，请先切换壁纸或恢复系统壁纸。"])
        }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        if isImported(file) { forgetImport(file) }
        var remaining = downloaded
        let removedFiles = Set(remaining.entries.lazy.filter { $0.resolvedPath == resolvedPath }.map(\.file))
        remaining.paths = remaining.paths.filter { $0.value != resolvedPath }
        remaining.entries.removeAll { $0.resolvedPath == resolvedPath }
        remaining.videos.removeAll { removedFiles.contains($0.url) }
        downloaded = remaining
        closeLocalDetail(for: file)
        let removed = LibraryItem.local(Wallpaper(title: file.lastPathComponent, url: file))
        if isFavorite(removed) { toggleFavorite(removed) }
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

    private func applyFile(_ wallpaper: Wallpaper) {
        pendingLocalFile = wallpaper.url
        request = Task {
            do {
                let asset = try await wallpaper.playableAsset()
                let size = try await asset.displayVideoSize()
                try Task.checkCancellation()
                try agent.apply(file: wallpaper.url, title: wallpaper.title, size: size, framing: framing)
                refreshWallpaperState()
                syncScreenSaver()
            } catch {
                guard !Task.isCancelled else { return }
                refreshWallpaperState()
                playbackError = "无法应用「\(wallpaper.title)」\n\(error.localizedDescription)"
            }
            clearApplyRequest()
        }
    }

    @objc func cancelRequest() {
        request?.cancel()
        clearApplyRequest()
    }

    private func clearApplyRequest() {
        pendingLocalFile = nil
        request = nil
        applyingItem = nil
    }

    func configureScreenSaver() async throws {
        try await ScreenSaverIntegration.shared.install()
        try await ScreenSaverIntegration.shared.sync(from: agent.store)
        let pane: String
        if #available(macOS 26, *) { pane = "com.apple.Wallpaper-Settings.extension" }
        else { pane = "com.apple.ScreenSaver-Settings.extension" }
        guard NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(pane)")!) else {
            throw CocoaError(.featureUnsupported)
        }
    }

    private func syncScreenSaver(updateModule: Bool = false) {
        Task {
            do {
                if updateModule { try await ScreenSaverIntegration.shared.install() }
                try await ScreenSaverIntegration.shared.sync(from: agent.store)
            } catch {
                playbackError = "无法同步屏幕保护程序。\n\(error.localizedDescription)"
            }
        }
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
        updateAgent(paused: !isPaused)
    }

    private func updateAgent(framing: WallpaperFraming? = nil, paused: Bool? = nil) {
        do {
            let saved = try agent.update(framing: framing, paused: paused)
            if isPaused != saved.paused { isPaused = saved.paused }
            syncScreenSaver()
        } catch {
            refreshWallpaperState()
            playbackError = "无法更新动态壁纸。\n\(error.localizedDescription)"
        }
    }

    @objc func restoreSystemWallpaper() {
        cancelRequest()
        do {
            try agent.stop()
            refreshWallpaperState()
            syncScreenSaver()
            playbackError = nil
        } catch {
            refreshWallpaperState()
            playbackError = "无法恢复系统壁纸。\n\(error.localizedDescription)"
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

struct WallpaperUseSnapshot: Equatable {
    private let paths: Set<String>

    init(files: [URL?]) {
        paths = Set(files.compactMap { $0?.resolvingSymlinksInPath().standardizedFileURL.path })
    }

    func contains(resolvedPath: String) -> Bool { paths.contains(resolvedPath) }

    func contains(_ file: URL) -> Bool {
        guard !paths.isEmpty else { return false }
        return paths.contains(file.standardizedFileURL.path) ||
            paths.contains(file.resolvingSymlinksInPath().standardizedFileURL.path)
    }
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
