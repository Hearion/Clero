import AppKit
import SwiftUI

/// Full Disk Access cannot be requested with a system prompt the way the camera can. The only way in is the
/// user turning Clero on in System Settings, so the app detects the missing grant and walks them through it.
enum FullDiskAccess {
    /// Folders macOS only opens to apps with Full Disk Access. Reading any one of them proves the grant.
    /// No other app's container is probed: without the grant, macOS 14 and later answer that with a prompt
    /// about accessing data from other apps.
    private static let probes = [
        "/Library/Application Support/com.apple.TCC",
        "~/Library/Safari",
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
    @MainActor
    static func relaunch() {
        relaunchRequested = true
        if relaunchObservers.isEmpty {
            let center = NotificationCenter.default
            // The script only starts once Clero is really terminating: a quit can still be cancelled, and a
            // script started now would then reopen Clero after some unrelated quit hours later.
            relaunchObservers = [
                center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
                    MainActor.assumeIsolated { if relaunchRequested { reopenAfterExit() } }
                },
                center.addObserver(forName: .cleroQuitCancelled, object: nil, queue: nil) { _ in
                    MainActor.assumeIsolated { relaunchRequested = false }
                },
            ]
        }
        NotificationCenter.default.post(name: .cleroQuitRequested, object: nil)
    }

    @MainActor private static var relaunchRequested = false
    @MainActor private static var relaunchObservers: [NSObjectProtocol] = []

    private static func reopenAfterExit() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Opening the bundle while this process is still alive would only reactivate it, so wait for the pid.
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        task.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"",
                          Bundle.main.bundlePath, pid]
        try? task.run()
    }
}
