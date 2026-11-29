import AppKit
import AVKit
import SwiftUI
import WebKit

enum LibraryItem: Codable, Equatable, Identifiable {
    case local(Wallpaper)
    case online(OnlineVideo)
    case anime(AnimeVideo)

    var id: String {
        switch self {
        case let .local(wallpaper): wallpaper.url.standardizedFileURL.absoluteString
        case let .online(video): "\(video.provider.rawValue)-\(video.id)"
        case let .anime(video): "anime-\(video.originalFolder)-\(video.id)"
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
        case let .anime(video): "\(video.source.rawValue) · \(video.resolution.rawValue)"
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
        case let .anime(video): video.catalogCategory ?? .anime
        }
    }

    func matches(category: LibraryCategory, query: String) -> Bool {
        if query.isEmpty { return category == self.category }
        return [title, self.category.rawValue, subtitle].contains { $0.localizedStandardContains(query) }
    }

    var knownPixelSize: CGSize? {
        switch self {
        case .local: nil
        case let .anime(video): video.resolution.pixels
        case .online: CGSize(width: 3840, height: 2160)
        }
    }

    func isApplied(_ current: Wallpaper?) -> Bool {
        switch self {
        case let .local(wallpaper): current == wallpaper
        case let .online(video): current?.title == video.title && current?.url.lastPathComponent == video.filename
        case let .anime(video):
            current?.url.lastPathComponent == "\(video.id).mp4" &&
                current?.url.deletingLastPathComponent().lastPathComponent == video.originalFolder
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
        return knownPixelSize.map { "下载并核验 \($0.pixelLabel) 原文件" } ?? "下载原文件"
    }

}

struct LibraryView: View {
    @ObservedObject var app: WallpaperApp
    @StateObject private var library: AnimeLibrary
    @State private var importedSize: (id: String, pixels: CGSize)?
    @State private var materialForTrash: Wallpaper?
    @State private var scannedLocalLibrary = false
    @State private var selectedSeries = ""
    @State private var showingFavorites = false
    @State private var favoriteSearch = ""
    @State private var selectingDownloads = false
    @State private var selectedDownloadIDs: Set<String> = []
    @State private var showsFilters = true
    @State private var picker: LibraryFilterPicker?
    @State private var playback = PreviewPlayback()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(app: WallpaperApp, library: @autoclosure @escaping () -> AnimeLibrary = AnimeLibrary()) {
        self.app = app
        _library = StateObject(wrappedValue: library())
    }

