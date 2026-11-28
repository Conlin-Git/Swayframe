import Foundation

enum VideoArchive {
    static func isZIP(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: 4) == Data([0x50, 0x4b, 0x03, 0x04])
    }

    static func extract(from archive: URL, to destination: URL) throws {
        let names = try readArchive(["-Z1", archive.path], limit: 256 * 1024)
        guard let listing = String(data: names, encoding: .utf8) else { throw WallpaperError.downloadFailed }
        let supported = Set(["mp4", "m4v", "mov"])
        let videos = listing.split(whereSeparator: \.isNewline).map(String.init).filter { member in
            !member.hasPrefix("-") && !member.hasPrefix("/") &&
                !member.contains(where: { "*?[]".contains($0) }) &&
                !member.split(separator: "/").contains("..") &&
                supported.contains((member as NSString).pathExtension.lowercased())
        }
        guard let member = videos.count == 1 ? videos.first : videos.first(where: {
            $0.localizedCaseInsensitiveContains("4k") || $0.localizedCaseInsensitiveContains("3840")
        }) else { throw WallpaperError.sourceUnavailable }

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try readArchive(["-p", archive.path, member], limit: 1024 * 1024 * 1024) { chunk in
            try output.write(contentsOf: chunk)
        }
    }

    private static func readArchive(_ arguments: [String], limit: Int) throws -> Data {
        var data = Data()
        try readArchive(arguments, limit: limit) { data.append($0) }
        return data
    }

    private static func readArchive(_ arguments: [String], limit: Int, handle: (Data) throws -> Void) throws {
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        defer { try? reader.close() }
        try process.run()
        do {
            var total = 0
            while let chunk = try reader.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                total += chunk.count
                guard total <= limit else { throw WallpaperError.sourceUnavailable }
                try handle(chunk)
            }
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw WallpaperError.downloadFailed }
    }
}
