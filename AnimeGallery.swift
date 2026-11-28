import SwiftUI

struct WallpaperCard: View {
    let item: LibraryItem
    let applied: Bool
    let favorite: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                CachedArtwork(source: item.thumbnailSource, inScrollingGrid: true)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 4) {
                            if favorite { badge("heart.fill", color: .pink) }
                            if applied { badge("display", color: .white) }
                        }
                        .padding(6)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 9)
            }
            .background(Color.primary.opacity(0.05))
            .clipShape(.rect(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(applied ? panelAccent.opacity(0.55) : Color.primary.opacity(0.09))
                    .allowsHitTesting(false)
            }
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(SurfaceButtonStyle(radius: 9))
        .help("预览 · \(item.title)")
        .accessibilityValue(applied ? "桌面正在使用" : "")
    }

    private func badge(_ icon: String, color: Color) -> some View {
        Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(color)
            .frame(width: 23, height: 23).background(.black.opacity(0.68), in: Circle())
            .accessibilityHidden(true)
    }
}

struct CatalogPageFooter: View {
    @ObservedObject var library: AnimeLibrary
    let query: AnimeQuery
    let page: CatalogPagePosition

    @State private var nearEnd = false
    @State private var request: Task<Void, Never>?

    private var ready: Bool {
        nearEnd && library.requestedQuery == query && library.results?.nextPage == page && !library.isLoading && library.failedPage == nil
    }

    var body: some View {
        ZStack {
            Color.clear
            if library.requestedQuery == query {
                if library.failedPage == page {
                    Text("加载失败，可在右上角重试").font(.caption).foregroundStyle(.secondary)
                } else if nearEnd && library.loadingPage == page && library.results?.items.isEmpty == false {
                    CatalogLoadingWave()
                }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 30)
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
            let prefetchArea = viewport.insetBy(dx: 0, dy: -min(720, viewport.height))
            return prefetchArea.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { nearEnd = $0 }
        .onChange(of: ready, initial: true) { _, ready in
            if ready { load() }
        }
        .onDisappear { request?.cancel() }
    }

    private func load() {
        request?.cancel()
        request = Task { await library.loadMore(query, page: page) }
    }
}

struct CatalogLoadingWave: View {
    var caption: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { tick in
                let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) * 2 * .pi / 1.2
                HStack(spacing: 3) {
                    ForEach(0..<5) { index in
                        let wave = reduceMotion ? 0.5 : (1 + cos(phase - Double(index) * 0.75)) / 2
                        Capsule()
                            .fill(LinearGradient(colors: [panelAccent.opacity(0.55), panelAccent], startPoint: .top, endPoint: .bottom))
                            .frame(width: 3, height: 4 + 12 * wave)
                            .opacity(0.45 + 0.55 * wave)
                    }
                }
                .frame(height: 18)
            }
            if let caption {
                Text(caption).font(.callout.weight(.medium))
            } else if reduceMotion {
                Text("正在加载…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption ?? "正在加载更多素材")
        .allowsHitTesting(false)
    }
}
