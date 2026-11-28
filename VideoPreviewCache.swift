import Foundation

actor VideoPreviewCache {
    private static let appCache = URL.cachesDirectory
        .appendingPathComponent("local.codex.desktopwallpaper", isDirectory: true)
    static let legacyRoot = appCache.appendingPathComponent("ESA-Hubble", isDirectory: true)
    static let shared = VideoPreviewCache(root: appCache.appendingPathComponent("VideoPreviews-v1", isDirectory: true),
                                          legacyRoot: legacyRoot)

    private let root: URL
    private let legacyRoot: URL
    private let session: URLSession
    private var generation = 0

    init(root: URL, legacyRoot: URL, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.root = root
        self.legacyRoot = legacyRoot
        self.session = session
    }

    func file(for item: LibraryItem) async throws -> URL {
        if case let .local(wallpaper) = item { return wallpaper.url }

        let manager = FileManager.default
        for location in [root, legacyRoot] {
            for path in candidates(for: item, in: location) {
                if let values = try? path.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   values.isRegularFile == true, (values.fileSize ?? 0) > 0 { return path }
            }
        }

        let activeGeneration = generation
        let staging = manager.temporaryDirectory.appendingPathComponent("swayframe-preview-\(UUID())", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        let preview: URL
        switch item {
        case let .local(wallpaper):
            return wallpaper.url
        case let .online(video):
            preview = try await video.localWallpaper(cache: staging, session: session, preview: true).url
        case let .anime(video):
            if video.source == .moeWalls,
               let webm = try await ExternalAnimeCatalog.cachedWebM(for: video, in: staging, session: session) {
                preview = webm
            } else {
                preview = try await video.localWallpaper(cache: staging, session: session, preview: true).url
            }
        }
        try Task.checkCancellation()
        guard activeGeneration == generation,
              let destination = candidates(for: item, in: root).first(where: { $0.pathExtension == preview.pathExtension }) else {
            throw CancellationError()
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try manager.moveItem(at: preview, to: destination) }
        catch CocoaError.fileWriteFileExists {}
        return destination
    }

    func clear(protecting paths: Set<String>) throws {
        generation += 1
        for entry in try cachedFiles(protecting: paths) { try FileManager.default.removeItem(at: entry.url) }
    }

    func diskUsage(protecting paths: Set<String>) throws -> Int64 {
        try cachedFiles(protecting: paths).reduce(0) { $0 + $1.bytes }
    }

    private func cachedFiles(protecting paths: Set<String>) throws -> [(url: URL, bytes: Int64)] {
        let manager = FileManager.default
        let parentFolders = ["anime", AnimeSource.moeWalls.rawValue, AnimeSource.myLiveWallpapers.rawValue]
        let onlineNames = Set(OnlineVideo.collection.map { $0.cachedWallpaper(in: root, preview: true).url.lastPathComponent })
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var entries: [(url: URL, bytes: Int64)] = []
        for location in [root, legacyRoot] {
            for folder in [location] + parentFolders.map({ location.appendingPathComponent($0, isDirectory: true) }) {
                guard manager.fileExists(atPath: folder.path) else { continue }
                let attributes = try folder.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard attributes.isSymbolicLink != true else { continue }
                let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                for file in files {
                    let name = file.deletingPathExtension().lastPathComponent
                    let animePreview = name.hasPrefix("preview-") && Int(name.dropFirst(8)).map { $0 > 0 } == true &&
                        ["mp4", "webm"].contains(file.pathExtension.lowercased())
                    guard folder == location ? onlineNames.contains(file.lastPathComponent) : animePreview,
                          !paths.contains(file.standardizedFileURL.path) else { continue }
                    let values = try file.resourceValues(forKeys: keys)
                    if values.isRegularFile == true, values.isSymbolicLink != true {
                        entries.append((file, Int64(values.fileSize ?? 0)))
                    }
                }
            }
        }
        return entries
    }

    private func candidates(for item: LibraryItem, in location: URL) -> [URL] {
        switch item {
        case .local: return []
        case let .online(video): return [video.cachedWallpaper(in: location, preview: true).url]
        case let .anime(video):
            let mp4 = video.cachedWallpaper(in: location, preview: true).url
            return video.source == .moeWalls ? [mp4.deletingPathExtension().appendingPathExtension("webm"), mp4] : [mp4]
        }
    }
}
