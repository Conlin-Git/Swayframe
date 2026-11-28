import AppKit
import AVFoundation

@main
struct WallpaperAgentMain {
    @MainActor static func main() {
        guard CommandLine.arguments.count == 2 else { return }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let store = WallpaperSessionStore(directory: directory)
        guard let lease = store.acquireAgentLock() else { return }
        defer { close(lease) }
        guard store.current() != nil else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = DesktopAgent(store: store)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class DesktopAgent: NSObject, NSApplicationDelegate {
    private let store: WallpaperSessionStore
    private var session: WallpaperSession?
    private var playback: [DesktopPlayback] = []
    private var timer: Timer?
    private var missingApplicationSince: Date?
    private var emptyStateSince: Date?
    private var displaysAwake = true

    init(store: WallpaperSessionStore) { self.store = store }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displaysDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        removeSurfaces()
    }

    private func reload() {
        let now = Date()
        guard let desired = store.current() else {
            if session != nil {
                session = nil
                removeSurfaces()
            }
            let firstEmpty = emptyStateSince ?? now
            emptyStateSince = firstEmpty
            if now.timeIntervalSince(firstEmpty) >= 1.5 { NSApp.terminate(nil) }
            return
        }
        emptyStateSince = nil
        guard FileManager.default.fileExists(atPath: desired.application.path) else {
            let firstMissing = missingApplicationSince ?? now
            missingApplicationSince = firstMissing
            if now.timeIntervalSince(firstMissing) >= 4 {
                try? store.clear()
                NSApp.terminate(nil)
            }
            return
        }
        missingApplicationSince = nil
        guard FileManager.default.fileExists(atPath: desired.file.path) else {
            removeSurfaces()
            session = nil
            return
        }
        guard desired != session else { return }
        let needsNewSurfaces = session?.file != desired.file || session?.size != desired.size
        session = desired
        if needsNewSurfaces {
            rebuild()
        } else {
            playback.forEach { $0.setFraming(desired.framing) }
            syncPlayback()
        }
    }

    @objc private func rebuild() {
        removeSurfaces()
        guard let session else { return }
        let asset = AVURLAsset(url: session.file)
        playback = NSScreen.screens.map {
            DesktopPlayback(screen: $0, asset: asset, videoSize: session.size, framing: session.framing)
        }
        playback.forEach { $0.window.orderFrontRegardless() }
        syncPlayback()
    }

    private func removeSurfaces() {
        playback.forEach { $0.close() }
        playback.removeAll()
    }

    private func syncPlayback() {
        let plays = displaysAwake && session?.paused == false
        for surface in playback {
            if plays { surface.player.play() }
            else { surface.player.pause() }
        }
    }

    @objc private func displaysDidSleep() {
        displaysAwake = false
        syncPlayback()
    }

    @objc private func displaysDidWake() {
        displaysAwake = true
        syncPlayback()
    }
}
