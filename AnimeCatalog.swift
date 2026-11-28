import AVFoundation
import Combine
import Foundation

struct AnimeVideo: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let title: String
    let sourceURL: URL
    let previewURL: URL
    let downloadURL: URL
    let thumbnailURL: URL?
    let fallbackThumbnailURL: URL?
    let tags: [Int]?

    func cachedWallpaper(in cache: URL, preview: Bool = false) -> Wallpaper {
        let name = preview ? "preview-\(id).mp4" : "\(id).mp4"
        return Wallpaper(title: title, url: cache.appendingPathComponent("anime", isDirectory: true).appendingPathComponent(name))
    }

    func localWallpaper(cache: URL, session: URLSession, preview: Bool = false,
                        progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws -> Wallpaper {
        let wallpaper = cachedWallpaper(in: cache, preview: preview)
        return try await wallpaper.download(from: preview ? previewURL : downloadURL, require4K: !preview, session: session, progress: progress)
    }
}

struct AnimeSeries: Equatable, Sendable {
    let title: String
    let tags: [Int]
    let aliases: [String]
    let titleMarkers: [String]

    init(title: String, tags: [Int], aliases: [String], titleMarkers: [String] = []) {
        self.title = title
        self.tags = tags
        self.aliases = aliases
        self.titleMarkers = titleMarkers
    }

    // WordPress tag IDs from the wallpaper source. A series can use several tags.
    static let popular: [Self] = [
        .init(title: "约会大作战", tags: [1486, 2376, 2377], aliases: ["約會大作戰", "Date A Live"],
              titleMarkers: ["date a live", "约会大作战", "約會大作戰", "tokisaki", "yatokami",
                             "takamiya", "kurumi", "tohka", "kotori", "origami", "yoshino", "mukuro"]),
        .init(title: "灵笼", tags: [6349], aliases: ["靈籠", "Ling Cage", "Ling Long", "Spirit Cage", "Incarnation"]),
        .init(title: "鬼灭之刃", tags: [969, 971], aliases: ["鬼滅之刃", "鬼灭", "Demon Slayer", "Kimetsu no Yaiba"]),
        .init(title: "Fate", tags: [27, 28, 622, 4049, 2714],
              aliases: ["fade", "命运之夜", "命運之夜", "Fate Stay Night", "Fate Grand Order", "FGO"]),
        .init(title: "咒术回战", tags: [2309], aliases: ["咒術迴戰", "咒术", "Jujutsu Kaisen"]),
        .init(title: "海贼王", tags: [2353, 6130, 6137], aliases: ["海賊王", "航海王", "One Piece"]),
        .init(title: "进击的巨人", tags: [2065], aliases: ["進擊的巨人", "Attack on Titan", "Shingeki no Kyojin"]),
        .init(title: "电锯人", tags: [2470], aliases: ["鏈鋸人", "链锯人", "Chainsaw Man"]),
        .init(title: "葬送的芙莉莲", tags: [5530, 5456], aliases: ["葬送的芙莉蓮", "芙莉莲", "芙莉蓮", "Frieren"]),
        .init(title: "新世纪福音战士", tags: [2420, 2629, 2630], aliases: ["新世紀福音戰士", "EVA", "Evangelion"]),
        .init(title: "孤独摇滚", tags: [5269, 4831], aliases: ["孤獨搖滾", "Bocchi the Rock"]),
        .init(title: "间谍过家家", tags: [4559], aliases: ["間諜過家家", "间谍家家酒", "Spy x Family", "Spy Family"]),
    ]

    static let searchable = popular + [.init(title: "火影忍者", tags: [914], aliases: ["火影", "Naruto"])]
}

struct AnimeQuery: Equatable, Sendable {
    let series: AnimeSeries?
    let keywords: String

    static let suggestions = ["持剑", "月夜", "龙", "原神", "鸣潮", "星穹铁道"]
    private static let translations = [
        "持剑": "sword", "月夜": "moon", "龙": "dragon", "国风": "chinese",
        "原神": "genshin", "鸣潮": "wuthering waves", "星穹铁道": "honkai star rail",
        "崩坏": "honkai", "绝区零": "zenless zone zero", "初音未来": "hatsune miku",
        "炭治郎": "tanjiro", "祢豆子": "nezuko", "善逸": "zenitsu", "白月魁": "bai yuekui",
        "五条悟": "gojo", "宿傩": "sukuna",
    ]
    private static let seriesNames = AnimeSeries.searchable.flatMap { series in
        ([series.title] + series.aliases).map { (name: normalize($0), series: series) }
    }.sorted { $0.name.count > $1.name.count }

    init(_ input: String) {
        let text = Self.normalize(input)
        let seriesName = Self.seriesNames.first { text == $0.name || text.hasPrefix($0.name + " ") }
        series = seriesName?.series
        let remainder = seriesName.map { text.dropFirst($0.name.count) } ?? text[...]
        keywords = remainder.split(separator: " ").map { Self.translations[String($0)] ?? String($0) }.joined(separator: " ")
    }

