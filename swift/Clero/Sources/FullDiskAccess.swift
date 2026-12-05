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
        NotificationCenter.default.post(name: .cleroQuitRequested, object: nil)
    }
}
