import SwiftUI
import WebKit

struct AnimeGallery: View {
    @ObservedObject var library: AnimeLibrary
    @Binding var search: String
    @Binding var showsFavorites: Bool
    @Binding var scrollID: Int?
    @Binding var source: AnimeSource
    let startDownload: (WKDownload, AnimeSource) -> Void
    let onSelect: (AnimeVideo) -> Void

    private let columns = [GridItem(.adaptive(minimum: 158, maximum: 280), spacing: 14, alignment: .top)]

    private var query: AnimeQuery { AnimeQuery(search) }
    private var results: AnimeLibrary.Results? {
        guard library.results?.query == query else { return nil }
        return library.results
    }
    private var searchFailed: Bool {
        library.requestedQuery == query && library.failed && results == nil
    }
    private var isSearching: Bool { !showsFavorites && results == nil && !searchFailed }

    private var visibleItems: [AnimeVideo] {
        if showsFavorites {
            let query = self.query
            return library.favorites.filter(query.matches)
        }
        return library.results?.items ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls
            if usesNativeGallery {
                gallery
            } else {
                WallpaperSourceBrowser(source: source, query: query, startDownload: startDownload).id(source)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: BrowseQuery(query: query, favorites: showsFavorites, source: source)) {
            guard !showsFavorites && usesNativeGallery else { return }
            let query = self.query
            await library.open(query, debounce: query == AnimeQuery("") ? .zero : .milliseconds(280))
        }
    }

    private var usesNativeGallery: Bool { showsFavorites || source == .catalog }

    private var gallery: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    Color.clear.frame(height: 0).id(-1)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 15) {
                        if visibleItems.isEmpty && isSearching {
                            ForEach(0..<6) { _ in placeholderCard }
                        } else {
                            ForEach(visibleItems) { card($0).id($0.id) }
                        }
                    }
                    .scrollTargetLayout()
                    .opacity(isSearching && !visibleItems.isEmpty ? 0.55 : 1)
                    .allowsHitTesting(!isSearching && !searchFailed)
                    pagination.frame(height: 30)
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .scrollPosition(id: $scrollID)
            .overlay { galleryMessage }
            .onChange(of: library.results?.query) { previous, current in
                if let previous, previous != current, !showsFavorites {
                    scrollID = nil
                    proxy.scrollTo(-1, anchor: .top)
                }
            }
            .onChange(of: showsFavorites) {
                scrollID = nil
                proxy.scrollTo(-1, anchor: .top)
            }
        }
    }

    private var placeholderCard: some View {
        VStack(spacing: 0) {
            Rectangle().fill(.white.opacity(0.07)).aspectRatio(16 / 9, contentMode: .fit)
            Color.clear.frame(height: 44)
        }
        .background(.white.opacity(0.04))
        .clipShape(.rect(cornerRadius: 9))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var galleryMessage: some View {
        if searchFailed {
            ContentUnavailableView {
                Label("暂时无法加载素材", systemImage: "exclamationmark.circle")
            } actions: {
                Button("重试") { Task { await library.open(query) } }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if visibleItems.isEmpty && !isSearching && (showsFavorites || results?.nextPage == nil) {
            let title = showsFavorites && search.isEmpty ? "没有收藏的素材" : "没有匹配的 4K 素材"
            ContentUnavailableView(title, systemImage: showsFavorites ? "heart" : "magnifyingglass")
                .allowsHitTesting(false)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("二次元 4K").font(.system(size: 26, weight: .semibold))
                    Text(status).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).frame(height: 16, alignment: .topLeading)
                }
                Spacer()
                Picker("二次元图库", selection: $showsFavorites) {
                    Text("发现").tag(false)
                    Text("收藏").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索角色、番剧或风格", text: $search).textFieldStyle(.plain)
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .opacity(search.isEmpty ? 0 : 1).disabled(search.isEmpty)
                    .accessibilityHidden(search.isEmpty).accessibilityLabel("清空搜索")
            }
            .font(.system(size: 13)).padding(9)
            .background(Color.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
            Picker("素材来源", selection: $source) {
                ForEach(AnimeSource.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.menu).controlSize(.small).fixedSize()
            .onChange(of: source) { showsFavorites = false }
        }
        .padding(.horizontal, 24).padding(.vertical, 16)
    }

    private var status: String {
        if showsFavorites { return "\(visibleItems.count) 个收藏" }
        if !usesNativeGallery { return "在应用内浏览 \(source.rawValue)" }
        if searchFailed { return "搜索失败" }
        if isSearching { return search.isEmpty ? "正在载入图库…" : "正在搜索…" }
        guard let results else { return "" }
        if library.requestedQuery == query {
            if library.loadingPage == 1 { return "\(results.items.count) 个素材 · 后台更新中…" }
            if library.failedPage == 1 { return "\(results.items.count) 个素材 · 更新失败" }
        }
        return results.nextPage != nil && results.total > results.items.count
            ? "已载入 \(results.items.count) · 来源目录 \(results.total)"
            : "\(results.items.count) 个素材"
    }

    private func card(_ item: AnimeVideo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { onSelect(item) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    CachedArtwork(source: LibraryItem.anime(item).thumbnailSource)
                        .aspectRatio(16 / 9, contentMode: .fit)
                    Text(item.title).font(.system(size: 12, weight: .medium))
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9).padding(.vertical, 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("预览 · \(item.title)")
        }
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
        .clipShape(.rect(cornerRadius: 9))
        .overlay(alignment: .topTrailing) {
            AnimeFavoriteButton(selected: library.isFavorite(item)) { library.toggleFavorite(item) }
                .padding(6)
        }
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.09)).allowsHitTesting(false) }
    }


    @ViewBuilder private var pagination: some View {
        if !showsFavorites && results?.nextPage != nil {
            if library.loadingPage == results?.nextPage && library.requestedQuery == query {
                ProgressView().controlSize(.small).accessibilityLabel("正在载入更多素材")
            } else {
                Button(library.failedPage == results?.nextPage && library.requestedQuery == query ? "重试加载更多" : "加载更多") {
                    Task { await library.loadMore(query) }
                }
                .disabled(library.isLoading && library.requestedQuery == query)
                .controlSize(.large)
            }
        }
    }

    private struct BrowseQuery: Equatable {
        let query: AnimeQuery
        let favorites: Bool
        let source: AnimeSource
    }
}

struct AnimeFavoriteButton: View {
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: selected ? "heart.fill" : "heart")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Color.pink : Color.white)
                .frame(width: 29, height: 29)
                .background(Color.black.opacity(0.68), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected ? "取消收藏" : "收藏素材")
        .help(selected ? "取消收藏" : "收藏素材")
    }
}
