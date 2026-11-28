import AppKit
import AVKit
import SwiftUI
import WebKit

enum LibraryItem: Equatable, Identifiable {
    case local(Wallpaper)
    case online(OnlineVideo)
    case anime(AnimeVideo)

    var id: String {
        switch self {
        case let .local(wallpaper): wallpaper.url.absoluteString
        case let .online(video): "\(video.provider.rawValue)-\(video.id)"
        case let .anime(video): "anime-\(video.id)"
        }
    }

    var title: String {
        switch self {
        case let .local(wallpaper): wallpaper.title
        case let .online(video): video.title
        case let .anime(video): video.title
        }
    }

    var subtitle: String {
        switch self {
        case let .local(wallpaper):
            "本地 · \(wallpaper.url.pathExtension.uppercased())"
        case let .online(video): "\(video.provider.rawValue) · 4K"
        case let .anime(video): "\(video.source.rawValue) · 4K"
        }
    }

    var attribution: (title: String, url: URL)? {
        switch self {
        case .local: nil
        case let .online(video): (video.credit, video.sourceURL)
        case let .anime(video): ("\(video.source.rawValue) · 素材来源", video.sourceURL)
        }
    }

    var thumbnailSource: ThumbnailSource? {
        switch self {
        case let .local(wallpaper): .video(wallpaper.url)
        case let .online(video): .image(video.thumbnailURL)
        case let .anime(video): video.thumbnailURL.map { .image($0, fallback: video.fallbackThumbnailURL) }
        }
    }

    var category: LibraryCategory {
        switch self {
        case .local: .local
        case let .online(video): video.category
        case .anime: .anime
        }
    }

    func matches(category: LibraryCategory, query: String) -> Bool {
        guard category == .all || category == self.category else { return false }
        return query.isEmpty || [title, self.category.rawValue, subtitle].contains { $0.localizedStandardContains(query) }
    }

    var knownPixelSize: CGSize? {
        switch self {
        case .local: nil
        case .online, .anime: CGSize(width: 3840, height: 2160)
        }
    }

    func isApplied(_ current: Wallpaper?) -> Bool {
        switch self {
        case let .local(wallpaper): current == wallpaper
        case let .online(video): current?.title == video.title && current?.url.lastPathComponent == video.filename
        case let .anime(video):
            current?.url.lastPathComponent == "\(video.id).mp4" &&
                current?.url.deletingLastPathComponent().lastPathComponent == (video.source == .catalog ? "anime" : video.source.rawValue)
        }
    }

    func cachedOriginal(in cache: URL) -> Wallpaper? {
        switch self {
        case .local: nil
        case let .online(video): video.cachedWallpaper(in: cache)
        case let .anime(video): video.cachedWallpaper(in: cache)
        }
    }

    var downloadHelp: String {
        if case let .online(video) = self { return "下载约 \(video.approximateSize) 到本机" }
        return "下载并核验 3840×2160 原文件"
    }

    func previewAsset(cache: URL, downloaded: Wallpaper?, session: URLSession = .shared) async throws -> AVURLAsset {
        if let downloaded { return try await downloaded.playableAsset() }
        switch self {
        case let .local(wallpaper):
            return try await wallpaper.playableAsset()
        case let .online(video):
            let preview = try await video.localWallpaper(cache: cache, session: session, preview: true)
            return try await preview.playableAsset()
        case let .anime(video):
            let preview = try await video.localWallpaper(cache: cache, session: session, preview: true)
            return try await preview.playableAsset()
        }
    }
}

private let canvas = Color(red: 0.073, green: 0.082, blue: 0.106)
private let sidebarBase = Color(red: 0.092, green: 0.104, blue: 0.136)
private let accent = Color(red: 0.59, green: 0.67, blue: 1)
private let divider = Color.white.opacity(0.085)
private let sidebarWidth: CGFloat = 248

