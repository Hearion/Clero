import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct ScannerLocationTests {
    static func main() {
        do {
            try run()
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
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
