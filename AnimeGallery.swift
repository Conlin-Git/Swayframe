import SwiftUI

struct WallpaperCard: View {
    let item: LibraryItem
    let applied: Bool
    let favorite: Bool
    let removeFavorite: () -> Void
    var deleteMaterial: (() -> Void)? = nil
    var inUse = false
    var batchSelected: Bool? = nil
    var isDownloaded = false
    var downloadCenter: DownloadCenter? = nil
    let select: () -> Void
    @State private var hovering = false
    @State private var hoveringFooter = false
    @State private var footerHeight: CGFloat = 0

    private var allowsDeletion: Bool { deleteMaterial != nil && !inUse && !applied }

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                CachedArtwork(source: item.thumbnailSource, inScrollingGrid: true)
                    .aspectRatio(16 / 9, contentMode: .fit)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 9)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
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
        .help("\(batchSelected == nil ? "预览" : "选择下载") · \(item.title)")
        .accessibilityAddTraits(batchSelected == true ? .isSelected : [])
        .accessibilityValue(applied ? "桌面正在使用" : "")
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4) {
                if let batchSelected {
                    badge(batchSelected ? "checkmark.circle.fill" : "circle", color: .white).allowsHitTesting(false)
                }
                if favorite {
                    Button(action: removeFavorite) {
                        badge("heart.fill", color: .pink).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .actionPointer()
                    .accessibilityLabel("取消收藏 · \(item.title)")
                }
                if applied { badge("display", color: .white).allowsHitTesting(false) }
                if isDownloaded {
                    DownloadArrowBadge(progress: 1, completed: true)
                } else if let downloadCenter {
                    CardDownloadBadge(center: downloadCenter, itemID: item.id)
                }
            }
            .padding(6)
        }
        .overlay(alignment: .bottom) {
            if hovering, allowsDeletion, let deleteMaterial {
                ZStack {
                    UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9)
                        .fill(.black.opacity(hoveringFooter ? 1 : 0.55))
                        .allowsHitTesting(false)
                    Button(action: deleteMaterial) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.red)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                            .background {
                                if !hoveringFooter { Circle().fill(.regularMaterial) }
                            }
                    }
                    .buttonStyle(.plain)
                    .actionPointer()
                    .help("删除素材")
                    .accessibilityLabel("删除素材")
                }
                .frame(height: footerHeight)
                .onHover { hoveringFooter = $0 }
                .onDisappear { hoveringFooter = false }
            }
        }
        .onHover { hovering = deleteMaterial != nil && $0 }
    }

    private func badge(_ icon: String, color: Color) -> some View {
        Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(color)
            .frame(width: 23, height: 23).background(.black.opacity(0.68), in: Circle())
            .accessibilityHidden(true)
    }
}

struct CardDownloadBadge: View {
    @ObservedObject var center: DownloadCenter
    let itemID: String
    var body: some View {
        if let entry = center.entries.first(where: { $0.status == .running && $0.item.id == itemID }) {
            DownloadArrowBadge(progress: entry.fraction, completed: false)
        }
    }
}

struct DownloadArrowBadge: View {
    let progress: Double?
    let completed: Bool
    var body: some View {
        DownloadProgressArrow(fraction: progress ?? 0)
            .foregroundStyle(.white)
            .scaleEffect(2.0 / 3.0)
            .frame(width: 23, height: 23)
            .background(.black.opacity(0.68), in: Circle())
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(completed ? "已下载" : "下载中")
            .accessibilityValue(progress?.formatted(.percent.precision(.fractionLength(0))) ?? "")
    }
}

struct DownloadProgressArrow: View {
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let arrow = Path { path in
            path.move(to: CGPoint(x: 5, y: 1))
            path.addLine(to: CGPoint(x: 11, y: 1))
            path.addLine(to: CGPoint(x: 11, y: 8))
            path.addLine(to: CGPoint(x: 15, y: 8))
            path.addLine(to: CGPoint(x: 8, y: 15))
            path.addLine(to: CGPoint(x: 1, y: 8))
            path.addLine(to: CGPoint(x: 5, y: 8))
            path.closeSubpath()
        }
        ZStack {
            arrow.fill(.foreground)
                .mask(alignment: .top) {
                    Rectangle().frame(height: 1 + 14 * fraction)
                }
            arrow.stroke(.foreground, style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))
        }
        .frame(width: 16, height: 16)
        .animation(reduceMotion ? nil : .linear(duration: 0.15), value: fraction)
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
