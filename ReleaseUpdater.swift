import AppKit
import Foundation

struct ReleaseVersion: Comparable {
    let parts: [Int]

    init?(_ value: String) {
        let value = value.hasPrefix("v") ? String(value.dropFirst()) : value
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        let parts = fields.compactMap { Int($0) }
        guard fields.count == 3, parts.count == 3, parts.allSatisfy({ $0 >= 0 }),
              zip(parts, fields).allSatisfy({ String($0.0) == $0.1 }) else { return nil }
        self.parts = parts
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
    var label: String { parts.map(String.init).joined(separator: ".") }
}

struct GitHubRelease: Decodable {
    struct Asset: Decodable { let name: String }
    let tagName: String
    let assets: [Asset]

    static func latest(repo: String, session: URLSession = .shared) async throws -> Self {
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Swayframe", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError.releaseUnavailable
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Self.self, from: data)
    }
}

enum UpdateError: LocalizedError {
    case releaseUnavailable
    case invalidRelease

    var errorDescription: String? {
        switch self {
        case .releaseUnavailable: "暂时无法读取发布记录。请检查网络，或直接打开发布页查看。"
        case .invalidRelease: "GitHub 最新发布缺少有效的版本号或 DMG 安装包。"
        }
    }
}

@MainActor
final class ReleaseUpdater: ObservableObject {
    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let releasePage: URL?
    }

    static let repository = "Conlin-Git/Swayframe"
    static let repositoryPage = URL(string: "https://github.com/\(repository)")!
    static let releasesPage = repositoryPage.appendingPathComponent("releases")
    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"

    @Published private(set) var isChecking = false
    @Published private(set) var downloadURL: URL?
    @Published private(set) var downloading = false
    @Published var notice: Notice?

    func check() {
        guard !isChecking, !downloading else { return }
        downloadURL = nil
        isChecking = true
        Task {
            defer { isChecking = false }
            do {
                let release = try await GitHubRelease.latest(repo: Self.repository)
                guard let current = ReleaseVersion(Self.currentVersion), let latest = ReleaseVersion(release.tagName),
                      release.assets.contains(where: { $0.name.lowercased().hasSuffix(".dmg") }) else {
                    throw UpdateError.invalidRelease
                }
                if current < latest {
                    #if arch(arm64)
                    let architecture = "arm64"
                    #else
                    let architecture = "x86_64"
                    #endif
                    let name = "Swayframe-\(latest.label)-\(architecture).dmg"
                    if release.assets.contains(where: { $0.name == name }),
                       release.assets.contains(where: { $0.name == name + ".sig" }) {
                        downloadURL = Self.releasesPage.appendingPathComponent("download/\(release.tagName)/\(name)")
                    }
                    notice = Notice(title: "发现新版本 \(latest.label)",
                                    message: downloadURL == nil ? "发布页尚未提供适用于本机的签名安装包。" : "验证通过后将在访达中显示安装包。",
                                    releasePage: Self.releasesPage.appendingPathComponent("tag/\(release.tagName)"))
                } else {
                    notice = Notice(title: "已是最新版本", message: "当前版本 \(current.label)", releasePage: nil)
                }
            } catch {
                notice = Notice(title: "暂时无法检查更新", message: error.localizedDescription, releasePage: Self.releasesPage)
            }
        }
    }

    func downloadVerified() {
        guard let url = downloadURL, !isChecking, !downloading else { return }
        downloading = true
        Task {
            defer { downloading = false }
            do {
                let (file, response) = try await URLSession.shared.download(from: url)
                defer { try? FileManager.default.removeItem(at: file) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.releaseUnavailable }
                try await UpdateSignature.verify(file, from: url)
                let image = file.appendingPathExtension("dmg")
                try FileManager.default.moveItem(at: file, to: image)
                defer { try? FileManager.default.removeItem(at: image) }
                try UpdateSignature.verifyDiskImage(image)
                let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: image, to: destination)
                downloadURL = nil
                notice = Notice(title: "签名校验通过，请打开安装包更新", message: "", releasePage: nil)
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                notice = Notice(title: "下载或校验失败", message: error.localizedDescription, releasePage: Self.releasesPage)
            }
        }
    }
}
