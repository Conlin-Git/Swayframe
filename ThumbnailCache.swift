import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ThumbnailSource: Equatable, Sendable {
    case image(URL, fallback: URL? = nil)
    case video(URL)

    func cacheKey() -> String {
        let identity: String
        switch self {
        case let .image(primary, fallback):
            identity = "image:\(primary.absoluteString):\(fallback?.absoluteString ?? "")"
        case let .video(url):
            let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = attributes?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            identity = "video:\(url.standardizedFileURL.absoluteString):\(modified):\(attributes?.fileSize ?? 0)"
        }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

final class Thumbnail: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

actor ThumbnailCache {
    static let shared = ThumbnailCache(folder: URL.cachesDirectory
        .appendingPathComponent("local.codex.desktopwallpaper/Thumbnails-v1", isDirectory: true))

    private static let byteLimit = 96 * 1024 * 1024
    private static let maxPixelSize = 640
    private let folder: URL
    private let session: URLSession
    private let memory = NSCache<NSString, Thumbnail>()
    private var pending: [String: Task<(Thumbnail, Data?)?, Never>] = [:]
    private var generation = 0
    private var storesSinceCleanup = 31

    init(folder: URL, session: URLSession? = nil) {
        self.folder = folder
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpMaximumConnectionsPerHost = 4
            configuration.timeoutIntervalForRequest = 16
            self.session = URLSession(configuration: configuration)
        }
        memory.totalCostLimit = 32 * 1024 * 1024
    }

    func thumbnail(for source: ThumbnailSource, deferMiss: Bool) async -> Thumbnail? {
        guard !Task.isCancelled else { return nil }
        let key = source.cacheKey()
        if let cached = memory.object(forKey: key as NSString) { return cached }
        let activeGeneration = generation
        // Let transient grid cells leave the viewport before starting file or network work.
        if deferMiss && pending[key] == nil {
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return nil }
            guard !Task.isCancelled, activeGeneration == generation else { return nil }
            if let cached = memory.object(forKey: key as NSString) { return cached }
        }
        if let task = pending[key] {
            let result = await task.value
            return generation == activeGeneration ? result?.0 : nil
        }

        let destination = folder.appendingPathComponent(key).appendingPathExtension("jpg")
        let session = self.session
        let task = Task.detached(priority: .utility) { () -> (Thumbnail, Data?)? in
            let files = FileManager.default
            if let data = try? Data(contentsOf: destination), let cached = Self.decode(data) {
                let modified = (try? destination.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, Date().timeIntervalSince(modified) > 86_400 {
                    try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                }
                return (Thumbnail(cached), nil)
            }

            guard let image = await Self.makeThumbnail(from: source, session: session) else { return nil }
            return (Thumbnail(image), Self.jpeg(image))
        }
        pending[key] = task
        let result = await task.value
        guard generation == activeGeneration else { return nil }
        pending[key] = nil
        if let (thumbnail, jpeg) = result {
            if let jpeg {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? jpeg.write(to: destination, options: .atomic)
                storesSinceCleanup += 1
                if storesSinceCleanup >= 32 {
                    storesSinceCleanup = 0
                    pruneDisk()
                }
            }
            memory.setObject(thumbnail, forKey: key as NSString, cost: thumbnail.image.bytesPerRow * thumbnail.image.height)
        }
        return result?.0
    }

    func clear() throws {
        generation += 1
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        memory.removeAllObjects()
        storesSinceCleanup = 31
        for entry in try cachedFiles() { try FileManager.default.removeItem(at: entry.url) }
    }

    func diskUsage() throws -> Int64 {
        try cachedFiles().reduce(0) { $0 + $1.bytes }
    }

    private func cachedFiles() throws -> [(url: URL, bytes: Int64)] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path),
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return [] }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return try files.filter { $0.pathExtension == "jpg" }.compactMap { file in
            let name = file.deletingPathExtension().lastPathComponent
            guard name.utf8.count == 64, name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return (file, Int64(values.fileSize ?? 0))
        }
    }

    private func pruneDisk() {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                          options: [.skipsHiddenFiles]) else { return }
        let entries = files.filter { $0.pathExtension == "jpg" }.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (file, size, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        for (file, size, _) in entries.sorted(by: { $0.2 < $1.2 }) where total > Self.byteLimit {
            if (try? manager.removeItem(at: file)) != nil { total -= size }
        }
    }

    private static func makeThumbnail(from source: ThumbnailSource, session: URLSession) async -> CGImage? {
        switch source {
        case let .image(primary, fallback):
            for url in [primary, fallback].compactMap({ $0 }) {
                guard let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      data.count <= 8 * 1024 * 1024, let image = decode(data) else { continue }
                return image
            }
            return nil
        case let .video(url):
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            return try? await generator.image(at: .zero).image
        }
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceShouldCacheImmediately: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxPixelSize] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

struct CachedArtwork: View {
    let source: ThumbnailSource?
    var contentMode: ContentMode = .fill
    var inScrollingGrid = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: Thumbnail?
    @State private var failedSource: ThumbnailSource?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                panelBackground.overlay(Color.primary.opacity(0.055))
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 1)
                        .resizable().aspectRatio(contentMode: contentMode)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else if inScrollingGrid {
                    LibraryBrandMark()
                        .frame(width: 25, height: 25)
                        .phaseAnimator(source != failedSource && !reduceMotion ? [false, true] : [false]) { mark, dimmed in
                            mark.opacity(dimmed ? 0.45 : 0.8)
                        } animation: { _ in .easeInOut(duration: 0.9) }
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: source) {
            thumbnail = nil
            failedSource = nil
            guard let source else { return }
            let cached = await ThumbnailCache.shared.thumbnail(for: source, deferMiss: inScrollingGrid)
            if !Task.isCancelled {
                if cached == nil { failedSource = source }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { thumbnail = cached }
            }
        }
        .accessibilityHidden(true)
    }
}
