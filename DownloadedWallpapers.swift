import AppKit
import SwiftUI

struct DownloadedWallpaper: Identifiable, Sendable {
    let file: URL
    var title: String
    let source: String
    let size: Int64
    let modified: Date
    let animeID: Int?

    var id: String { file.path }
    var isVideo: Bool { file.pathExtension.lowercased() != "zip" }

    static func scan(roots: [URL], excluding imports: Set<String>) -> [Self] {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var found: [String: Self] = [:]
        var visited = Set<String>()

        func add(_ file: URL, title: String, source: String, animeID: Int? = nil) {
            let file = file.standardizedFileURL
            guard found[file.path] == nil, !imports.contains(file.path), !file.lastPathComponent.hasPrefix("preview-"),
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink != true, let bytes = values.fileSize, bytes > 0 else { return }
            found[file.path] = Self(file: file, title: title, source: source, size: Int64(bytes),
                                    modified: values.contentModificationDate ?? .distantPast, animeID: animeID)
        }

        func files(in folder: URL) -> [URL] {
            guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return [] }
            return (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                       options: .skipsHiddenFiles)) ?? []
        }

        for root in roots.map(\.standardizedFileURL) where visited.insert(root.path).inserted {
            for video in OnlineVideo.collection {
                add(root.appendingPathComponent(video.filename), title: video.title, source: video.provider.rawValue)
            }
            for folder in ["anime", AnimeVideo.originalQualityFolder] {
                for file in files(in: root.appendingPathComponent(folder, isDirectory: true)) {
                    let name = file.deletingPathExtension().lastPathComponent
                    guard file.pathExtension.lowercased() == "mp4", let id = Int(name), id > 0, String(id) == name else { continue }
                    add(file, title: "在线素材 #\(id)", source: AnimeSource.catalog.rawValue, animeID: id)
                }
            }
            for source in [AnimeSource.moeWalls, .myLiveWallpapers] {
                for file in files(in: root.appendingPathComponent(source.rawValue, isDirectory: true))
                    where ["mp4", "m4v", "mov", "zip"].contains(file.pathExtension.lowercased()) {
                    let name = file.deletingPathExtension().lastPathComponent
                    let id = Int(name).flatMap { (source.idOffset..<(source.idOffset + 100_000_000)).contains($0) ? $0 : nil }
                    add(file, title: name, source: source.rawValue, animeID: id)
                }
            }
        }
        return found.values.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
    }
}

struct DownloadedWallpapersView: View {
    @ObservedObject var app: WallpaperApp
    @State private var entries: [DownloadedWallpaper] = []
    @State private var selectedForTrash: DownloadedWallpaper?
    @State private var isScanning = true
    @State private var search = ""
    @State private var error: String?

    private var visibleEntries: [DownloadedWallpaper] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? entries : entries.filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(entries.count) 个文件").font(.callout).foregroundStyle(.secondary)
                Spacer()
                TextField("查找已下载", text: $search).textFieldStyle(.roundedBorder).frame(width: 165)
            }
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 10)
            if isScanning && entries.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleEntries.isEmpty {
                ContentUnavailableView(entries.isEmpty ? "暂无已下载的壁纸" : "没有匹配的文件",
                                       systemImage: entries.isEmpty ? "tray" : "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SlimScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleEntries) { item in
                            row(item)
                            Rectangle().fill(panelSeparator).frame(height: 1).padding(.horizontal, 18)
                        }
                    }
                }
            }
        }
        .task(id: app.downloadRevision) {
            isScanning = true
            let found = await app.downloadedWallpapers()
            guard !Task.isCancelled else { return }
            entries = found
            isScanning = false
        }
        .alert("将壁纸移到废纸篓？", isPresented: Binding(
            get: { selectedForTrash != nil }, set: { if !$0 { selectedForTrash = nil } }
        ), presenting: selectedForTrash) { item in
            Button("移到废纸篓", role: .destructive) { trash(item) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("\(item.title)\n\(item.file.path)")
        }
        .alert("无法移到废纸篓", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func row(_ item: DownloadedWallpaper) -> some View {
        let inUse = app.isWallpaperInUse(item.file)
        return HStack(spacing: 10) {
            if item.isVideo {
                CachedArtwork(source: .video(item.file))
                    .frame(width: 66, height: 40)
                    .clipShape(.rect(cornerRadius: 5))
            } else {
                Image(systemName: "archivebox")
                    .frame(width: 66, height: 40).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.callout.weight(.medium)).lineLimit(2)
                Text("\(item.source) · \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
                if inUse { Text("桌面正在使用").font(.caption).foregroundStyle(panelAccent) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).help(item.file.path)
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.file]) } label: {
                Image(systemName: "folder").frame(width: 24, height: 26)
            }
            .actionPointer()
            .help("在 Finder 中显示").accessibilityLabel("在 Finder 中显示")
            Button(role: .destructive) { selectedForTrash = item } label: { Image(systemName: "trash").frame(width: 24, height: 26) }
                .actionPointer()
                .disabled(inUse)
                .help(inUse ? "请先恢复系统壁纸或切换到其他素材" : "移到废纸篓")
                .accessibilityLabel("移到废纸篓")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    private func trash(_ item: DownloadedWallpaper) {
        do {
            try app.trashMaterial(at: item.file)
            entries.removeAll { $0.id == item.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
