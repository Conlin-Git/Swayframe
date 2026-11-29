import Foundation
import WebKit

// The external sites accept text searches for genres and dedicated archive requests for anime.
private extension LibraryCategory {
    var externalSearchTerm: String {
        switch self {
        case .abstract: "abstract"
        case .animals: "animal"
        case .cartoon: "cartoon"
        case .cgi: "3D"
        case .cyberpunk: "cyberpunk"
        case .fantasy: "fantasy"
        case .game: "game"
        case .girls: "girl"
        case .guys: "boy"
        case .landscape: "landscape"
        case .medieval: "medieval"
        case .memes: "meme"
        case .mmd: "MMD"
        case .music: "music"
        case .nature: "nature"
        case .pixelArt: "pixel art"
        case .relaxing: "relaxing"
        case .retro: "retro"
        case .sciFi: "sci-fi"
        case .sports: "sport"
        case .technology: "technology"
        case .television: "TV"
        case .vehicle: "car"
        case .local, .anime, .orbit, .deepSpace, .nightSky, .unspecified: ""
        }
    }
}

enum AnimeSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case catalog = "LiveWallpapers4Free"
    case moeWalls = "MoeWalls"
    case myLiveWallpapers = "MyLiveWallpapers"

    var id: Self { self }

    var host: String {
        switch self {
        case .catalog: "livewallpapers4free.com"
        case .moeWalls: "moewalls.com"
        case .myLiveWallpapers: "mylivewallpapers.com"
        }
    }

    func contains(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let actualHost = url.host?.lowercased() else { return false }
        return actualHost == host || actualHost.hasSuffix("." + host)
    }

    var idOffset: Int {
        switch self {
        case .catalog: 0
        case .moeWalls: 100_000_000
        case .myLiveWallpapers: 200_000_000
        }
    }

    func page(for query: AnimeQuery, number: Int) -> URL {
        var address = URLComponents()
        address.scheme = "https"
        address.host = host
        let suffix = number == 1 ? "" : "page/\(number)/"
        let search = [query.category?.externalSearchTerm ?? "", query.sourceText].filter { !$0.isEmpty }.joined(separator: " ")
        if search.isEmpty {
            address.path = "/category/anime/" + suffix
        } else {
            address.path = "/" + suffix
            address.queryItems = [URLQueryItem(name: "s", value: search)]
        }
        return address.url!
    }
}

struct ExternalMedia: Sendable {
    let preview: URL
    let download: URL?
    let headers: [String: String]
}

@MainActor
enum ExternalAnimeCatalog {
    private struct ListPage: Decodable {
        struct Item: Decodable {
            let id: Int
            let title: String
            let link: String
            let image: String?
        }
        let items: [Item]
        let hasNext: Bool
    }

    private struct MediaPage: Decodable {
        let preview: String
        let download: String?
        let agent: String
    }

