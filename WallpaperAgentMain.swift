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
    private var playback: [CGDirectDisplayID: DesktopPlayback] = [:]
    private var timer: Timer?
    private var missingApplicationSince: Date?
    private var emptyStateSince: Date?
    private var displaysAwake = true

    init(store: WallpaperSessionStore) { self.store = store }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(updateScreens),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displaysDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(updateMenuBackdrops), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
                self?.updateMenuBackdrops()
            }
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
            removeSurfaces()
            updateScreens()
        } else {
            playback.values.forEach { $0.setFraming(desired.framing) }
            syncPlayback()
        }
    }

    @objc private func updateScreens() {
        guard let session else { return }
        var disconnected = Set(playback.keys)
        var added: [DesktopPlayback] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let id = number.uint32Value
            disconnected.remove(id)
            if let surface = playback[id] {
                surface.updateLayout(screen: screen, displayID: id)
            } else {
                let surface = DesktopPlayback(screen: screen, displayID: id, asset: AVURLAsset(url: session.file),
                                              videoSize: session.size, framing: session.framing)
                playback[id] = surface
                added.append(surface)
            }
        }
        for id in disconnected {
            playback.removeValue(forKey: id)?.close()
        }
        updateMenuBackdrops()
        for surface in added {
            surface.show()
            if displaysAwake && !session.paused { surface.player.play() }
        }
    }

    // Stage the video immediately below the visible system menu before Show Desktop
    // starts. Finder activation and Dock's transition window can both arrive too late.
    @objc private func updateMenuBackdrops() {
        guard displaysAwake, !playback.isEmpty,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return }
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        let bars = windows.compactMap { row -> CGRect? in
            guard row[kCGWindowLayer as String] as? Int == menuLevel,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        playback.values.forEach { $0.updateMenuBackdrop(visibleBars: bars) }
    }

    private func removeSurfaces() {
        playback.values.forEach { $0.close() }
        playback.removeAll()
    }

    private func syncPlayback() {
        let plays = displaysAwake && session?.paused == false
        for surface in playback.values {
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
