import Darwin
import Foundation

struct WallpaperSession: Codable, Equatable, Sendable {
    let application: URL
    let file: URL
    let title: String
    let size: CGSize
    var framing: WallpaperFraming
    var paused: Bool
}

struct WallpaperSessionStore: Sendable {
    let directory: URL

    static let standard = Self(directory: URL.applicationSupportDirectory
        .appendingPathComponent("local.codex.desktopwallpaper", isDirectory: true))

    private var stateURL: URL { directory.appendingPathComponent("ActiveWallpaper.json") }
    private var lockURL: URL { directory.appendingPathComponent("WallpaperAgent.lock") }

    func current() -> WallpaperSession? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(WallpaperSession.self, from: data)
    }

    func save(_ session: WallpaperSession) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(session).write(to: stateURL, options: .atomic)
    }

    func clear() throws {
        do {
            try FileManager.default.removeItem(at: stateURL)
        } catch CocoaError.fileNoSuchFile {}
    }

    func acquireAgentLock() -> Int32? {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    var hasRunningAgent: Bool {
        guard let lease = acquireAgentLock() else { return true }
        close(lease)
        return false
    }
}

@MainActor
final class WallpaperAgentController {
    let store: WallpaperSessionStore
    let application: URL
    var helper: URL { application.appendingPathComponent("Contents/Helpers/SwayframeWallpaperAgent") }
    private var process: Process?

    init(store: WallpaperSessionStore = .standard, application: URL = Bundle.main.bundleURL) {
        self.store = store
        self.application = application.standardizedFileURL
    }

    var current: WallpaperSession? {
        guard let session = store.current(), session.application.path == application.path else { return nil }
        return session
    }

    func apply(file: URL, title: String, size: CGSize, framing: WallpaperFraming) throws {
        let previous = store.current()
        let session = WallpaperSession(application: application, file: file.standardizedFileURL,
                                       title: title, size: size, framing: framing, paused: false)
        try store.save(session)
        do {
            try ensureRunning()
        } catch {
            if let previous { try? store.save(previous) }
            else { try? store.clear() }
            throw error
        }
    }

    func update(framing: WallpaperFraming, paused: Bool) throws {
        guard var session = current else { return }
        session.framing = framing
        session.paused = paused
        try store.save(session)
        try ensureRunning()
    }

    func ensureRunning() throws {
        guard current != nil, process?.isRunning != true, !store.hasRunningAgent else { return }
        let task = Process()
        task.executableURL = helper
        task.arguments = [store.directory.path]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        process = task
    }

    func stop() throws {
        guard current != nil else { return }
        try store.clear()
    }
}