    static func fetch(query: AnimeQuery, page: Int) async throws -> AnimeCatalog.Page {
        let source = query.source
        let url = source.page(for: query, number: page)
        let browser = open(url)
        let result: ListPage = try await read(browser, script: listingScript(source, animeOnly: query.category == .anime), source: source)
        let items: [AnimeVideo] = result.items.compactMap { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1..<100_000_000).contains(item.id), !title.isEmpty,
                  let link = URL(string: item.link), source.contains(link) else { return nil }
            let image = item.image.flatMap { URL(string: $0) }.flatMap { source.contains($0) ? $0 : nil }
            return AnimeVideo(id: source.idOffset + item.id, title: title, sourceURL: link,
                              previewURL: nil, downloadURL: nil, thumbnailURL: image, fallbackThumbnailURL: nil,
                              tags: nil, origin: source, catalogCategory: query.category ?? .unspecified)
        }
        return AnimeCatalog.Page(items: items, total: items.count, next: result.hasNext ? page + 1 : nil)
    }

    static func details(_ video: AnimeVideo) async throws -> ExternalMedia {
        let source = video.source
        guard source.contains(video.sourceURL) else { throw WallpaperError.sourceUnavailable }
        let browser = open(video.sourceURL)
        let result: MediaPage = try await read(browser, script: detailScript(source), source: source)
        guard let preview = URL(string: result.preview), source.contains(preview) else { throw WallpaperError.sourceUnavailable }
        let original = result.download.flatMap { URL(string: $0) }.flatMap { source.contains($0) ? $0 : nil }
        let cookies = await browser.configuration.websiteDataStore.httpCookieStore.allCookies()
        let allowed = cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return domain == source.host
        }
        var headers = HTTPCookie.requestHeaderFields(with: allowed)
        headers["Referer"] = video.sourceURL.absoluteString
        headers["User-Agent"] = result.agent
        return ExternalMedia(preview: preview, download: original, headers: headers)
    }

    static func cachedWebM(for video: AnimeVideo, in cache: URL, session: URLSession = .shared) async throws -> URL? {
        let path = video.cachedWallpaper(in: cache, preview: true).url
            .deletingPathExtension().appendingPathExtension("webm")
        let manager = FileManager.default
        if manager.fileExists(atPath: path.path) { return path }
        let media = try await details(video)
        guard media.preview.pathExtension.lowercased() == "webm" else { return nil }
        var request = URLRequest(url: media.preview, timeoutInterval: 20)
        for (name, value) in media.headers { request.setValue(value, forHTTPHeaderField: name) }
        let (temp, response) = try await session.download(for: request)
        defer { try? manager.removeItem(at: temp) }
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, video.source.contains(response.url),
              response.mimeType == "video/webm" else { throw WallpaperError.sourceUnavailable }
        try manager.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try manager.moveItem(at: temp, to: path) }
        catch CocoaError.fileWriteFileExists {}
        return path
    }

    private static func open(_ url: URL) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 680), configuration: configuration)
        view.load(URLRequest(url: url, timeoutInterval: 18))
        return view
    }

    private static func read<Value: Decodable>(_ view: WKWebView, script: String, source: AnimeSource) async throws -> Value {
        defer { view.stopLoading() }
        for _ in 0..<45 {
            try await Task.sleep(for: .milliseconds(300))
            guard source.contains(view.url) else { continue }
            if let json = try? await view.evaluateJavaScript(script) as? String,
               let value = try? JSONDecoder().decode(Value.self, from: Data(json.utf8)) {
                return value
            }
        }
        throw URLError(.cannotParseResponse)
    }

    private static func listingScript(_ source: AnimeSource, animeOnly: Bool) -> String {
        let categoryFilter = animeOnly ? "e.classList.contains('category-anime') && " : ""
        if source == .moeWalls {
            return #"""
            (() => {
              const entries = [...document.querySelectorAll('article.entry-tpl-grid.post')];
              if (document.querySelector('body.search-no-results, main .no-results')) return JSON.stringify({items: [], hasNext: false});
              if (!entries.length) return null;
              const items = entries.filter(e => \#(categoryFilter)e.classList.contains('resolutions-3840x2160'))
                .map(e => {
                  const a = e.querySelector('.entry-title a');
                  const img = e.querySelector('.entry-featured-media img');
                  return { id: Number(e.className.match(/\bpost-(\d+)\b/)?.[1] || 0),
                           title: a?.textContent?.trim() || "", link: a?.href || "",
                           image: img?.getAttribute('src') ? new URL(img.getAttribute('src'), location.href).href : null };
                });
              const next = !!document.querySelector('a.next, a[rel=next], a.g1-load-more-button[data-g1-next-page-url]');
              return JSON.stringify({items, hasNext: next});
            })()
            """#
        }
        return #"""
        (() => {
          const entries = [...document.querySelectorAll('a.post[id^="post-"]')];
          if (document.querySelector('body.search-no-results, .no-results')) return JSON.stringify({items: [], hasNext: false});
          if (!entries.length) return null;
          const items = entries.filter(e => \#(categoryFilter)e.classList.contains('category-4k-3840x2160'))
            .map(e => {
              const image = (e.style.backgroundImage || '').match(/^url\(["']?(.*?)["']?\)$/)?.[1];
              return { id: Number(e.id.slice(5)), title: e.querySelector('.archive-post-title')?.textContent?.trim() || "",
                       link: e.href || "", image: image ? new URL(image, location.href).href : null };
            });
          return JSON.stringify({items, hasNext: !!document.querySelector('a.next.page-numbers, a[rel=next]')});
        })()
        """#
    }

    private static func detailScript(_ source: AnimeSource) -> String {
        if source == .moeWalls {
            return #"""
            (() => {
              const media = document.querySelector('video source[src], .video-js source[src], video[src]');
              if (!media?.getAttribute('src')) return null;
              const code = document.querySelector('#moe-download')?.dataset.url;
              const download = code && /^[A-Za-z0-9%+_=-]+$/.test(code)
                 ? 'https://go.moewalls.com/download.php?video=' + code : null;
              return JSON.stringify({ preview: new URL(media.getAttribute('src'), location.href).href,
                                      download, agent: navigator.userAgent });
            })()
            """#
        }
        return #"""
        (() => {
          const media = document.querySelector('video source[src], video[src]');
          if (!media?.getAttribute('src')) return null;
          const link = [...document.querySelectorAll('a[data-downloadurl]')]
            .map(a => a.dataset.downloadurl).find(url => /\/download\/4k-/i.test(url));
          return JSON.stringify({ preview: new URL(media.getAttribute('src'), location.href).href,
                                  download: link ? new URL(link, location.href).href : null, agent: navigator.userAgent });
        })()
        """#
    }
}
