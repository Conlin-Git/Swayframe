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
    enum AgentLock {
        case acquired(Int32)
        case heldByAnotherProcess
    }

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

    func acquireAgentLock() throws -> AgentLock {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw lockError(errno) }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return .acquired(descriptor) }
        let error = errno
        close(descriptor)
        if error == EWOULDBLOCK { return .heldByAnotherProcess }
        throw lockError(error)
    }

    private func lockError(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: lockURL.path])
    }

    func acceptsInheritedAgentLock(_ descriptor: Int32) -> Bool {
        var inherited = stat()
        var onDisk = stat()
        return fstat(descriptor, &inherited) == 0 && stat(lockURL.path, &onDisk) == 0
            && inherited.st_dev == onDisk.st_dev && inherited.st_ino == onDisk.st_ino
            && flock(descriptor, LOCK_EX | LOCK_NB) == 0
    }

    @MainActor
    func observeChanges(_ changed: @escaping @MainActor (DispatchSource.FileSystemEvent) -> Void) -> DispatchSourceFileSystemObject? {
        // Atomic writes replace the file, so watch its parent directory.
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke], queue: .main
        )
        source.setEventHandler { [weak source] in
            guard let events = source?.data else { return }
            MainActor.assumeIsolated { changed(events) }
        }
        source.setCancelHandler { close(descriptor) }
        source.activate()
        return source
    }
}

private enum WallpaperSessionError: LocalizedError {
    case missingSession, rollbackFailed(original: Error, rollback: Error)

    var errorDescription: String? {
        switch self {
        case .missingSession: "当前壁纸会话已结束。"
        case let .rollbackFailed(original, rollback):
            "\(original.localizedDescription)\n无法恢复上一次壁纸会话：\(rollback.localizedDescription)"
        }
    }
}

@MainActor
final class WallpaperAgentController {
    let store: WallpaperSessionStore
    let application: URL
    var helper: URL { application.appendingPathComponent("Contents/Helpers/SwayframeWallpaperAgent") }

    init(store: WallpaperSessionStore = .standard, application: URL = Bundle.main.bundleURL) {
        self.store = store
        self.application = application.standardizedFileURL
    }

    var current: WallpaperSession? {
        ownedSession(store.current())
    }

    func ownedSession(_ session: WallpaperSession?) -> WallpaperSession? {
        guard session?.application.path == application.path else { return nil }
        return session
    }

    func apply(file: URL, title: String, size: CGSize, framing: WallpaperFraming) throws {
        let previous = store.current()
        let session = WallpaperSession(application: application, file: file.standardizedFileURL,
                                       title: title, size: size, framing: framing, paused: false)
        try saveAndStart(session, replacing: previous)
    }

    func update(framing: WallpaperFraming? = nil, paused: Bool? = nil) throws -> WallpaperSession {
        guard let previous = current else { throw WallpaperSessionError.missingSession }
        var session = previous
        if let framing { session.framing = framing }
        if let paused { session.paused = paused }
        try saveAndStart(session, replacing: previous)
        return session
    }

    private func saveAndStart(_ session: WallpaperSession, replacing previous: WallpaperSession?) throws {
        try store.save(session)
        do {
            try startIfNeeded()
        } catch let original {
            guard store.current() == session else { throw original }
            do {
                if let previous { try store.save(previous) }
                else { try store.clear() }
            } catch {
                throw WallpaperSessionError.rollbackFailed(original: original, rollback: error)
            }
            throw original
        }
    }

    func ensureRunning() throws {
        guard current != nil else { return }
        try startIfNeeded()
    }

    private func startIfNeeded() throws {
        guard case let .acquired(descriptor) = try store.acquireAgentLock() else { return }
        // The helper inherits the held lock as stdin, closing the gap between the probe and launch.
        let lease = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? lease.close() }
        let task = Process()
        task.executableURL = helper
        task.arguments = [store.directory.path, "--inherited-lock"]
        task.standardInput = lease
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
    }

    func stop() throws {
        guard current != nil else { return }
        try store.clear()
    }
}