    private var isSearching: Bool {
        !showingFavorites && !app.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var query: AnimeQuery? {
        if isSearching {
            let query = AnimeQuery(app.searchText, category: nil)
            return query.keywords.isEmpty ? nil : query
        }
        guard app.category.catalogTerm != nil else { return nil }
        return AnimeQuery(app.category == .anime ? selectedSeries : "", category: app.category)
    }

    private var discovery: AnimeQuery? { showingFavorites ? nil : query }

    private var search: Binding<String> { showingFavorites ? $favoriteSearch : $app.searchText }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(panelSeparator).frame(height: 1)
            ZStack {
                VStack(spacing: 0) {
                    if showsFilters && !showingFavorites && !isSearching {
                        filters.padding(.horizontal, 24).padding(.vertical, 12)
                        Rectangle().fill(panelSeparator).frame(height: 1)
                    }
                    browse
                }
                .opacity(app.previewSelection == nil ? 1 : 0)
                .allowsHitTesting(app.previewSelection == nil)
                .accessibilityHidden(app.previewSelection != nil)
                if let item = app.previewSelection {
                    details(item).background(panelBackground)
                }
            }
        }
        .frame(minWidth: 800, minHeight: 555)
        .background(panelBackground)
        .sheet(item: $picker) { kind in
            FilterPicker(kind: kind, selected: kind == .category ? app.category.rawValue : AnimeQuery(selectedSeries).series?.title) { title in
                if kind == .category { selectCategory(title) } else { selectedSeries = title }
                picker = nil
            }
        }
        .libraryToolHints()
        .tint(panelAccent)
        .task(id: discovery) {
            if let discovery { await library.open(discovery, debounce: search.wrappedValue.isEmpty ? .zero : .milliseconds(280)) }
        }
        .onChange(of: app.searchText) {
            if isSearching { selectedSeries = "" }
            resetDownloadSelection()
        }
        .onChange(of: app.category) {
            resetDownloadSelection()
        }
        .onChange(of: app.previewSelection?.id) { playback = PreviewPlayback() }
        .task(id: app.downloadRevision) {
            await app.refreshDownloadedVideos()
            if !Task.isCancelled { scannedLocalLibrary = true }
        }
        .alert("将素材原文件移到废纸篓？", isPresented: Binding(
            get: { materialForTrash != nil }, set: { if !$0 { materialForTrash = nil } }
        ), presenting: materialForTrash) { wallpaper in
            Button("移到废纸篓", role: .destructive) {
                do { try app.trashMaterial(at: wallpaper.url) }
                catch { app.playbackError = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { wallpaper in
            Text(wallpaper.url.path)
        }
        .alert("壁纸操作失败", isPresented: Binding(
            get: { app.playbackError != nil }, set: { if !$0 { app.playbackError = nil } }
        )) {
            Button("好", role: .cancel) { app.playbackError = nil }
        } message: { Text(app.playbackError ?? "") }
    }

    private var header: some View {
        HStack(spacing: 10) {
            LibraryBrandMark().frame(width: 38, height: 38)
            Text(WallpaperApp.displayName).font(.system(size: 23, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if app.previewSelection == nil {
                LibrarySearchField(prompt: showingFavorites ? "搜索收藏" : "搜索全部素材", text: search)
                    .frame(minWidth: 140, idealWidth: 300, maxWidth: 360)
                Spacer(minLength: 8)
            }
            HStack(spacing: 3) {
                let insideFavorites = showingFavorites && app.previewSelection == nil
                LibraryToolButton(title: insideFavorites ? "返回素材库" : "查看收藏", icon: showingFavorites ? "heart.fill" : "heart",
                                  highlighted: showingFavorites) {
                    setShowingFavorites(!insideFavorites)
                }
                if app.previewSelection == nil && !showingFavorites {
                    if !isSearching {
                        LibraryToolButton(title: showsFilters ? "收起筛选" : "展开筛选", icon: "line.3.horizontal.decrease",
                                          highlighted: showsFilters) { showsFilters.toggle() }
                        if app.category == .anime && !showsFilters {
                            LibraryToolButton(title: "查找全部番剧", icon: "rectangle.stack") { picker = .series }
                        }
                    }
                    if let discovery, library.requestedQuery == discovery, let page = library.failedPage {
                        LibraryToolButton(title: "重试加载", icon: "arrow.clockwise") {
                            Task {
                                if page == .first { await library.open(discovery) }
                                else { await library.loadMore(discovery, page: page) }
                            }
                        }
                    }
                    Divider().frame(height: 17).padding(.horizontal, 5)
                }
                if let current = app.currentWallpaper {
                    let title = app.isPaused ? "继续桌面播放" : "暂停桌面播放"
                    LibraryToolButton(title: title, icon: app.isPaused ? "play.circle" : "pause.circle",
                                      hint: "\(title) · \(current.title)", action: app.togglePause)
                }
                LibraryToolButton(title: "下载管理", icon: !app.hasDownloads ? "tray.and.arrow.down" : "arrow.down.circle.fill",
                                  highlighted: app.hasDownloads) { app.showDownloads() }
                LibraryToolButton(title: "设置", icon: "gearshape") { app.showSettings() }
                LibraryToolButton(title: "导入视频", icon: "plus", action: app.openVideo)
            }
            .fixedSize()
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 6) {
            quickFilters(.category, options: LibraryFilterPicker.categories.map(\.rawValue),
                         selected: app.category.rawValue, select: selectCategory)
            if app.category == .anime {
                let query = AnimeQuery(selectedSeries)
                let selected = query.keywords.isEmpty ? query.series?.title : nil
                quickFilters(.series, options: AnimeSeries.featured.map(\.title), selected: selected) { title in
                    selectedSeries = selected == title ? "" : title
                }
            }
        }
    }

    private func setShowingFavorites(_ show: Bool) {
        resetDownloadSelection()
        app.previewSelection = nil
        favoriteSearch = ""
        showingFavorites = show
    }

    private func resetDownloadSelection() {
        selectingDownloads = false
        selectedDownloadIDs.removeAll()
    }

    private func selectCategory(_ title: String) {
        guard let category = LibraryCategory(rawValue: title), category != app.category else { return }
        selectedSeries = ""
        app.category = category
    }

    private func quickFilters(_ kind: LibraryFilterPicker, options: [String], selected: String?,
                              select: @escaping (String) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(kind == .category ? "分类" : "热门番剧")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(panelAccent)
                .frame(width: 56, alignment: .leading)
            GeometryReader { geometry in
                HStack(spacing: 4) {
                    ForEach(kind.visible(options, selected: selected, width: geometry.size.width), id: \.self) { title in
                        filterButton(title, selected: title == selected) { select(title) }.fixedSize()
                    }
                }
            }
            Button { picker = kind } label: {
                HStack(spacing: 4) {
                    Text("更多")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(panelAccent)
                .padding(.horizontal, 9).frame(height: 27)
            }
            .fixedSize().buttonStyle(SurfaceButtonStyle(radius: 6)).accessibilityLabel("更多" + kind.rawValue)
        }
        .frame(height: 27)
    }

    private func filterButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .foregroundStyle(selected ? panelAccent : Color.secondary)
                .padding(.horizontal, 9).frame(height: 27)
                .background(selected ? panelAccent.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? panelAccent.opacity(0.26) : .clear)
                        .allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
                .contentShape(.rect)
        }
        .buttonStyle(SurfaceButtonStyle(radius: 6)).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var browse: some View {
        let query = self.query
        let discovery = showingFavorites ? nil : query
        let results = query != nil && library.results?.query == query ? library.results : nil
        let failed = discovery != nil && library.requestedQuery == discovery && library.failedPage == .first
        let loading = discovery != nil && results == nil && !failed
        let awaitingFirstItems = discovery != nil && results?.items.isEmpty == true && results?.nextPage != nil && library.failedPage == nil
        let scanning = !showingFavorites && app.category == .local && !scannedLocalLibrary && app.imports.isEmpty && app.downloadedVideos.isEmpty
        let showFirstLoad = loading || awaitingFirstItems || scanning
        let items: [LibraryItem]
        if showingFavorites {
            let term = favoriteSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            items = app.favorites.filter { item in
                term.isEmpty || [item.title, item.subtitle].contains { $0.localizedStandardContains(term) }
            }
        } else if isSearching {
            items = app.visibleItems + (results?.items ?? []).map(LibraryItem.anime)
        } else if let query {
            let previous = library.results
            let keepPrevious = loading && previous?.query.category == query.category && previous?.query.source == query.source
            items = (results?.items ?? (keepPrevious ? previous?.items : nil) ?? []).map(LibraryItem.anime)
        } else {
            items = app.visibleItems
        }
        return SlimScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack(alignment: showingFavorites ? .center : .firstTextBaseline, spacing: 10) {
                    if showingFavorites {
                        LibraryToolButton(title: "返回素材库", icon: "chevron.left", showsHoverHint: false) { setShowingFavorites(false) }
                    }
                    Text(showingFavorites ? "收藏" : isSearching ? "搜索结果" : app.category.rawValue)
                        .font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if !showFirstLoad {
                        Text(failed ? "更新失败" : "\(items.count) 个素材")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if items.contains(where: { $0.category != .local }) {
                        Spacer()
                        if selectingDownloads {
                            let chosen = items.filter {
                                selectedDownloadIDs.contains($0.id) && app.transferStatus(for: $0) == nil && app.existingDownload(of: $0) == nil
                            }
                            DetailButton("下载所选（\(chosen.count)）", icon: "arrow.down.to.line") {
                                for item in chosen { app.download(item) }
                                resetDownloadSelection()
                                app.showDownloads()
                            }.disabled(chosen.isEmpty)
                        }
                        DetailButton(selectingDownloads ? "取消选择" : "批量下载", icon: "checklist") {
                            if selectingDownloads { resetDownloadSelection() } else { selectingDownloads = true }
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 280), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 15) {
                    ForEach(items) { item in
                        let saved = app.isFavorite(item)
                        if case let .local(wallpaper) = item {
                            WallpaperCard(item: item, applied: item.isApplied(app.currentWallpaper), favorite: saved,
                                          removeFavorite: { app.toggleFavorite(item) },
                                          deleteMaterial: { materialForTrash = wallpaper },
                                          inUse: app.currentWallpaper?.url.standardizedFileURL == wallpaper.url.standardizedFileURL,
                                          isDownloaded: app.isDownloaded(item)) {
                                app.previewSelection = item
                            }
                            .contextMenu { localActions(wallpaper) }
                            .disabled(selectingDownloads)
                        } else {
                            let selectable = !selectingDownloads || (app.transferStatus(for: item) == nil && app.existingDownload(of: item) == nil)
                            WallpaperCard(item: item, applied: item.isApplied(app.currentWallpaper), favorite: saved,
                                          removeFavorite: { app.toggleFavorite(item) },
                                          batchSelected: selectingDownloads ? selectedDownloadIDs.contains(item.id) : nil,
                                          isDownloaded: app.isDownloaded(item),
                                          downloadCenter: app.transferStatus(for: item) == .running ? app.downloads : nil) {
                                if selectingDownloads {
                                    if !selectedDownloadIDs.insert(item.id).inserted { selectedDownloadIDs.remove(item.id) }
                                } else { app.previewSelection = item }
                            }
                            .disabled(!selectable)
                        }
                    }
                    if showFirstLoad && items.isEmpty {
                        ForEach(0..<6) { _ in
                            VStack(spacing: 0) {
                                Rectangle().fill(Color.primary.opacity(0.07)).aspectRatio(16 / 9, contentMode: .fit)
                                Color.clear.frame(height: 48)
                            }
                            .background(Color.primary.opacity(0.04)).clipShape(.rect(cornerRadius: 9)).accessibilityHidden(true)
                        }
                    }
                }
                .opacity(loading && !isSearching && !items.isEmpty ? 0.55 : 1)
                .disabled(loading && !isSearching)
                if items.isEmpty && !showFirstLoad && (showingFavorites || results?.nextPage == nil) {
                    emptyState(failed: failed)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                if app.previewSelection == nil, let discovery, let page = results?.nextPage {
                    CatalogPageFooter(library: library, query: discovery, page: page)
                        .id(page)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
        }
        .overlay {
            if showFirstLoad && (!isSearching || items.isEmpty) && app.previewSelection == nil {
                CatalogLoadingWave(caption: "正在加载素材…")
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(panelSeparator) }
                    .allowsHitTesting(false)
            }
        }
        .id(showingFavorites ? "favorites" : "\(app.category.rawValue)|\(query?.cacheIdentity ?? app.searchText)")
    }

    @ViewBuilder private func emptyState(failed: Bool) -> some View {
        if failed {
            ContentUnavailableView("暂时无法加载素材", systemImage: "exclamationmark.circle",
                                   description: Text("点击右上角的重试图标重新加载。"))
        } else if showingFavorites && search.wrappedValue.isEmpty {
            ContentUnavailableView("没有收藏的素材", systemImage: "heart")
        } else if !showingFavorites && !isSearching && app.category == .local && app.imports.isEmpty && app.downloadedVideos.isEmpty {
            ContentUnavailableView("暂无本地视频", systemImage: "film", description: Text("点击右上角的加号导入视频。"))
        } else {
            ContentUnavailableView("没有匹配的素材", systemImage: "magnifyingglass")
        }
    }

    @ViewBuilder private func localActions(_ wallpaper: Wallpaper) -> some View {
        if app.isImported(wallpaper.url) {
            Button("移除导入记录（保留文件）") { app.removeImport(wallpaper.url) }
        }
        let inUse = app.isWallpaperInUse(wallpaper.url)
        Button(inUse ? "删除素材（正在使用）" : "删除素材…", role: .destructive) { materialForTrash = wallpaper }
            .disabled(inUse)
    }

    private func details(_ item: LibraryItem) -> some View {
        let fileToMeasure: Wallpaper?
        if case let .local(wallpaper) = item {
            fileToMeasure = wallpaper
        } else {
            fileToMeasure = item.knownPixelSize == nil ? app.existingDownload(of: item) : nil
        }
        return GeometryReader { geometry in
            let width = geometry.size.width - 48
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    DetailButton(showingFavorites ? "返回收藏" : "返回素材库", icon: "chevron.left") { app.previewSelection = nil }
                        .keyboardShortcut(.escape, modifiers: [])
                    Spacer()
                    let saved = app.isFavorite(item)
                    DetailButton(saved ? "取消收藏" : "收藏素材", icon: saved ? "heart.fill" : "heart") {
                        app.toggleFavorite(item)
                    }
                    if case let .local(wallpaper) = item {
                        Menu("管理素材") { localActions(wallpaper) }
                            .fixedSize().actionPointer()
                    }
                }
                MaterialPreview(item: item, app: app, visible: app.libraryIsVisible && !app.isFullScreenPreviewOpen, playback: $playback)
                    .id(item.id)
                    .frame(width: width)
                    .frame(maxHeight: width * 9 / 16)
                    .clipShape(.rect(cornerRadius: 13))
                    .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(panelSeparator).allowsHitTesting(false) }
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 6) {
                            DetailButton(playback.title, icon: playback.icon, style: .video) { playback.toggleOrRetry() }
                            DetailButton("全屏预览", icon: "arrow.up.left.and.arrow.down.right", style: .video) {
                                app.showFullScreenPreview(item)
                            }
                        }
                        .padding(10).disabled(app.isClearingPreviewCache)
                    }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).font(.system(size: 25, weight: .semibold)).lineLimit(1).help(item.title)
                        if let attribution = item.attribution {
                            Link("\(attribution.title) ↗", destination: attribution.url)
                                .font(.caption).foregroundStyle(panelAccent).lineLimit(1).actionPointer()
                        } else {
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if item.category != .local && app.existingDownload(of: item) == nil {
                        DetailDownloadButton(center: app.downloads, item: item) { app.download(item) }
                            .disabled(app.transferStatus(for: item) != nil).help(item.downloadHelp)
                    }
                    let applied = item.isApplied(app.currentWallpaper)
                    DetailButton(applied ? "已设为壁纸" : "设为壁纸", icon: applied ? "checkmark" : "desktopcomputer", style: .prominent) {
                        app.apply(item)
                    }
                    .disabled(applied || app.applyingItem?.id == item.id)
                }
                qualityControls(item)
                if app.transferStatus(for: item) == nil && app.applyingItem?.id == item.id {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        Text("正在读取 \(item.title)…")
                        Button("取消", action: app.cancelRequest).buttonStyle(.link).actionPointer()
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .task(id: fileToMeasure) {
            importedSize = nil
            guard let wallpaper = fileToMeasure else { return }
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
                ForEach(WallpaperFraming.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .controlSize(.small).fixedSize().actionPointer()
        }
    }
}

private enum LibraryFilterPicker: String, Identifiable {
    case category = "分类", series = "番剧"
    var id: Self { self }
    static let categories = [LibraryCategory.local, .orbit, .deepSpace, .nightSky] + LibraryCategory.genres

    func options(matching search: String) -> [String] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .category:
            return Self.categories.map(\.rawValue).filter { term.isEmpty || $0.localizedStandardContains(term) }
        case .series:
            return AnimeSeries.searchable.filter { $0.matchesName(term) }.map(\.title)
        }
    }

    func visible(_ options: [String], selected: String?, width: CGFloat) -> [String] {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        func chipWidth(_ title: String) -> CGFloat {
            ceil((title as NSString).size(withAttributes: [.font: font]).width) + 18
        }
        var row: [String] = []
        var available = width
        for title in options {
            let needed = chipWidth(title) + (row.isEmpty ? 0 : 4)
            guard needed <= available else { break }
            row.append(title)
            available -= needed
        }
        if let selected, !row.contains(selected) {
            while available < chipWidth(selected) + (row.isEmpty ? 0 : 4), let last = row.popLast() {
                available += chipWidth(last) + (row.isEmpty ? 0 : 4)
            }
            if chipWidth(selected) <= width { row.append(selected) }
        }
        return row
    }
}

private struct FilterPicker: View {
    let kind: LibraryFilterPicker
    let selected: String?
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var page = 0
    private let pageSize = 28

