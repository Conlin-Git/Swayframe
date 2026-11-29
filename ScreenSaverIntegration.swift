import AppKit

actor ScreenSaverIntegration {
    static let shared = ScreenSaverIntegration()
    nonisolated static let installedModule = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Screen Savers/Swayframe.saver", isDirectory: true)

    func install() throws {
        let files = FileManager.default
        let target = Self.installedModule
        guard let source = Bundle.main.builtInPlugInsURL?.appendingPathComponent("Swayframe.saver"),
              let bundle = Bundle(url: source), let identifier = bundle.bundleIdentifier else {
            throw CocoaError(.fileNoSuchFile)
        }
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: target.path) {
            guard Bundle(url: target)?.bundleIdentifier == identifier else { throw CocoaError(.fileWriteFileExists) }
            if files.contentsEqual(atPath: source.path, andPath: target.path) { return }
            let stage = target.deletingLastPathComponent().appendingPathComponent(".Swayframe-\(UUID().uuidString)")
            defer { try? files.removeItem(at: stage) }
            try files.copyItem(at: source, to: stage)
            _ = try files.replaceItemAt(target, withItemAt: stage)
        } else {
            try files.copyItem(at: source, to: target)
        }
    }

    func sync(from store: WallpaperSessionStore) throws {
        guard FileManager.default.fileExists(atPath: Self.installedModule.path) else { return }
        try publish(store.current(), in: ScreenSaverMedia.directory)
    }

    func publish(_ session: WallpaperSession?, in directory: URL) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: directory.path) {
            guard session != nil else { return }
            try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let attrs = try files.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { throw CocoaError(.fileWriteNoPermission) }

        let manifest = directory.appendingPathComponent("current.json")
        let previous = ScreenSaverMedia.read(in: directory)
        guard let session, files.fileExists(atPath: session.file.path) else {
            if files.fileExists(atPath: manifest.path) { try files.removeItem(at: manifest) }
            if let previous { try? files.removeItem(at: directory.appendingPathComponent(previous.filename)) }
            return
        }
        let props = try session.file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let bytes = props.fileSize, let modified = props.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
        let filename: String
        if let previous, previous.source == session.file, previous.bytes == bytes, previous.modified == modified,
           files.fileExists(atPath: directory.appendingPathComponent(previous.filename).path) {
            filename = previous.filename
        } else {
            filename = "video-\(UUID().uuidString).\(session.file.pathExtension)"
        }
        let media = ScreenSaverMedia(filename: filename, size: session.size, framing: session.framing,
                                     source: session.file, modified: modified, bytes: bytes)
        let destination = directory.appendingPathComponent(filename)
        let needsCopy = !files.fileExists(atPath: destination.path)
        guard media != previous || needsCopy else { return }
        do {
            if needsCopy { try files.copyItem(at: session.file, to: destination) }
            try JSONEncoder().encode(media).write(to: manifest, options: .atomic)
        } catch {
            if needsCopy { try? files.removeItem(at: destination) }
            throw error
        }
        if let previous, previous.filename != filename { try? files.removeItem(at: directory.appendingPathComponent(previous.filename)) }
    }
}
