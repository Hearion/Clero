
// Compiled in the delegate's file by run-trash-assistant-recovery-test.sh.
private extension TrashAssistantDelegate {
    func verifyFailedReviewRecovery() async throws {
        preferences.watchesTrash = true
        refresh()
        guard let target = RemovalTarget(TrashAssistantFixture.trash.appendingPathComponent("RelayTarget.app")) else {
            throw TrashAssistantFixture.Failure("Cannot read the isolated HFS+ target")
        }
        try await TrashAssistantFixture.waitFor("the watcher to read the isolated HFS+ target") {
            self.watcher.canInspect(target)
        }
        let original = TrashAssistantFixture.root.appendingPathComponent("Original.app")
        offers = [TrashReviewOffer(input: .init(target: target, original: original),
                                   name: "Relay Target", bytes: 1, itemCount: 1)]
        reviewOffers()
        try await TrashAssistantFixture.waitFor("the unacknowledged request to fail") {
            self.handoffFailed && !self.handingOff && !self.isParentRunning() &&
                FileManager.default.fileExists(atPath: TrashAssistantFixture.explicitMarker.path)
        }
        guard offers.map(\.input.target) == [target], target.isCurrent else {
            throw TrashAssistantFixture.Failure("The failed request did not retain the reminder")
        }
        print("Unacknowledged Launch Services review retained the current target")

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let receiver = try await NSWorkspace.shared.openApplication(at: parentURL, configuration: configuration)
        defer { if !receiver.isTerminated { _ = receiver.terminate() } }
        try await TrashAssistantFixture.waitFor("the ordinary launch to receive the reminder and its original path") {
            (try? String(contentsOf: TrashAssistantFixture.ordinaryMarker, encoding: .utf8)) == original.path
        }
        guard target.isCurrent, offers.isEmpty else {
            throw TrashAssistantFixture.Failure("The target changed or the assistant still owns the reminder")
        }
        print("Ordinary launch received one reminder with its original path; the Trash target stayed in place")
    }
}

@MainActor
private final class RelayFixtureReceiver: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            let deadline = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < deadline {
                let requests = TrashAssistantHandoff.takeForwardedReminders(for: Bundle.main.bundleURL)
                if !requests.isEmpty {
                    let target = TrashAssistantFixture.trash.appendingPathComponent("RelayTarget.app")
                    let valid = requests.count == 1 && requests[0].target.url.path == target.path &&
                        TrashAssistantHandoff.takeForwardedReminders(for: Bundle.main.bundleURL).isEmpty
                    let result = valid ? requests[0].original?.path ?? "missing original path" : "unexpected request"
                    try? result.write(to: TrashAssistantFixture.ordinaryMarker, atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            NSApp.terminate(nil)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.count == 1, urls.allSatisfy(TrashAssistantHandoff.isPending) {
            try? "received".write(to: TrashAssistantFixture.explicitMarker, atomically: true, encoding: .utf8)
        }
        NSApp.terminate(nil)
    }
}

@main
enum TrashAssistantFixture {
    private static var isAssistant: Bool { Bundle.main.bundleURL.lastPathComponent == "Assistant.app" }
    static var root: URL {
        var url = Bundle.main.bundleURL
        for _ in 0..<(isAssistant ? 5 : 1) { url.deleteLastPathComponent() }
        return url.resolvingSymlinksInPath()
    }
    static var trash: URL { root.appendingPathComponent("volume/.Trashes/\(getuid())") }
    static var explicitMarker: URL { root.appendingPathComponent("explicit-received") }
    static var ordinaryMarker: URL { root.appendingPathComponent("ordinary-received") }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor
    static func waitFor(_ description: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate: NSApplicationDelegate
        if isAssistant {
            let assistant = TrashAssistantDelegate()
            delegate = assistant
            Task {
                do {
                    try await assistant.verifyFailedReviewRecovery()
                    exit(EXIT_SUCCESS)
                } catch {
                    print(error)
                    exit(EXIT_FAILURE)
                }
            }
        } else {
            delegate = RelayFixtureReceiver()
        }
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