    var body: some View {
        let options = kind.options(matching: search)
        let pages = max(1, (options.count + pageSize - 1) / pageSize)
        let current = min(page, pages - 1)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("全部" + kind.rawValue).font(.title3.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 26, height: 26)
                }
                .buttonStyle(SurfaceButtonStyle()).accessibilityLabel("关闭").keyboardShortcut(.cancelAction)
            }
            LibrarySearchField(prompt: "查找" + kind.rawValue, text: $search, compact: true)
            if options.isEmpty {
                ContentUnavailableView("没有匹配的" + kind.rawValue, systemImage: "magnifyingglass")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 6) {
                    ForEach(options.dropFirst(current * pageSize).prefix(pageSize), id: \.self) { title in
                        Button { select(title) } label: {
                            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).frame(height: 32)
                                .padding(.horizontal, 4)
                                .foregroundStyle(title == selected ? panelAccent : Color.primary)
                                .background(title == selected ? panelAccent.opacity(0.16) : Color.primary.opacity(0.055),
                                            in: .rect(cornerRadius: 7))
                        }
                        .buttonStyle(SurfaceButtonStyle()).help(title)
                        .accessibilityAddTraits(title == selected ? .isSelected : [])
                    }
                }
            }
            Spacer(minLength: 0)
            if pages > 1 {
                HStack(spacing: 12) {
                    Spacer()
                    Button("上一页") { page = current - 1 }.actionPointer().disabled(current == 0)
                    Text("\(current + 1) / \(pages)").monospacedDigit()
                    Button("下一页") { page = current + 1 }.actionPointer().disabled(current + 1 >= pages)
                }
                .font(.callout).buttonStyle(.borderless)
            }
        }
        .padding(20).frame(width: 568, height: 422)
        .background(panelBackground).tint(panelAccent)
        .onAppear {
            if let selected, let index = options.firstIndex(of: selected) { page = index / pageSize }
        }
        .onChange(of: search) { page = 0 }
    }
}

