import AppKit
import AVFoundation

@main
struct WallpaperAgentMain {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let path = arguments.first else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let store = WallpaperSessionStore(directory: directory)
        let lease: Int32
        if arguments.count == 2, arguments[1] == "--inherited-lock" {
            guard store.acceptsInheritedAgentLock(STDIN_FILENO) else { return }
            lease = STDIN_FILENO
        } else {
            guard arguments.count == 1, case let .acquired(descriptor) = try? store.acquireAgentLock() else { return }
            lease = descriptor
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = DesktopAgent(store: store, lease: lease)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class DesktopAgent: NSObject, NSApplicationDelegate {
    private let store: WallpaperSessionStore
    private var lease: Int32
    private var session: WallpaperSession?
    private var playback: [CGDirectDisplayID: DesktopPlayback] = [:]
    private var stateObservation: DispatchSourceFileSystemObject?
    private var sessionTimer: Timer?
    private var menuTimer: Timer?
    private var menuTransitionUntil: TimeInterval = 0
    private var missingApplication: (url: URL, deadline: TimeInterval)?
    private var emptyStateDeadline: TimeInterval?
    private var displaysAwake = CGDisplayIsAsleep(CGMainDisplayID()) == 0

    init(store: WallpaperSessionStore, lease: Int32) {
        self.store = store
        self.lease = lease
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(updateScreens),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(displaysDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(displaysDidWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(checkMenuDuringTransition), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(checkMenuDuringTransition), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        reload()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stateObservation?.cancel()
        sessionTimer?.invalidate()
        menuTimer?.invalidate()
        removeSurfaces()
        if lease >= 0 { close(lease) }
    }

    private func reload() {
        if stateObservation == nil {
            stateObservation = store.observeChanges { [weak self] events in
                guard let self else { return }
                if !events.intersection([.delete, .rename, .revoke]).isEmpty {
                    self.stateObservation?.cancel()
                    self.stateObservation = nil
                }
                self.reload()
            }
        }
        sessionTimer?.invalidate()
        let now = ProcessInfo.processInfo.systemUptime
        guard let desired = store.current() else {
            session = nil
            missingApplication = nil
            removeSurfaces()
            scheduleMenuCheck()
            let deadline = emptyStateDeadline ?? now + 1.5
            emptyStateDeadline = deadline
            if now >= deadline { finish(after: nil) }
            else { scheduleSessionCheck(after: deadline - now) }
            return
        }
        emptyStateDeadline = nil
        guard FileManager.default.fileExists(atPath: desired.application.path) else {
            let deadline: TimeInterval
            if let missingApplication, missingApplication.url == desired.application {
                deadline = missingApplication.deadline
            } else {
                deadline = now + 4
            }
            missingApplication = (desired.application, deadline)
            if now >= deadline {
                guard store.current() == desired else {
                    scheduleSessionCheck(after: 0.1)
                    return
                }
                try? store.clear()
                finish(after: desired)
            } else {
                scheduleSessionCheck(after: deadline - now)
            }
            return
        }
        missingApplication = nil
        guard FileManager.default.fileExists(atPath: desired.file.path) else {
            removeSurfaces()
            session = nil
            scheduleMenuCheck()
            if displaysAwake || stateObservation == nil { scheduleSessionCheck(after: 5) }
            return
        }
        if stateObservation == nil { scheduleSessionCheck(after: 2) }
        else if displaysAwake { scheduleSessionCheck(after: 60) }
        guard desired != session else { return }
        let needsNewSurfaces = session?.file != desired.file || session?.size != desired.size
        session = desired
        if needsNewSurfaces {
            removeSurfaces()
            updateScreens()
        } else {
            playback.values.forEach { $0.setFraming(desired.framing) }
            syncPlayback()
            scheduleMenuCheck()
        }
    }

    private func scheduleSessionCheck(after interval: TimeInterval) {
        sessionTimer = schedule(after: interval) { [weak self] in self?.reload() }
    }

    private func finish(after obsoleteSession: WallpaperSession?) {
        // A concurrent apply can reuse our lock until we release it. Recheck afterward.
        close(lease)
        lease = -1
        if let latest = store.current(), latest != obsoleteSession,
           case let .acquired(descriptor) = try? store.acquireAgentLock() {
            lease = descriptor
            reload()
        } else {
            NSApp.terminate(nil)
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
        checkMenuDuringTransition()
        for surface in added {
            surface.show()
            if displaysAwake && !session.paused { surface.player.play() }
        }
    }

    // Stage the video immediately below the visible system menu before Show Desktop
    // starts. Finder activation and Dock's transition window can both arrive too late.
    private func updateMenuBackdrops() {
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

    @objc private func checkMenuDuringTransition() {
        guard displaysAwake, !playback.isEmpty else { return }
        menuTransitionUntil = ProcessInfo.processInfo.systemUptime + 4
        updateMenuBackdrops()
        scheduleMenuCheck()
    }

    private func scheduleMenuCheck() {
        menuTimer?.invalidate()
        guard displaysAwake, !playback.isEmpty else { return }
        let transitioning = ProcessInfo.processInfo.systemUptime < menuTransitionUntil
        let interval: TimeInterval = transitioning ? 0.5 : (session?.paused == true ? 15 : 5)
        menuTimer = schedule(after: interval) { [weak self] in
            self?.updateMenuBackdrops()
            self?.scheduleMenuCheck()
        }
    }

    private func schedule(after interval: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        return timer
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
        scheduleMenuCheck()
        if session != nil, missingApplication == nil, stateObservation != nil { sessionTimer?.invalidate() }
    }

    @objc private func displaysDidWake() {
        displaysAwake = true
        reload()
        syncPlayback()
        checkMenuDuringTransition()
    }
}
