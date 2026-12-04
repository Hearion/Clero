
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

    func verifyLoginItemReview() async throws {
        guard Self.isAssistantBundle else { throw TrashAssistantFixture.Failure("Incorrect signed helper bundle") }
        try await TrashAssistantFixture.waitFor("an idle, monitoring login helper") {
            self.watching && !self.parentRunning && !self.isParentRunning()
        }
        try String(getpid()).write(to: TrashAssistantFixture.loginReady, atomically: true, encoding: .utf8)
        try await TrashAssistantFixture.waitFor("the new app's automatically detected reminder") {
            self.offers.count == 1 && self.offers[0].input.target.url.path == TrashAssistantFixture.loginTrashApp.path
                && self.offers[0].itemCount == 1
        }
        reviewOffers()
        try await TrashAssistantFixture.waitFor("the acknowledged review to clear the assistant reminder") {
            !self.handingOff && !self.handoffFailed && self.offers.isEmpty
                && FileManager.default.fileExists(atPath: TrashAssistantFixture.loginReceived.path)
        }
        let reviewed = try String(contentsOf: TrashAssistantFixture.loginReceived, encoding: .utf8)
        try reviewed.write(to: TrashAssistantFixture.loginReviewed, atomically: true, encoding: .utf8)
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
        if TrashAssistantFixture.verifiesLoginItem {
            do { try verifyLoginItemRequest(urls) }
            catch { TrashAssistantFixture.recordLoginFailure(error) }
            NSApp.terminate(nil)
            return
        }
        if urls.count == 1, urls.allSatisfy(TrashAssistantHandoff.isPending) {
            try? "received".write(to: TrashAssistantFixture.explicitMarker, atomically: true, encoding: .utf8)
        }
        NSApp.terminate(nil)
    }

    private func verifyLoginItemRequest(_ urls: [URL]) throws {
        guard urls.count == 1, let request = urls.first,
              let inputs = TrashAssistantHandoff.consume(request), inputs.count == 1,
              let target = inputs.first?.target, target.url.path == TrashAssistantFixture.loginTrashApp.path,
              TrashAssistantHandoff.consume(request) == nil else {
            throw TrashAssistantFixture.Failure("Login helper did not hand off exactly one current Trash app")
        }
        let review = Scanner.shared.removalReview(for: inputs, origin: .trash, installed: [])
        guard review.groups.count == 1, let items = review.groups.first?.items, items.count == 1,
              case .file(let dependency) = items[0].target, dependency == RemovalTarget(TrashAssistantFixture.dependency),
              target.isCurrent else {
            throw TrashAssistantFixture.Failure("The parent did not preview exactly the fixture preference")
        }
        try "Login helper found the newly trashed app and the receiver previewed only its associated preference"
            .write(to: TrashAssistantFixture.loginReceived, atomically: true, encoding: .utf8)
    }
}

@main
enum TrashAssistantFixture {
    private static var isAssistant: Bool { Bundle.main.bundleURL.lastPathComponent == "AppCleanerTrashAssistant.app" }
    static var root: URL {
        var url = Bundle.main.bundleURL
        for _ in 0..<(isAssistant ? 5 : 1) { url.deleteLastPathComponent() }
        return url.resolvingSymlinksInPath()
    }
    static var trash: URL { root.appendingPathComponent("volume/.Trashes/\(getuid())") }
    static var explicitMarker: URL { root.appendingPathComponent("explicit-received") }
    static var ordinaryMarker: URL { root.appendingPathComponent("ordinary-received") }
    static var verifiesLoginItem: Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent("login-mode").path) }
    static var loginReady: URL { root.appendingPathComponent("login-ready") }
    static var loginReceived: URL { root.appendingPathComponent("login-received") }
    static var loginReviewed: URL { root.appendingPathComponent("login-reviewed") }
    static var loginTrashApp: URL { trash.appendingPathComponent("Clero Login Test.app") }
    static var preferencesFolder: URL { root.appendingPathComponent("Preferences") }
    private static var targetIdentifier: String { "local.clero.test.target." + (root.pathExtension.lowercased()) }
    static var dependency: URL { preferencesFolder.appendingPathComponent(targetIdentifier + ".plist") }

    static func recordLoginFailure(_ error: Error) {
        try? String(describing: error).write(to: root.appendingPathComponent("login-failure"), atomically: true, encoding: .utf8)
    }

    private static func setLoginItem(_ enabled: Bool) throws {
        guard !isAssistant, let identifier = Bundle.main.bundleIdentifier,
              identifier.hasPrefix("local.clero.test.receiver.") else { throw Failure("Invalid fixture parent bundle") }
        let defaults = UserDefaults.standard
        if enabled {
            var preferences = OrganizerPreferences()
            preferences.watchesTrash = true
            try defaults.set(JSONEncoder().encode(preferences), forKey: OrganizerPreferences.key)
            defaults.synchronize()
        }
        try BackgroundAssistantService.setEnabled(enabled)
        if enabled {
            guard BackgroundAssistantService.status == .enabled else { throw Failure("Login item is not enabled") }
        } else {
            guard BackgroundAssistantService.status == .notRegistered || BackgroundAssistantService.status == .notFound else {
                throw Failure("Login item is still registered")
            }
            defaults.removePersistentDomain(forName: identifier)
            defaults.synchronize()
        }
    }

    private static func trashFixtureApp() throws {
        let manager = FileManager.default
        let volume = trash.deletingLastPathComponent().deletingLastPathComponent()
        guard let mounted = try volume.resourceValues(forKeys: [.volumeURLKey]).volume,
              mounted.resolvingSymlinksInPath().path == volume.path,
              let device = FileIdentity(volume)?.device, let fixtureDevice = FileIdentity(root)?.device,
              device != fixtureDevice, FileIdentity(trash)?.device == device else {
            throw Failure("The separate test volume is not mounted")
        }
        let bundle = volume.appendingPathComponent(loginTrashApp.lastPathComponent)
        let executable = bundle.appendingPathComponent("Contents/MacOS/Fixture")
        try manager.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        let info = ["CFBundleIdentifier": targetIdentifier, "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        try manager.createDirectory(at: preferencesFolder, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["fixture": true], format: .xml, options: 0)
            .write(to: dependency)
        var trashed: NSURL?
        try manager.trashItem(at: bundle, resultingItemURL: &trashed)
        guard (trashed as URL?)?.resolvingSymlinksInPath().path == loginTrashApp.path else {
            throw Failure("The test app did not reach the isolated volume’s Trash")
        }
    }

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
        do {
            switch CommandLine.arguments.dropFirst().first {
            case "--register": try setLoginItem(true); return
            case "--unregister": try setLoginItem(false); return
            case "--trash-target": try trashFixtureApp(); return
            default: break
            }
        } catch {
            print(error)
            exit(EXIT_FAILURE)
        }
        let app = NSApplication.shared
        let delegate: NSApplicationDelegate
        if isAssistant {
            let assistant = TrashAssistantDelegate()
            delegate = assistant
            Task {
                if verifiesLoginItem {
                    do { try await assistant.verifyLoginItemReview() }
                    catch { recordLoginFailure(error) }
                    return
                }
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