private extension CGSize {
    var pixelLabel: String { "\(Int(width.rounded()))×\(Int(height.rounded()))" }
}

private struct DetailDownloadButton: View {
    @ObservedObject var center: DownloadCenter
    let item: LibraryItem
    let action: () -> Void

    var body: some View {
        let entry = center.entries.first { $0.item.id == item.id && ($0.status.isActive || $0.status.canResume) }
        let title = entry.map { $0.status.canResume ? "继续下载" : $0.status.label } ?? "下载"
        let progress = entry?.status == .running ? (entry?.fraction ?? 0) : nil
        DetailButton(title, icon: "arrow.down.to.line", progress: progress, action: action)
            .accessibilityValue(entry?.fraction?.formatted(.percent.precision(.fractionLength(0))) ?? "")
    }
}

private struct DetailButton: View {
    enum Style { case standard, prominent, video }
    let title: String
    let icon: String
    let progress: Double?
    let style: Style
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, icon: String, style: Style = .standard, progress: Double? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.progress = progress
        self.style = style
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label {
                Text(title)
            } icon: {
                if let progress { DownloadProgressArrow(fraction: progress) }
                else { Image(systemName: icon) }
            }
                .labelStyle(CenteredIconLabelStyle())
                .font(.system(size: 12, weight: .semibold))
                .fixedSize().padding(.horizontal, style == .prominent ? 16 : 11)
                .frame(height: style == .prominent ? 36 : 29)
                .foregroundStyle(foreground)
                .background(background, in: .rect(cornerRadius: style == .prominent ? 9 : 15))
        }
        .buttonStyle(SurfaceButtonStyle(radius: style == .prominent ? 9 : 15))
    }

    private var foreground: Color {
        switch style {
        case .standard: panelAccent
        case .prominent: colorScheme == .dark ? .black : .white
        case .video: .white
        }
    }

    private var background: Color {
        switch style {
        case .standard: panelAccent.opacity(0.10)
        case .prominent: panelAccent
        case .video: .black.opacity(0.80)
        }
    }
}

