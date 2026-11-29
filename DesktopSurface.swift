import AppKit
import AVFoundation

@MainActor
private final class WallpaperWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(frame: CGRect, level: Int, content: NSView) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        self.level = NSWindow.Level(rawValue: level)
        backgroundColor = .black
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        contentView = content
        setFrame(frame, display: false)
    }
}

@MainActor
final class DesktopPlayback {
    let player = AVQueuePlayer()
    let looper: AVPlayerLooper
    private var displayBounds: CGRect
    private let window: WallpaperWindow
    private let menuBackdrop: WallpaperWindow
    private let playerView: WallpaperPlayerView
    private let menuVideo: WallpaperPlayerView

    init(screen: NSScreen, displayID: CGDirectDisplayID, asset: AVURLAsset, videoSize: CGSize, framing: WallpaperFraming) {
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
        let frame = screen.frame
        displayBounds = CGDisplayBounds(displayID)
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        playerView = WallpaperPlayerView(player: player, videoSize: videoSize, scale: screen.backingScaleFactor, framing: framing)
        window = WallpaperWindow(frame: frame, level: icons - 1, content: playerView)

        // WindowServer draws its menu backdrop one level above the desktop icons.
        // Cover only the menu strip, below all normal windows and the actual menu.
        let strip = Self.menuFrame(on: screen)
        let clip = NSView(frame: CGRect(origin: .zero, size: strip.size))
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        menuVideo = WallpaperPlayerView(player: player, videoSize: videoSize, scale: screen.backingScaleFactor, framing: framing)
        menuVideo.frame = frame.offsetBy(dx: -strip.minX, dy: -strip.minY)
        clip.addSubview(menuVideo)
        menuBackdrop = WallpaperWindow(frame: strip, level: icons + 2, content: clip)
    }

    private static func menuFrame(on screen: NSScreen) -> CGRect {
        let frame = screen.frame
        let height = min(frame.height, max(frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top, NSStatusBar.system.thickness))
        return CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    }

    func updateLayout(screen: NSScreen, displayID: CGDirectDisplayID) {
        displayBounds = CGDisplayBounds(displayID)
        let frame = screen.frame
        let strip = Self.menuFrame(on: screen)
        if window.frame != frame { window.setFrame(frame, display: false) }
        if menuBackdrop.frame != strip { menuBackdrop.setFrame(strip, display: false) }
        let videoFrame = frame.offsetBy(dx: -strip.minX, dy: -strip.minY)
        if menuVideo.frame != videoFrame { menuVideo.frame = videoFrame }
    }

    func show() {
        window.orderFrontRegardless()
        menuBackdrop.orderFrontRegardless()
    }

    func updateMenuBackdrop(visibleBars: [CGRect]) {
        let visible = visibleBars.contains { bar in
            abs(bar.minX - displayBounds.minX) <= 1 && abs(bar.minY - displayBounds.minY) <= 1 &&
            abs(bar.width - displayBounds.width) <= 1 && bar.height > 0 && abs(bar.height - menuBackdrop.frame.height) <= 2
        }
        let level = visible ? Int(CGWindowLevelForKey(.mainMenuWindow)) - 1
                             : Int(CGWindowLevelForKey(.desktopIconWindow)) + 2
        guard menuBackdrop.level.rawValue != level else { return }
        menuBackdrop.level = NSWindow.Level(rawValue: level)
    }

    func setFraming(_ framing: WallpaperFraming) {
        playerView.framing = framing
        menuVideo.framing = framing
    }

    func close() {
        player.pause()
        window.orderOut(nil)
        menuBackdrop.orderOut(nil)
    }
}