    func matches(_ video: AnimeVideo) -> Bool {
        let searchable = Self.normalize(video.title + " " + video.sourceURL.lastPathComponent)
        if let series {
            let hasSeries = video.tags.map { !Set(series.tags).isDisjoint(with: $0) } ??
                ([series.title] + series.aliases).contains { searchable.contains(Self.normalize($0)) }
            if !hasSeries || !acceptsSeriesTitle(video.title) { return false }
        }
        return keywords.split(separator: " ").allSatisfy { searchable.contains($0) }
    }

    func acceptsSeriesTitle(_ title: String) -> Bool {
        guard let markers = series?.titleMarkers, !markers.isEmpty else { return true }
        let normalized = Self.normalize(title)
        return markers.contains { normalized.contains($0) }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}

enum AnimeCatalog {
    private static let host = "livewallpapers4free.com"
    private static let endpoint = URL(string: "https://livewallpapers4free.com/wp-json/wp/v2/posts")!
    private static let pageSize = 24
    private static let previewPattern = try! NSRegularExpression(pattern: #"(?i)<source\b[^>]*\bsrc\s*=\s*[\"']([^\"']+)[\"']"#)
    private static let thumbnailPattern = try! NSRegularExpression(pattern: #"(?i)<video\b[^>]*\bposter\s*=\s*[\"']([^\"']+)[\"']"#)
    private static let downloadPattern = try! NSRegularExpression(pattern: #"(?is)<a\b[^>]*\bhref\s*=\s*[\"'](https://livewallpapers4free\.com/download/[0-9]+/?)[\"'][^>]*>(.*?)</a>"#)
    private static let entityPattern = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt|nbsp|times|ndash|mdash|rsquo|lsquo);"#)

    struct Page: Sendable {
        let items: [AnimeVideo]
        let total: Int
        let next: Int?
    }

    private struct Post: Decodable {
        struct Rendered: Decodable { let rendered: String }
        struct Embedded: Decodable {
            struct Image: Decodable {
                struct Size: Decodable {
                    let url: URL?
                    enum CodingKeys: String, CodingKey { case url = "source_url" }
                }
                struct Details: Decodable { let sizes: [String: Size]? }
                let details: Details?
                enum CodingKeys: String, CodingKey { case details = "media_details" }
            }
            let images: [Image]?
            enum CodingKeys: String, CodingKey { case images = "wp:featuredmedia" }
        }
        let id: Int
        let title: Rendered
        let link: URL
        let content: Rendered
        let categories: [Int]
        let tags: [Int]?
        let embedded: Embedded?

        enum CodingKeys: String, CodingKey {
            case id, title, link, content, categories, tags
            case embedded = "_embedded"
        }
    }

    static func fetch(query: AnimeQuery, page: Int, session: URLSession = .shared) async throws -> Page {
        var address = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        var parameters = [URLQueryItem(name: "categories[terms]", value: "4,70"),
                          URLQueryItem(name: "categories[operator]", value: "AND"),
                          URLQueryItem(name: "_fields", value: "id,title,link,content,categories,tags,_links,_embedded"),
                          URLQueryItem(name: "_embed", value: "wp:featuredmedia"),
                          URLQueryItem(name: "per_page", value: String(pageSize)),
                          URLQueryItem(name: "page", value: String(page))]
        if let series = query.series {
            parameters.append(URLQueryItem(name: "tags", value: series.tags.map(String.init).joined(separator: ",")))
        }
        if !query.keywords.isEmpty { parameters.append(URLQueryItem(name: "search", value: query.keywords)) }
        address.queryItems = parameters
        let request = URLRequest(url: address.url!, timeoutInterval: 25)
        let (data, rawResponse) = try await session.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse, response.statusCode == 200,
              response.url?.scheme == "https", response.url?.host == host else { throw URLError(.badServerResponse) }
        let posts = try JSONDecoder().decode([Post].self, from: data)
        let items = posts.compactMap(makeVideo).filter { query.acceptsSeriesTitle($0.title) }
        let total = response.value(forHTTPHeaderField: "X-WP-Total").flatMap(Int.init) ?? items.count
        let pages = response.value(forHTTPHeaderField: "X-WP-TotalPages").flatMap(Int.init) ?? page
        return Page(items: items, total: total, next: page < pages ? page + 1 : nil)
    }

    private static func makeVideo(_ post: Post) -> AnimeVideo? {
        let html = post.content.rendered
        let text = html as NSString
        let fullRange = NSRange(location: 0, length: text.length)
        let downloads = downloadPattern.matches(in: html, range: fullRange)
        let fourK = downloads.enumerated().first { index, match in
            let name = decodeEntities(text.substring(with: match.range(at: 2)))
            guard name.range(of: #"\.mp4\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
            if name.range(of: #"(?:^|[^0-9a-z])4k(?:[^0-9a-z]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
            let previousEnd = index > 0 ? NSMaxRange(downloads[index - 1].range) : 0
            let start = max(previousEnd, match.range.location - 350)
            let heading = decodeEntities(text.substring(with: NSRange(location: start, length: match.range.location - start)))
            return heading.range(of: #"3840\s*[x×]\s*2160"#, options: [.regularExpression, .caseInsensitive]) != nil
        }?.element

        guard post.categories.contains(4), post.categories.contains(70),
              post.link.scheme == "https", post.link.host == host,
              let fourK, let downloadURL = URL(string: text.substring(with: fourK.range(at: 1))),
              let previewURL = sourceURL(in: html, pattern: previewPattern, extensions: ["mp4"]) else { return nil }
        let title = decodeEntities(post.title.rendered).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]
        let poster = sourceURL(in: html, pattern: thumbnailPattern, extensions: imageExtensions)
        let sizes = post.embedded?.images?.first?.details?.sizes
        let thumbnail = ["medium", "medium_large", "thumbnail"].compactMap { sizes?[$0]?.url }
            .first { isMediaURL($0, extensions: imageExtensions) }
        return AnimeVideo(id: post.id, title: title, sourceURL: post.link, previewURL: previewURL,
                          downloadURL: downloadURL, thumbnailURL: thumbnail ?? poster,
                          fallbackThumbnailURL: thumbnail == nil ? nil : poster, tags: post.tags)
    }

    private static func sourceURL(in html: String, pattern: NSRegularExpression, extensions: Set<String>) -> URL? {
        let input = html as NSString
        for match in pattern.matches(in: html, range: NSRange(location: 0, length: input.length)) {
            let value = decodeEntities(input.substring(with: match.range(at: 1)))
            guard let url = URL(string: value), isMediaURL(url, extensions: extensions) else { continue }
            return url
        }
        return nil
    }

    private static func isMediaURL(_ url: URL, extensions: Set<String>) -> Bool {
        url.scheme == "https" && url.host == host && url.path.hasPrefix("/wp-content/uploads/") &&
            extensions.contains(url.pathExtension.lowercased())
    }

    private static func decodeEntities(_ text: String) -> String {
        let input = text as NSString
        let output = NSMutableString(string: text)
        let entities = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ", "times": "×",
                        "ndash": "–", "mdash": "—", "rsquo": "’", "lsquo": "‘"]
        for match in entityPattern.matches(in: text, range: NSRange(location: 0, length: input.length)).reversed() {
            let entity = input.substring(with: match.range(at: 1))
            if let replacement = entities[entity] {
                output.replaceCharacters(in: match.range, with: replacement)
            } else if let number = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16) : UInt32(entity.dropFirst()),
                      let scalar = UnicodeScalar(number) {
                output.replaceCharacters(in: match.range, with: String(scalar))
            }
        }
        return output as String
    }
}

@MainActor
final class AnimeLibrary: ObservableObject {
    struct Results {
        let query: AnimeQuery
        var items: [AnimeVideo]
        var total: Int
        var nextPage: Int?
    }

    @Published private(set) var results: Results?
    @Published private(set) var favorites: [AnimeVideo]
    @Published private(set) var isLoading = false
    @Published private(set) var failed = false
    private(set) var requestedQuery: AnimeQuery?
    private var generation = UUID()

    init() {
        let data = UserDefaults.standard.data(forKey: "animeFavorites") ?? Data()
        favorites = (try? JSONDecoder().decode([AnimeVideo].self, from: data)) ?? []
    }

    func open(_ query: AnimeQuery) async {
        guard !Task.isCancelled else { return }
        if results?.query == query {
            if requestedQuery != query {
                generation = UUID()
                requestedQuery = query
                failed = false
                isLoading = false
            }
            return
        }
        generation = UUID()
        requestedQuery = query
        await load(page: 1, query: query)
    }

    func loadMore(_ query: AnimeQuery) async {
        guard !isLoading, requestedQuery == query, results?.query == query, let page = results?.nextPage else { return }
        await load(page: page, query: query)
    }

    private func load(page: Int, query: AnimeQuery) async {
        let request = generation
        isLoading = true
        failed = false
        defer { if generation == request { isLoading = false } }
        do {
            let result = try await AnimeCatalog.fetch(query: query, page: page)
            try Task.checkCancellation()
            guard generation == request else { return }
            var items = page == 1 ? [] : results?.items ?? []
            var seen = Set(items.map(\.id))
            items.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
            results = Results(query: query, items: items, total: result.total, nextPage: result.next)
        } catch {
            if generation == request && !Task.isCancelled { failed = true }
        }
    }

    func isFavorite(_ item: AnimeVideo) -> Bool { favorites.contains { $0.id == item.id } }

    func toggleFavorite(_ item: AnimeVideo) {
        if isFavorite(item) { favorites.removeAll { $0.id == item.id } }
        else { favorites.insert(item, at: 0) }
        if let data = try? JSONEncoder().encode(favorites) { UserDefaults.standard.set(data, forKey: "animeFavorites") }
    }
}
