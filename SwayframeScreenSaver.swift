import AVFoundation
import ScreenSaver

@objc(SwayframeScreenSaverView)
final class SwayframeScreenSaverView: ScreenSaverView {
    private var media: ScreenSaverMedia?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var surface: WallpaperPlayerView?
    private let placeholder = NSTextField(labelWithString: "请先在 Swayframe 中设置壁纸")

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        placeholder.textColor = .white
        placeholder.alignment = .center
        placeholder.font = .systemFont(ofSize: 12)
        addSubview(placeholder)
        animationTimeInterval = 1
    }

    override func layout() {
        super.layout()
        surface?.frame = bounds
        placeholder.frame = NSRect(x: 0, y: bounds.midY - 10, width: bounds.width, height: 20)
    }

    override func startAnimation() {
        super.startAnimation()
        refresh()
    }

    override func animateOneFrame() { refresh() }

    private func refresh() {
        let directory = ScreenSaverMedia.directory
        guard let desired = ScreenSaverMedia.read(in: directory),
              FileManager.default.isReadableFile(atPath: directory.appendingPathComponent(desired.filename).path) else {
            if media != nil { unload() }
            return
        }
        if desired.filename == media?.filename && desired.size == media?.size {
            if media?.framing != desired.framing { surface?.framing = desired.framing }
            media = desired
            return
        }

        unload()
        let player = AVQueuePlayer()
        player.isMuted = true
        let item = AVPlayerItem(url: directory.appendingPathComponent(desired.filename))
        looper = AVPlayerLooper(player: player, templateItem: item)
        let surface = WallpaperPlayerView(player: player, videoSize: desired.size,
                                          scale: window?.backingScaleFactor ?? 1, framing: desired.framing)
        surface.frame = bounds
        addSubview(surface)
        self.surface = surface
        self.player = player
        media = desired
        placeholder.isHidden = true
        player.play()
    }

    private func unload() {
        player?.pause()
        looper?.disableLooping()
        surface?.removeFromSuperview()
        surface = nil
        looper = nil
        player = nil
        media = nil
        placeholder.isHidden = false
    }

    override func stopAnimation() {
        super.stopAnimation()
        unload()
    }
}
