import AppKit

@main
struct Main {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = WallpaperApp()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
