import AppKit
import SwiftUI

/// Full Disk Access cannot be requested with a system prompt the way the camera can. The only way in is the
/// user turning Clero on in System Settings, so the app detects the missing grant and walks them through it.
enum FullDiskAccess {
    /// Folders macOS only opens to apps with Full Disk Access. Reading any one of them proves the grant.
    private static let probes = [
        "/Library/Application Support/com.apple.TCC",
        "~/Library/Safari",
        "~/Library/Containers/com.apple.stocks",
        "~/.Trash",
    ].map { ($0 as NSString).expandingTildeInPath }

    static var isGranted: Bool {
        probes.contains { path in
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else { return false }
            close(descriptor)
            return true
        }
    }

    static func openSettings() {
        let addresses = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        ]
        for address in addresses {
            if let url = URL(string: address), NSWorkspace.shared.open(url) { return }
        }
    }

    /// Some grants only reach a process that starts after them, so offer a clean restart.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.8; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// Shown once per launch when Clero cannot read protected folders.
struct DiskAccessPrompt: View {
    @EnvironmentObject private var store: AppStore
    @State private var granted = FullDiskAccess.isGranted
    @State private var openedSettings = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                LinearGradient(colors: [Theme.detailWash, Theme.canvas], startPoint: .top, endPoint: .bottom)
                VStack(spacing: 14) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: cleroBrandIcon).resizable().frame(width: 72, height: 72)
                            .shadow(color: Theme.accent.opacity(0.25), radius: 14, y: 6)
                        Image(systemName: granted ? "checkmark.circle.fill" : "lock.circle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.white, granted ? Theme.success : Theme.accent)
                            .background(Circle().fill(Theme.canvas).padding(2))
                            .offset(x: 8, y: 6)
                    }
                    .accessibilityHidden(true)
                    VStack(spacing: 6) {
                        Text(granted ? "已获得访问权限" : "让 Clero 看到完整的磁盘")
                            .font(.system(size: 21, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Text(granted ? "重新扫描后，残留文件和废纸篓中的项目都能找全。"
                             : "应用留下的缓存、偏好设置和废纸篓里的项目，很多都在受保护的文件夹中。")
                            .font(.system(size: 13)).foregroundStyle(Theme.inkSecondary)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 40)
                }
                .padding(.top, 30).padding(.bottom, 22)
            }
            .frame(height: 230)

            if !granted {
                VStack(alignment: .leading, spacing: 0) {
                    step(1, "打开“完全磁盘访问权限”", "点下方按钮，系统设置会直接打开这一页。")
                    step(2, "打开 Clero 的开关", "列表里没有 Clero 时，点 + 号从“应用程序”中添加。")
                    step(3, "回到 Clero", "开关已打开但仍提示无权限时，在列表中先移除 Clero 再重新添加，然后重新打开 Clero。")
                }
                .padding(.horizontal, 34).padding(.vertical, 6)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if granted {
                    Spacer()
                    Button("稍后") { store.showDiskAccessPrompt = false }
                        .buttonStyle(WorkspaceButtonStyle(large: true))
                    Button("重新扫描") {
                        store.showDiskAccessPrompt = false
                        store.scan()
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true)).keyboardShortcut(.defaultAction)
                } else {
                    Button("暂不授权") { store.showDiskAccessPrompt = false }
                        .buttonStyle(.borderless).foregroundStyle(Theme.inkTertiary)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if openedSettings {
                        Button("重新打开 Clero") { FullDiskAccess.relaunch() }
                            .buttonStyle(WorkspaceButtonStyle(large: true))
                            .help("有些情况下，授权要在 Clero 重新启动后才生效。")
                    }
                    Button {
                        openedSettings = true
                        FullDiskAccess.openSettings()
                    } label: {
                        Label("打开系统设置", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true, large: true)).keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 520, height: granted ? 330 : 500)
        .background(Theme.canvas)
        .foregroundStyle(Theme.inkPrimary)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            withAnimation(.easeInOut(duration: 0.2)) { granted = FullDiskAccess.isGranted }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold)).monospacedDigit()
                .foregroundStyle(Theme.accentText)
                .frame(width: 24, height: 24)
                .background(Theme.accentSoft, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
    }
}
