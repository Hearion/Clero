import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct ScannerLocationTests {
    @MainActor
    static func main() async {
        do {
            try await run()
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func run() async throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let home = fixture.appendingPathComponent("home", isDirectory: true)
        try require(FileManager.default.homeDirectoryForCurrentUser.path == home.path, "Expected the fixture home")

        let roots = fixture.appendingPathComponent("roots", isDirectory: true)
        let parent = roots.appendingPathComponent("Apps", isDirectory: true)
        let child = parent.appendingPathComponent("Nested", isDirectory: true)
        let sibling = roots.appendingPathComponent("Apps-Other", isDirectory: true)
        let app = child.appendingPathComponent("Level/Fixture.app", isDirectory: true)
        let id = "org.clero.scan-location-" + UUID().uuidString.lowercased()
        try createApp(app, id: id)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        func scannedPaths(_ settings: OrganizerPreferences) -> Set<String> {
            Set(Scanner.shared.applications(extraLocations: settings.locations, dock: DockPreferences(domain: id))
                .map { $0.path.path })
        }

        var settings = OrganizerPreferences()
        settings.addLocations([parent, child, parent, sibling])
        let selectedLocations = settings.locations
        try require(scannedPaths(settings).contains(app.path), "Expected the application through the selected folders")
        settings.locations.removeAll { $0 == parent.path }
        let stillFound = scannedPaths(settings).contains(app.path)
        let selectedNames = selectedLocations.map { $0.replacingOccurrences(of: roots.path + "/", with: "") }
        print("Parent then child: locations=\(selectedNames), app found after removing parent=\(stillFound)")
        try require(selectedLocations == [parent.path, sibling.path] && !stillFound,
                    "An already covered child became a separate scan location")
        print("PASS parent covers its child, while a sibling with the same prefix remains independent")

        settings = OrganizerPreferences()
        settings.addLocations([child, parent])
        try require(settings.locations == [child.path, parent.path], "Adding a parent should preserve an explicitly added child")
        settings.locations.removeAll { $0 == parent.path }
        try require(scannedPaths(settings).contains(app.path), "Expected an explicitly selected child to keep scanning")
        print("PASS child chosen first remains active after removing its parent")

        let fixed = home.appendingPathComponent("Applications", isDirectory: true)
        let fixedChild = fixed.appendingPathComponent("Nested", isDirectory: true)
        let legacyApp = fixedChild.appendingPathComponent("Level1/Level2/Legacy.app", isDirectory: true)
        try createApp(legacyApp, id: id + ".legacy")
        settings.addLocations([fixed, fixedChild])
        try require(settings.locations == [child.path], "A built-in folder and its covered child should stay out of custom locations")

        // This root could already have been saved by an earlier Clero build.
        var saved = OrganizerPreferences()
        saved.locations = [fixedChild.path]
        let data = try JSONEncoder().encode(saved)
        var restored = try JSONDecoder().decode(OrganizerPreferences.self, from: data)
        restored.addLocations([fixedChild, sibling])
        try require(restored.locations == [fixedChild.path, sibling.path], "An existing deep location should survive edits")
        try require(scannedPaths(restored).contains(legacyApp.path), "Expected discovery through the saved deep root")

        let defaultPaths = scannedPaths(OrganizerPreferences())
        try require(!defaultPaths.contains(app.path) && !defaultPaths.contains(legacyApp.path),
                    "A default scan should omit fixtures reachable only through custom locations")
        print("PASS default locations stay fixed, saved deep locations still scan, and resetting clears custom discovery")

        let blocked = roots.appendingPathComponent("Denied")
        let cache = home.appendingPathComponent("Library/Caches")
        let safari = home.appendingPathComponent("Library/Safari/Extensions")
        let missing = roots.appendingPathComponent("Missing")
        let protectedFolders = [blocked, cache, safari]
        for folder in protectedFolders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { for folder in protectedFolders { _ = chmod(folder.path, 0o755) } }
        for folder in protectedFolders {
            try require(chmod(folder.path, 0) == 0, "Could not make the fixture directory inaccessible")
        }

        var scanSettings = OrganizerPreferences()
        scanSettings.locations = [parent.path, blocked.path, missing.path]
        UserDefaults.standard.setVolatileDomain([OrganizerPreferences.key: try JSONEncoder().encode(scanSettings)],
                                                 forName: UserDefaults.argumentDomain)
        let history = RemovalHistory(path: fixture.appendingPathComponent("history.json"))
        let store = AppStore(history: history, dock: DockPreferences(domain: id))
        store.scan()
        try await waitForScan(store)
        let access = store.scanAccess
        try require(access.blocked(in: .applications).map(\.path).contains(blocked.path)
                    && access.blocked(in: .remains).map(\.path).contains(cache.path)
                    && access.blocked(in: .extensions).map(\.path).contains(safari.path),
                    "A failed read did not reach the correct application, leftover, or extension result")
        try require(!access.blockedFolders.map(\.path).contains(missing.path),
                    "A missing scan root was reported as a permission problem")
        try require(store.applications.contains { $0.path.path == app.path },
                    "A restricted scan location stopped discovery through a readable root")
        store.tab = .remains
        try require(store.blockedScanFolderCount >= 2, "The leftover warning did not include incomplete application discovery")
        store.tab = .openWith
        try require(store.blockedScanFolderCount == 0, "The warning appeared in an unrelated pane")

        store.openDiskAccessSettings()
        try require(store.showPreferences && store.preferencesSection == .diskAccess,
                    "The warning action did not open the Disk Access settings tab")
        for folder in protectedFolders {
            try require(chmod(folder.path, 0o755) == 0, "Could not restore access to the fixture")
        }
        store.rescanAfterCheckingDiskAccess()
        store.scanAfterSettings()
        try await waitForScan(store)
        try require(!store.showPreferences && Set(store.scanAccess.blockedFolders.map(\.path))
            .isDisjoint(with: protectedFolders.map(\.path)),
                    "The settings rescan left resolved access problems in the report")
        print("PASS scan permission diagnostics, category visibility, direct Settings route and rescan after restoring access")
    }

    @MainActor
    private static func waitForScan(_ store: AppStore) async throws {
        let deadline = ContinuousClock.now + .seconds(55)
        while store.scanning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(35))
        }
        try require(!store.scanning, "The fixture scan did not finish")
    }

    private static func createApp(_ url: URL, id: String) throws {
        let contents = url.appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("MacOS/Fixture")
        let manager = FileManager.default
        try manager.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        // The scanner ignores LSUIElement bundles from Spotlight, so only the explicit filesystem scan can find these.
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": "Fixture", "CFBundlePackageType": "APPL",
                                   "CFBundleExecutable": "Fixture", "CFBundleShortVersionString": "1.0",
                                   "CFBundleVersion": "1", "LSUIElement": true]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(message: message) }
    }
}
