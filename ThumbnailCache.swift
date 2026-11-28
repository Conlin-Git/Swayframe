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
    private var pending: [String: Task<Thumbnail?, Never>] = [:]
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

    func thumbnail(for source: ThumbnailSource) async -> Thumbnail? {
        let key = source.cacheKey()
        if let cached = memory.object(forKey: key as NSString) { return cached }
        if let task = pending[key] { return await task.value }

        let destination = folder.appendingPathComponent(key).appendingPathExtension("jpg")
        let session = self.session
        let task = Task.detached(priority: .utility) { () -> Thumbnail? in
            let files = FileManager.default
            if let data = try? Data(contentsOf: destination), let cached = Self.decode(data) {
                let modified = (try? destination.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, Date().timeIntervalSince(modified) > 86_400 {
                    try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                }
                return Thumbnail(cached)
            }

            guard let image = await Self.makeThumbnail(from: source, session: session) else { return nil }
            if let data = Self.jpeg(image) {
                try? files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: destination, options: .atomic)
            }
            return Thumbnail(image)
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        if let result {
            memory.setObject(result, forKey: key as NSString, cost: result.image.bytesPerRow * result.image.height)
            storesSinceCleanup += 1
            if storesSinceCleanup >= 32 {
                storesSinceCleanup = 0
                pruneDisk()
            }
        }
        return result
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
    @State private var thumbnail: Thumbnail?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0.12, green: 0.14, blue: 0.20)
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 1)
                        .resizable().aspectRatio(contentMode: contentMode)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: source) {
            thumbnail = nil
            guard let source else { return }
            let cached = await ThumbnailCache.shared.thumbnail(for: source)
            if !Task.isCancelled { thumbnail = cached }
        }
        .accessibilityHidden(true)
    }
}
