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
    @State var selection: WallpaperSettingsSection = .general
    @State private var startup = SMAppService.mainApp.status
    @State private var failure: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                ForEach(WallpaperSettingsSection.allCases) { item in
                    Button { selection = item } label: {
                        Label(item.rawValue, systemImage: item.icon)
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 13, weight: selection == item ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).frame(height: 34)
                            .background(selection == item ? panelAccent.opacity(0.15) : .clear, in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(selection == item ? panelAccent : Color.secondary)
                    .accessibilityAddTraits(selection == item ? .isSelected : [])
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 151)
            .background(.white.opacity(0.025))
            Rectangle().fill(panelSeparator).frame(width: 1)
            ScrollView {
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
    }

    private var general: some View {
        settingsPage("通用") {
            Toggle("登录时启动 Swayframe", isOn: Binding(
                get: { startup == .enabled || startup == .requiresApproval },
                set: setLaunchAtLogin
            ))
            .toggleStyle(.switch)
            if startup == .requiresApproval {
                Text("请在 macOS 系统设置中允许 Swayframe 作为登录项。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button("打开系统登录项…", action: SMAppService.openSystemSettingsLoginItems)
        }
    }

    private var storage: some View {
        settingsPage("下载保存目录") {
            Text(app.downloadDirectory.path)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.white.opacity(0.06), in: .rect(cornerRadius: 8))
            Text("此目录用于之后下载的壁纸。此前下载的文件仍在原目录。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("选择文件夹…", action: chooseDirectory)
                Button("打开目录", action: openDirectory)
                Button("恢复默认目录") { app.changeDownloadDirectory(to: WallpaperApp.defaultDownloadDirectory) }
            }
        }
    }

    private var account: some View {
        settingsPage("账号") {
            HStack {
                Button("登录") {}
                Button("注册") {}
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

    private func openDirectory() {
        do {
            try FileManager.default.createDirectory(at: app.downloadDirectory, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(app.downloadDirectory) { failure = "无法打开下载目录。" }
        } catch {
            failure = error.localizedDescription
        }
    }
}
