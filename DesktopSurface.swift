import AppKit
import AVFoundation

enum WallpaperFraming: String, Codable, CaseIterable, Identifiable, Sendable {
    case fit = "完整显示"
    case fill = "填满屏幕"
    case original = "原始像素"

    var id: Self { self }

    func scaleFactor(screenPixels: CGSize, videoPixels: CGSize) -> CGFloat {
        let horizontal = screenPixels.width / videoPixels.width
        let vertical = screenPixels.height / videoPixels.height
        return switch self {
        case .fit: min(horizontal, vertical)
        case .fill: max(horizontal, vertical)
        case .original: min(1, horizontal, vertical)
        }
    }

    func playerFrame(in bounds: CGRect, videoPixels: CGSize, backingScale: CGFloat) -> CGRect {
        guard self == .original else { return bounds }
        let screenPixels = CGSize(width: bounds.width * backingScale, height: bounds.height * backingScale)
        let factor = scaleFactor(screenPixels: screenPixels, videoPixels: videoPixels)
        let width = (videoPixels.width * factor).rounded(.down) / backingScale
        let height = (videoPixels.height * factor).rounded(.down) / backingScale
        let x = ((bounds.midX - width / 2) * backingScale).rounded() / backingScale
        let y = ((bounds.midY - height / 2) * backingScale).rounded() / backingScale
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor
private final class PlayerView: NSView {
    let videoLayer: AVPlayerLayer
    private let videoSize: CGSize
    private let initialScale: CGFloat
    var framing: WallpaperFraming { didSet { updateVideoGeometry() } }

    init(player: AVPlayer, videoSize: CGSize, scale: CGFloat, framing: WallpaperFraming) {
        videoLayer = AVPlayerLayer(player: player)
        self.videoSize = videoSize
        initialScale = scale
        self.framing = framing
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(videoLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        updateVideoGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateVideoGeometry()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateVideoGeometry()
    }

    private func updateVideoGeometry() {
        let scale = window?.backingScaleFactor ?? initialScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contentsScale = scale
        videoLayer.videoGravity = framing == .fill ? .resizeAspectFill : .resizeAspect
        videoLayer.frame = framing.playerFrame(in: bounds, videoPixels: videoSize, backingScale: scale)
        CATransaction.commit()
    }
}

@MainActor
final class DesktopPlayback {
    let window: NSWindow
    let player = AVQueuePlayer()
    let looper: AVPlayerLooper
    private let playerView: PlayerView

    init(screen: NSScreen, asset: AVURLAsset, videoSize: CGSize, framing: WallpaperFraming) {
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
        playerView = PlayerView(player: player, videoSize: videoSize, scale: screen.backingScaleFactor, framing: framing)

        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = playerView
    }

    func setFraming(_ framing: WallpaperFraming) {
        playerView.framing = framing
    }

    func close() {
        player.pause()
        window.orderOut(nil)
    }
}
