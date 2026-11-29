import AppKit
import ServiceManagement
import SwiftUI

enum WallpaperSettingsSection: String, CaseIterable, Identifiable {
    case general = "通用"
    case storage = "存储"
    case account = "账号"
    case about = "关于"

    var id: Self { self }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .storage: "externaldrive"
        case .account: "person.crop.circle"
        case .about: "info.circle"
        }
    }
}

struct WallpaperSettingsView: View {
    @ObservedObject var app: WallpaperApp
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var selection: WallpaperSettingsSection = .general
    @State private var startup = SMAppService.mainApp.status
    @State private var failure: String?
    @State private var confirmsCacheClear = false
    @State private var cacheCleared = false
    @State private var previewUsage: PreviewStorageUsage?
    @State private var isReadingUsage = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(WallpaperSettingsSection.allCases) { item in
                    Button { selection = item } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .labelStyle(CenteredIconLabelStyle(iconWidth: 18))
                            .font(.system(size: 13, weight: selection == item ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).frame(height: 34)
                            .background(selection == item ? panelAccent.opacity(0.15) : .clear, in: .rect(cornerRadius: 7))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selection == item)
                            .contentShape(.rect)
                    }
                    .buttonStyle(SurfaceButtonStyle(radius: 7))
                    .foregroundStyle(selection == item ? panelAccent : Color.secondary)
                    .accessibilityAddTraits(selection == item ? .isSelected : [])
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 151)
            .background(Color.primary.opacity(0.025))
            Rectangle().fill(panelSeparator).frame(width: 1)
            SlimScrollView {
                switch selection {
                case .general: general
                case .storage: storage
                case .account: account
                case .about: AboutWallpaperView(updater: app.updater)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(panelBackground)
        .tint(panelAccent)
        .onAppear { startup = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            startup = SMAppService.mainApp.status
        }
        .alert("未能完成设置", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("好", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
        .confirmationDialog("清除预览缓存？", isPresented: $confirmsCacheClear, titleVisibility: .visible) {
            Button("清除缓存", role: .destructive) { clearCache() }
        } message: {
            Text("下次预览会重新加载视频和缩略图。已下载的壁纸、导入的视频和收藏会保留。")
        }
    }

    private var general: some View {
        settingsPage("通用") {
            Toggle("开机自启动", isOn: Binding(
                get: { startup == .enabled || startup == .requiresApproval },
                set: setLaunchAtLogin
            ))
            .actionPointer()
            .toggleStyle(.switch)
            Text("登录 macOS 后启动 Swayframe。")
                .font(.callout).foregroundStyle(.secondary)
            if startup == .requiresApproval {
                Text("请在 macOS 系统设置中允许 Swayframe 作为登录项。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button("打开系统登录项…", action: SMAppService.openSystemSettingsLoginItems)
                .actionPointer()
            Divider()
            Button("恢复系统壁纸", action: app.restoreSystemWallpaper)
                .actionPointer()
                .disabled(!app.canRestoreSystemWallpaper)
            Divider()
            Text("屏幕保护程序").font(.headline)
            Text("选择 Swayframe 后，屏保将静音循环播放当前桌面视频，并跟随壁纸切换。")
                .font(.callout).foregroundStyle(.secondary)
            Button("安装并选择屏幕保护程序…") {
                Task {
                    do { try await app.configureScreenSaver() }
                    catch { failure = error.localizedDescription }
                }
            }
            .actionPointer()
        }
    }

    private var storage: some View {
        settingsPage("下载保存目录") {
            Text(app.downloadDirectory.path)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            Text("此目录用于之后下载的壁纸。此前下载的文件仍在原目录。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("选择文件夹…", action: chooseDirectory)
                    .actionPointer()
                Button("打开目录", action: openDirectory)
                    .actionPointer()
                Button("恢复默认目录") { app.changeDownloadDirectory(to: WallpaperApp.defaultDownloadDirectory) }
                    .actionPointer()
            }
            Divider().padding(.vertical, 4)
            Text("预览缓存").font(.headline)
            Text("复用缓存的视频和缩略图，减少下次打开预览时的等待。")
                .font(.callout).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("缓存占用（磁盘）")
                    Text(previewUsage.map { PreviewStorageUsage.format($0.cacheBytes) } ?? "—")
                }
                GridRow {
                    Text("应用内存")
                    Text(previewUsage?.memoryBytes.map(PreviewStorageUsage.format) ?? "—")
                }
            }
            .font(.callout)
            .monospacedDigit()
            HStack {
                Button("清除缓存…") {
                    confirmsCacheClear = true
                }
                .actionPointer()
                .disabled(isReadingUsage)
                if isReadingUsage {
                    ProgressView().controlSize(.small).accessibilityLabel("正在计算占用")
                    Text("正在计算…").font(.caption).foregroundStyle(.secondary)
                } else if cacheCleared {
                    Text("已清除").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task { await measureStorage() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let window = notification.object as? NSWindow,
                  window.contentViewController is NSHostingController<Self> else { return }
            Task { await measureStorage() }
        }
    }

    private var account: some View {
        settingsPage("账号") {
            HStack {
                Button("登录") {}
                    .actionPointer()
                Button("注册") {}
                    .actionPointer()
            }
            .disabled(true)
            Text("账号服务尚未开放。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func settingsPage<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            if SMAppService.mainApp.status != .requiresApproval { failure = error.localizedDescription }
        }
        startup = SMAppService.mainApp.status
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择壁纸下载目录"
        panel.prompt = "选择目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.fileExists(atPath: app.downloadDirectory.path)
            ? app.downloadDirectory : .downloadsDirectory
        panel.begin { response in
            guard response == .OK, let directory = panel.url else { return }
            guard FileManager.default.isWritableFile(atPath: directory.path) else {
                failure = "这个文件夹不可写。请选择其他目录。"
                return
            }
            app.changeDownloadDirectory(to: directory)
        }
    }

    private func measureStorage() async {
        guard !isReadingUsage, !confirmsCacheClear else { return }
        isReadingUsage = true
        defer { isReadingUsage = false }
        previewUsage = try? await app.previewStorageUsage()
        if previewUsage?.cacheBytes != 0 { cacheCleared = false }
    }

    private func clearCache() {
        isReadingUsage = true
        cacheCleared = false
        Task {
            let showProgressUntil = ContinuousClock.now + .milliseconds(300)
            defer { isReadingUsage = false }
            do {
                let usage = try await app.clearPreviewCache()
                try? await ContinuousClock().sleep(until: showProgressUntil)
                previewUsage = usage
                cacheCleared = true
            } catch {
                let usage = try? await app.previewStorageUsage()
                try? await ContinuousClock().sleep(until: showProgressUntil)
                previewUsage = usage
                failure = error.localizedDescription
            }
        }
    }

    private func openDirectory() {
        do {
            try FileManager.default.createDirectory(at: app.downloadDirectory, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(app.downloadDirectory) { failure = "无法打开下载目录。" }
        } catch {
            failure = error.localizedDescription
        }
    }
}