private struct PreviewPlayback {
    var showsVideo = false
    var failed = false
    var attempt = 0

    var title: String { failed ? "重试预览" : showsVideo ? "返回缩略图" : "播放视频" }
    var icon: String { failed ? "arrow.clockwise" : showsVideo ? "photo" : "play.fill" }

    mutating func toggleOrRetry() {
        if failed {
            failed = false
            attempt += 1
        } else {
            showsVideo.toggle()
        }
    }
}

struct FullScreenMaterialPreview: View {
    let item: LibraryItem
    @ObservedObject var app: WallpaperApp
    let close: () -> Void
    @State private var playback = PreviewPlayback(showsVideo: true)

    var body: some View {
        MaterialPreview(item: item, app: app, visible: true, playback: $playback)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    DetailButton(playback.title, icon: playback.icon, style: .video) {
                        playback.toggleOrRetry()
                    }
                    .disabled(app.isClearingPreviewCache)
                    DetailButton("退出全屏", icon: "arrow.down.right.and.arrow.up.left", style: .video, action: close)
                }
                .padding(18)
            }
    }
}

private struct MaterialPreview: View {
    let item: LibraryItem
    @ObservedObject var app: WallpaperApp
    let visible: Bool
    @Binding var playback: PreviewPlayback
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var webm: URL?
    @State private var previewSize: CGSize?