struct LibraryView: View {
    @ObservedObject var app: WallpaperApp
    @State private var importedSize: (id: String, pixels: CGSize)?
    @StateObject private var animeLibrary = AnimeLibrary()
    @State private var animeSelection: AnimeVideo?
    @State private var animeSearch = ""
    @State private var animeSource = AnimeSource.catalog
    @State private var showAnimeFavorites = false
    @State private var showMoreAnimeSeries = false
    @State private var animeScrollID: Int?

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(divider).frame(height: 1)
            HStack(spacing: 0) {
                sidebar.frame(width: sidebarWidth)
                Rectangle().fill(divider).frame(width: 1)
                if app.category == .anime {
                    animeContent
                } else if let item = app.visibleSelection {
                    details(item)
                } else if app.category == .local && app.imports.isEmpty && app.downloadedVideos.isEmpty {
                    ContentUnavailableView {
                        Label("暂无本地视频", systemImage: "film")
                    } actions: {
                        Button("导入视频", action: app.openVideo)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("没有匹配的素材", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 800, minHeight: 555)
        .background(canvas)
        .preferredColorScheme(.dark)
        .tint(accent)
        .task(id: app.downloadRevision) { await app.refreshDownloadedVideos() }
        .alert("壁纸播放失败", isPresented: Binding(
            get: { app.playbackError != nil }, set: { if !$0 { app.playbackError = nil } }
        )) {
            Button("好", role: .cancel) { app.playbackError = nil }
        } message: {
            Text(app.playbackError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 38, height: 38)
                .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(WallpaperApp.displayName).font(.system(size: 23, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: app.restoreSystemWallpaper) {
                Label("恢复系统壁纸", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 13, weight: .medium))
            }
            .controlSize(.large)
            .disabled(!app.canRestoreSystemWallpaper)
            .help("关闭动态壁纸，显示 macOS 当前设置的壁纸")
            Button { app.showDownloads() } label: {
                Label("下载", systemImage: app.activeDownloadID == nil ? "arrow.down.to.line" : "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .medium))
            }
            .tint(app.activeDownloadID == nil ? nil : accent)
            .controlSize(.large)
            .help("查看下载进度")
            Button { app.showSettings() } label: {
                Label("设置", systemImage: "gearshape")
                    .font(.system(size: 13, weight: .medium))
            }
            .controlSize(.large)
            Button { app.openVideo() } label: {
                Label("导入视频", systemImage: "plus")
                    .font(.system(size: 13, weight: .medium))
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 25)
        .padding(.top, 14)
        .padding(.bottom, 16)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            filters
            Rectangle().fill(divider).frame(height: 1)
            if app.category == .anime {
                animeFilters
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        let items = app.visibleItems
                        Text("\(items.count) 个素材")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.leading, 8).padding(.bottom, 2)
                        ForEach(items) { itemRow($0) }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
            if let wallpaper = app.currentWallpaper {
                Rectangle().fill(divider).frame(height: 1)
                HStack(spacing: 9) {
                    Image(systemName: "display").foregroundStyle(accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.isPaused ? "桌面已暂停" : "桌面正在播放").font(.caption2).foregroundStyle(.secondary)
                        Text(wallpaper.title).font(.caption).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Button(action: app.togglePause) {
                        Image(systemName: app.isPaused ? "play.fill" : "pause.fill")
                    }
                    .help(app.isPaused ? "继续播放" : "暂停播放")
                    .accessibilityLabel(app.isPaused ? "继续播放" : "暂停播放")
                    Button(action: app.restoreSystemWallpaper) { Image(systemName: "stop.fill") }
                        .help("恢复系统壁纸").accessibilityLabel("恢复系统壁纸")
                }
                .buttonStyle(.borderless)
                .padding(15)
            }
        }
        .background(sidebarBase)
    }

    private var filters: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                ForEach(LibraryCategory.allCases) { category in
                    filterButton(category.rawValue, selected: app.category == category) {
                        app.category = category
                    }
                }
            }
            if app.category != .anime {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("搜索素材", text: $app.searchText).textFieldStyle(.plain)
                    Button { app.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .opacity(app.searchText.isEmpty ? 0 : 1).disabled(app.searchText.isEmpty)
                        .accessibilityHidden(app.searchText.isEmpty).accessibilityLabel("清空搜索")
                }
                .font(.system(size: 12)).padding(8)
                .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func filterButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .foregroundStyle(selected ? accent : Color.secondary)
                .frame(maxWidth: .infinity).frame(height: 27)
                .background(selected ? accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var animeFilters: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    animeFilterGroup("热门番剧", terms: AnimeSeries.featured.map(\.title))
                    Button {
                        showMoreAnimeSeries.toggle()
                    } label: {
                        Label("展开更多番剧", systemImage: "chevron.right")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity).frame(height: 27)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    .popover(isPresented: $showMoreAnimeSeries, arrowEdge: .trailing) {
                        AnimeSeriesPicker(selected: AnimeQuery(animeSearch).series) { series in
                            animeSearch = series.title
                            animeSelection = nil
                            showMoreAnimeSeries = false
                        }
                    }
                }
                animeFilterGroup("题材与游戏", terms: AnimeQuery.suggestions)
            }
            .padding(14)
        }
    }

