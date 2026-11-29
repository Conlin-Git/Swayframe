import Darwin
import Foundation

// A copy in a per-user directory lets the system's separate saver host read imported
// videos even when their originals live in Downloads or on a removable volume.
struct ScreenSaverMedia: Codable, Equatable {
    let filename: String
    let size: CGSize
    let framing: WallpaperFraming
    let source: URL
    let modified: Date
    let bytes: Int

    static var directory: URL {
        URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
            .appendingPathComponent("Swayframe-ScreenSaver-\(getuid())", isDirectory: true)
    }

    static func read(in directory: URL) -> Self? {
        let state = directory.appendingPathComponent("current.json")
        guard let data = try? Data(contentsOf: state), let media = try? JSONDecoder().decode(Self.self, from: data),
              media.filename == (media.filename as NSString).lastPathComponent, media.filename.hasPrefix("video-"),
              media.size.width > 0, media.size.height > 0 else { return nil }
        return media
    }
}