    private struct Request: Equatable {
        let plays: Bool
        let attempt: Int
        let downloaded: Wallpaper?
    }

    var body: some View {
        let downloaded = app.existingDownload(of: item)
        let plays = visible && playback.showsVideo && !app.isClearingPreviewCache
        return ZStack {
            Color.black
            if let player {
                NativePlayer(player: player).accessibilityLabel("\(item.title)视频预览")
            } else if let webm {
                WebMPlayer(url: webm).accessibilityLabel("\(item.title)视频预览")
            } else {
                CachedArtwork(source: item.thumbnailSource, contentMode: .fit)
                if playback.showsVideo {
                    Color.black.opacity(0.45)
                    if playback.failed {
                        Text("暂时无法播放预览").font(.system(size: 14, weight: .semibold))
                    } else {
                        ProgressView().accessibilityLabel("正在加载视频预览")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if item.category != .local, let previewSize, previewSize != item.knownPixelSize {
                Text("预览 \(previewSize.pixelLabel)")
                    .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5)).padding(10)
            }
        }
        .environment(\.colorScheme, .dark)
        .task(id: Request(plays: plays, attempt: playback.attempt, downloaded: downloaded)) {
            player?.pause()
            player = nil
            looper = nil
            webm = nil
            playback.failed = false
            previewSize = nil
            guard plays else { return }
            do {
                let file: URL
                if let downloaded { file = downloaded.url }
                else { file = try await app.previewCache.file(for: item) }
                try Task.checkCancellation()
                if file.pathExtension.lowercased() == "webm" {
                    webm = file
                    return
                }
                let asset = try await Wallpaper(title: item.title, url: file).playableAsset()
                let size = try await asset.displayVideoSize()
                try Task.checkCancellation()
                let preview = AVQueuePlayer()
                preview.isMuted = true
                looper = AVPlayerLooper(player: preview, templateItem: AVPlayerItem(asset: asset))
                player = preview
                previewSize = size
                preview.play()
            } catch {
                if !Task.isCancelled { playback.failed = true }
            }
        }
        .onChange(of: visible) { if !visible { playback = PreviewPlayback() } }
        .onChange(of: app.previewCacheRevision) { playback = PreviewPlayback() }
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

    static func dismantleNSView(_ nsView: WKWebView, coordinator: LocalVideoDelegate) {
        nsView.stopLoading()
        nsView.evaluateJavaScript("document.querySelector('video')?.pause()")
    }

    final class LocalVideoDelegate: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("""
                (() => { const video = document.querySelector('video');
                  if (!video) return;
                  const style = document.createElement("style");
                  style.textContent = `
                    video::-webkit-media-controls-play-button,
                    video::-webkit-media-controls-mute-button,
                    video::-webkit-media-controls-fullscreen-button { cursor: pointer; }
                    video::-webkit-media-controls-timeline,
                    video::-webkit-media-controls-volume-slider { cursor: grab; }
                    video::-webkit-media-controls-timeline:active,
                    video::-webkit-media-controls-volume-slider:active { cursor: grabbing; }
                  `;
                  document.head.append(style);
                  video.muted = true; video.loop = true; video.play().catch(() => {});
                })()
                """)
        }
    }
}

private struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer

    final class PlayerView: AVPlayerView {
        override func layout() {
            super.layout()
            ControlCursorView.install(in: self)
        }
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = PlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