    private func animeFilterGroup(_ title: String, terms: [String]) -> some View {
        let selection = AnimeQuery(animeSearch)
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                ForEach(terms, id: \.self) { term in
                    let selected = selection == AnimeQuery(term)
                    filterButton(term, selected: selected) {
                        animeSearch = selected ? "" : term
                        animeSelection = nil
                    }
                }
            }
        }
    }

    @ViewBuilder private var animeContent: some View {
        if let video = animeSelection {
            VStack(spacing: 0) {
                HStack {
                    Button { animeSelection = nil } label: {
                        Label("返回图库", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    AnimeFavoriteButton(selected: animeLibrary.isFavorite(video)) { animeLibrary.toggleFavorite(video) }
                }
                .padding(.horizontal, 24).padding(.top, 14)
                details(.anime(video))
            }
        } else {
            AnimeGallery(library: animeLibrary, search: $animeSearch, showsFavorites: $showAnimeFavorites,
                         scrollID: $animeScrollID, source: $animeSource) {
                animeSelection = $0
            }
        }
    }

    private func itemRow(_ item: LibraryItem) -> some View {
        let selected = app.visibleSelection == item
        return Button { app.previewSelection = item } label: {
            HStack(spacing: 10) {
                CachedArtwork(source: item.thumbnailSource)
                    .frame(width: 65, height: 39)
                    .clipShape(.rect(cornerRadius: 6))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(item.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if item.isApplied(app.currentWallpaper) {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(7)
            .background(selected ? accent.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent.opacity(0.35) : .clear) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func details(_ item: LibraryItem) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 48
            let height = min(width * 9 / 16, geometry.size.height - 177)
            VStack(alignment: .leading, spacing: 13) {
                MaterialPreview(item: item, cache: app.cache, visible: app.libraryIsVisible, downloaded: app.existingDownload(of: item))
                    .id(item.id)
                    .frame(width: width, height: height)
                    .clipShape(.rect(cornerRadius: 13))
                    .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.12)).allowsHitTesting(false) }
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).font(.system(size: 27, weight: .semibold)).lineLimit(1)
                        if let attribution = item.attribution {
                            Link("\(attribution.title) ↗", destination: attribution.url)
                                .font(.system(size: 11)).foregroundStyle(accent).lineLimit(3)
                        } else {
                            Text(item.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    applyButton(item)
                }
                qualityControls(item)
                if let loading = app.loadingTitle {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        if app.activeDownloadID != nil {
                            Text("正在下载 \(loading)…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Button("查看下载") { app.showDownloads() }.buttonStyle(.link)
                        } else {
                            Text("正在读取 \(loading)…").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Button("取消", action: app.cancelRequest).buttonStyle(.link)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(24)
        }
        .task(id: item.id) {
            importedSize = nil
            guard item.knownPixelSize == nil, case let .local(wallpaper) = item else { return }
            do {
                let asset = try await wallpaper.playableAsset()
                let size = try await asset.displayVideoSize()
                try Task.checkCancellation()
                importedSize = (item.id, size)
            } catch { return }
        }
    }

    private func qualityControls(_ item: LibraryItem) -> some View {
        let videoSize = item.knownPixelSize ?? (importedSize?.id == item.id ? importedSize?.pixels : nil)
        let screenSize = app.screenPixelSize
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let videoSize {
                    Text(screenSize == .zero ? "原片 \(videoSize.pixelLabel)" : "原片 \(videoSize.pixelLabel) · 主屏 \(screenSize.pixelLabel)")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .lineLimit(1)
                    let factor = app.framing.scaleFactor(screenPixels: screenSize, videoPixels: videoSize)
                    if factor > 1.05 {
                        Text("桌面会放大约 \(Double(factor).formatted(.number.precision(.fractionLength(1)))) 倍")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if app.framing == .original {
                        Text("以原始像素居中显示，边缘可能留黑")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            Picker("桌面显示", selection: $app.framing) {
                ForEach(WallpaperFraming.allCases) { framing in Text(framing.rawValue).tag(framing) }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func hasFullSize(_ item: LibraryItem) -> Bool {
        item.category == .local || app.existingDownload(of: item) != nil
    }

    private func applyButton(_ item: LibraryItem) -> some View {
        let applied = item.isApplied(app.currentWallpaper)
        let needsDownload = !hasFullSize(item)
        let disabled = applied || app.loadingTitle != nil
        return Button { app.apply(item) } label: {
            Label(applied ? "已设为壁纸" : (needsDownload ? "下载 4K 并应用" : "设为壁纸"),
                  systemImage: applied ? "checkmark" : (needsDownload ? "arrow.down.to.line" : "display"))
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 17).padding(.vertical, 10)
                .foregroundStyle(disabled ? Color.secondary : Color.black.opacity(0.82))
                .background(disabled ? Color.white.opacity(0.08) : accent, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(needsDownload ? item.downloadHelp : "在桌面循环播放")
    }
}

private struct AnimeSeriesPicker: View {
    let selected: AnimeSeries?
    let select: (AnimeSeries) -> Void
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("番剧").font(.title3.weight(.semibold))
                Spacer()
                Text("\(AnimeSeries.directory.count) 部").font(.caption).foregroundStyle(.secondary)
            }
            TextField("查找番剧", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                let matches = AnimeSeries.directory.filter { $0.matchesName(search.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if matches.isEmpty {
                    ContentUnavailableView("没有匹配的番剧", systemImage: "magnifyingglass")
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 7) {
                        ForEach(matches, id: \.title) { series in
                            Button { select(series) } label: {
                                Text(series.title).font(.system(size: 12))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity).frame(height: 36)
                                    .padding(.horizontal, 4)
                                    .background(series == selected ? accent.opacity(0.17) : .white.opacity(0.055),
                                                in: .rect(cornerRadius: 7))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(series == selected ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 465, height: 440)
        .background(sidebarBase)
    }
}

private extension CGSize {
    var pixelLabel: String { "\(Int(width.rounded()))×\(Int(height.rounded()))" }
}

private struct MaterialPreview: View {
    let item: LibraryItem
    let cache: URL
    let visible: Bool
    let downloaded: Wallpaper?
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var webm: URL?
    @State private var failed = false
    @State private var showsVideo = false
    @State private var attempt = 0
    @State private var previewSize: CGSize?

    private struct Request: Equatable {
        let plays: Bool
        let attempt: Int
        let downloaded: Wallpaper?
    }

    var body: some View {
        ZStack {
            Color.black
            if let player {
                NativePlayer(player: player).accessibilityLabel("\(item.title)视频预览")
            } else if let webm {
                WebMPlayer(url: webm).accessibilityLabel("\(item.title)视频预览")
            } else {
                CachedArtwork(source: item.thumbnailSource, contentMode: .fit)
                if showsVideo {
                    Color.black.opacity(0.45)
                    if failed {
                        VStack(spacing: 12) {
                            Text("暂时无法播放预览").font(.system(size: 14, weight: .semibold))
                            Button("重试预览") { attempt += 1 }
                        }
                    } else {
                        ProgressView().accessibilityLabel("正在加载视频预览")
                    }
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { showsVideo.toggle() } label: {
                Label(showsVideo ? "返回缩略图" : "播放视频", systemImage: showsVideo ? "photo" : "play.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(.black.opacity(0.70), in: Capsule())
            }
            .buttonStyle(.plain).padding(10)
        }
        .overlay(alignment: .topLeading) {
            if item.category != .local, let previewSize, previewSize != item.knownPixelSize {
                Text("预览 \(previewSize.pixelLabel)")
                    .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5)).padding(10)
            }
        }
        .task(id: Request(plays: visible && showsVideo, attempt: attempt, downloaded: downloaded)) {
            player?.pause()
            player = nil
            looper = nil
            webm = nil
            failed = false
            previewSize = nil
            guard visible && showsVideo else { return }
            do {
                if downloaded == nil, case let .anime(video) = item, video.source == .moeWalls {
                    let localWebM = try await ExternalAnimeCatalog.cachedWebM(for: video, in: cache)
                    try Task.checkCancellation()
                    if let localWebM {
                        webm = localWebM
                        return
                    }
                }
                let asset = try await item.previewAsset(cache: cache, downloaded: downloaded)
                let size = try await asset.displayVideoSize()
                try Task.checkCancellation()
                let preview = AVQueuePlayer()
                preview.isMuted = true
                looper = AVPlayerLooper(player: preview, templateItem: AVPlayerItem(asset: asset))
                player = preview
                previewSize = size
                preview.play()
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onChange(of: visible) { if !visible { showsVideo = false } }
        .onDisappear { player?.pause() }
    }
}

private struct WebMPlayer: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> LocalVideoDelegate { LocalVideoDelegate() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.loadFileURL(url, allowingReadAccessTo: url)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class LocalVideoDelegate: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("""
                (() => { const video = document.querySelector('video');
                  if (video) { video.muted = true; video.loop = true; video.play().catch(() => {}); }
                })()
                """)
        }
    }
}

private struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
