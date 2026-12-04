import Darwin
import Foundation
import Security
import SQLite3

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct AppDiscoveryTests {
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
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        guard ("~/Library/Application Support" as NSString).expandingTildeInPath == support.path else {
            throw TestFailure(message: "Application Support did not resolve inside the fixture home")
        }
        let token = UUID().uuidString.lowercased()
        let id = "org.clero.fixture-\(token)"
        let primary = home.appendingPathComponent("Current/Current-\(token).app", isDirectory: true)
        let copy = home.appendingPathComponent("Legacy/Copy-\(token).app", isDirectory: true)
        let currentName = "当前安装-\(token)"
        let copyName = "旧安装-\(token)"
        let originalName = "Original-\(token)"
        let names = [currentName, copyName, originalName, copy.deletingPathExtension().lastPathComponent]
        for name in names + [copyName + "-unrelated"] {
            let directory = support.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1]).write(to: directory.appendingPathComponent("fixture"))
        }
        try createApp(primary, id: id, originalName: "Current", name: currentName, version: "2.1", build: "21")
        try createApp(copy, id: id.uppercased(), originalName: originalName, name: copyName, version: "1.2", build: "12")

        func verifyCatalog(copyVersion: String) throws {
            let locations = [primary, copy].map { $0.deletingLastPathComponent().path }
            let rows = Scanner.shared.applications(extraLocations: locations, dock: DockPreferences(domain: id))
                .filter { $0.bundleID.lowercased() == id }
            guard let app = rows.first, rows.count == 1, app.path == primary, app.name == currentName,
                  app.version == "2.1", app.copies.map(\.path) == [copy],
                  app.copies.map(\.bundleRevision.displayVersion) == [copyVersion] else {
                throw TestFailure(message: "\(copyVersion) fixture did not produce one row with both expected installations")
            }
            let files = app.dependencies.filter { $0.path.deletingLastPathComponent().path == support.path }
            let matchingNames = files.map { $0.path.lastPathComponent }.sorted()
            guard matchingNames == names.sorted(), files.allSatisfy(\.selectable) else {
                throw TestFailure(message: "\(copyVersion) fixture expected \(names.count) selectable exact-name folders; found \(matchingNames)")
            }
            print("PASS copy \(copyVersion): one row, representative 2.1, both physical copies, four selectable exact-name folders")
        }

        try verifyCatalog(copyVersion: "1.2")
        try verifyPermissionScope(bundleID: id, primary: primary, copy: copy, home: home)
        try createApp(copy, id: id.uppercased(), originalName: originalName, name: copyName, version: "2.1", build: "12")
        try verifyCatalog(copyVersion: "2.1")
        try verifyTimeMachineCatalog(home: home, token: token)
        try await verifyDistinctSharedOwnership(home: home, bundleID: id)
        try await verifySharedRemovalReview(home: home, bundleID: id, primary: primary, copy: copy)
    }

    @MainActor
    private static func verifyDistinctSharedOwnership(home: URL, bundleID: String) async throws {
        let directory = home.appendingPathComponent("Shared owners", isDirectory: true)
        let first = directory.appendingPathComponent("First.app", isDirectory: true)
        let second = directory.appendingPathComponent("Second.app", isDirectory: true)
        let sharedName = "Shared-\(bundleID)"
        let shared = home.appendingPathComponent("Library/Application Support").appendingPathComponent(sharedName)
        let content = shared.appendingPathComponent("fixture")
        try createApp(first, id: bundleID + ".first", originalName: sharedName, name: sharedName, version: "1", build: "1")
        try createApp(second, id: bundleID + ".second", originalName: sharedName, name: sharedName, version: "1", build: "1")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try Data([2]).write(to: content)

        var preferences = OrganizerPreferences()
        preferences.removal = .permanent
        UserDefaults.standard.setVolatileDomain([OrganizerPreferences.key: try JSONEncoder().encode(preferences)],
                                                 forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        let history = RemovalHistory(path: home.appendingPathComponent("distinct-owner-review-history.json"))
        let store = AppStore(history: history, dock: DockPreferences(domain: bundleID))
        guard store.preferences.removal == .permanent, store.acceptDrop([first, second]) else {
            throw TestFailure(message: "The isolated distinct-owner review could not open")
        }
        try await wait("distinct-owner preview") { store.openingReview }
        guard store.reviewSelection.contains(shared.path) else {
            throw TestFailure(message: "The isolated shared support folder did not reach the review")
        }
        store.reviewSelection = [second.path, shared.path]
        store.confirmPreview()
        try await wait("distinct-owner removal") { store.removalProgress != nil }
        let entries = try history.load()
        let manager = FileManager.default
        guard manager.fileExists(atPath: first.path), !manager.fileExists(atPath: second.path),
              (try? Data(contentsOf: content)) == Data([2]),
              entries.map({ $0.original?.url.path }) == [second.path], store.removalFailures.isEmpty
        else { throw TestFailure(message: "Removing one app failed to preserve the folder still used by a different bundle identifier") }
        print("PASS removing one app preserves data still owned by another bundle identifier")
    }

    @MainActor
    private static func verifySharedRemovalReview(home: URL, bundleID: String, primary: URL, copy: URL) async throws {
        let manager = FileManager.default
        let folder = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        let preference = folder.appendingPathComponent(bundleID + ".plist")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([7]).write(to: preference)
        let history = RemovalHistory(path: home.appendingPathComponent("shared-review-history.json"))
        let dock = DockPreferences(domain: bundleID)
        var preferences = OrganizerPreferences()
        preferences.removal = .permanent
        UserDefaults.standard.setVolatileDomain([OrganizerPreferences.key: try JSONEncoder().encode(preferences)],
                                                 forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain) }
        guard [primary, copy, preference].allSatisfy({ $0.resolvingSymlinksInPath().path.hasPrefix(home.path + "/") }) else {
            throw TestFailure(message: "The removal fixture escaped the isolated home")
        }

        let reset = AppStore(history: history, dock: dock)
        guard reset.preferences.removal == .permanent else { throw TestFailure(message: "The removal method was not isolated") }
        reset.resetApps([primary, copy])
        try await wait("reset preview") { reset.openingReview }
        guard let resetReview = reset.appRemovalReview,
              resetReview.groups.filter({ group in group.items.contains { $0.id == preference.path } }).count == 2,
              resetReview.visibleGroups.flatMap(\.items).filter({ $0.id == preference.path }).count == 1 else {
            throw TestFailure(message: "Both reset groups must retain ownership while showing the preference once")
        }
        reset.reviewSelection = [preference.path]
        guard reset.previewItemCount == 1 else {
            throw TestFailure(message: "Shared preference was counted \(reset.previewItemCount) times in reset")
        }
        reset.confirmPreview()
        try await wait("reset execution") { reset.removalProgress != nil }
        let resetEntries = try history.load()
        guard resetEntries.count == 1, resetEntries.first?.original?.url.path == preference.path,
              resetEntries.first?.operation == .reset, reset.removalFailures.isEmpty,
              !manager.fileExists(atPath: preference.path), [primary, copy].allSatisfy({ manager.fileExists(atPath: $0.path) })
        else { throw TestFailure(message: "Reset must remove the shared preference once and keep both apps") }

        try Data([7]).write(to: preference)
        let drop = AppStore(history: history, dock: dock)
        guard drop.acceptDrop([primary, copy]) else { throw TestFailure(message: "Dropping both fixture copies was refused") }
        try await wait("drop preview") { drop.openingReview }
        guard drop.appRemovalReview?.groups.filter({ group in group.items.contains { $0.id == preference.path } }).count == 2 else {
            throw TestFailure(message: "Both drop groups must claim the same preference")
        }
        drop.reviewSelection = [preference.path]
        guard drop.previewItemCount == 1 else {
            throw TestFailure(message: "Shared preference was counted \(drop.previewItemCount) times in drop review")
        }
        drop.confirmPreview()
        try await wait("drop execution") { drop.removalProgress != nil }
        let dropEntries = try history.load()
        guard dropEntries.count == 2, dropEntries.allSatisfy({ $0.original?.url.path == preference.path }),
              drop.removalFailures.isEmpty, !manager.fileExists(atPath: preference.path),
              [primary, copy].allSatisfy({ manager.fileExists(atPath: $0.path) }) else {
            throw TestFailure(message: "Drop review must remove the shared preference once and keep both unchecked apps")
        }

        try Data([9]).write(to: preference)
        let partial = AppStore(history: history, dock: dock)
        guard partial.acceptDrop([primary, copy]) else { throw TestFailure(message: "Partial drop fixture was refused") }
        try await wait("partial drop preview") { partial.openingReview }
        partial.reviewSelection = [primary.path, preference.path]
        partial.confirmPreview()
        try await wait("partial drop execution") { partial.removalProgress != nil }
        let partialEntries = try history.load()
        guard partialEntries.count == 3, partialEntries.contains(where: { $0.original?.url.path == primary.path }),
              partial.lastRemoved.hasPrefix("已永久删除 1 / 1 项。"),
              partial.removalFailures.isEmpty, !manager.fileExists(atPath: primary.path),
              manager.fileExists(atPath: copy.path), try Data(contentsOf: preference) == Data([9]) else {
            throw TestFailure(message: "A surviving copy must keep the shared preference during partial removal")
        }

        try createApp(primary, id: bundleID, originalName: "Current", name: "当前安装", version: "2.1", build: "21")
        let merged = AppStore(history: history, dock: dock)
        guard merged.acceptDrop([primary, copy]) else { throw TestFailure(message: "Merged uninstall fixture was refused") }
        try await wait("merged uninstall preview") { merged.openingReview }
        let paths = Set([primary.path, copy.path, preference.path])
        merged.reviewSelection = paths
        guard merged.previewItemCount == 3 else {
            throw TestFailure(message: "The merged uninstall did not count two copies and one shared preference")
        }
        merged.confirmPreview()
        try await wait("merged uninstall execution") { merged.removalProgress != nil }
        let previousIDs = Set(partialEntries.map(\.id))
        let mergedEntries = try history.load().filter { !previousIDs.contains($0.id) }
        guard mergedEntries.count == 3, Set(mergedEntries.compactMap { $0.original?.url.path }) == paths,
              merged.lastRemoved.hasPrefix("已永久删除 3 / 3 项。"), merged.removalFailures.isEmpty,
              paths.allSatisfy({ !manager.fileExists(atPath: $0) }) else {
            throw TestFailure(message: "Merged uninstall must complete once per path with consistent history")
        }
        print("PASS shared preference: merged uninstall counts and removes one item per path, and partial uninstall preserves shared data")

        try createApp(primary, id: bundleID, originalName: "Current", name: "当前安装", version: "2.1", build: "21")
        try createApp(copy, id: bundleID, originalName: "Copy", name: "旧安装", version: "2.1", build: "12")
        try Data([10]).write(to: preference)
        let retry = AppStore(history: history, dock: dock)
        guard retry.acceptDrop([primary, copy]) else { throw TestFailure(message: "Retry uninstall fixture was refused") }
        try await wait("retry preview") { retry.openingReview }
        retry.reviewSelection = paths

        let immutable = [copy] + (try manager.subpathsOfDirectory(atPath: copy.path)).map { copy.appendingPathComponent($0) }
        defer { for path in immutable { _ = chflags(path.path, 0) } }
        for path in immutable.reversed() where chflags(path.path, UInt32(UF_IMMUTABLE)) != 0 {
            throw TestFailure(message: "Could not protect the isolated retry fixture")
        }
        retry.confirmPreview()
        try await wait("first retry fixture removal") { retry.removalProgress != nil }
        guard !manager.fileExists(atPath: primary.path), manager.fileExists(atPath: copy.path),
              try Data(contentsOf: preference) == Data([10]), retry.canRetryRemoval,
              Set(retry.removalPreview.map(\.path)) == [copy.path, preference.path] else {
            throw TestFailure(message: "A deferred shared file must remain eligible to retry with its blocked owner")
        }
        for path in immutable where chflags(path.path, 0) != 0 {
            throw TestFailure(message: "Could not release the protected retry fixture")
        }
        retry.retryRemoval()
        try await wait("second retry fixture removal") { retry.removalProgress != nil }
        let priorIDs = previousIDs.union(mergedEntries.map(\.id))
        let retriedEntries = try history.load().filter { !priorIDs.contains($0.id) }
        guard retry.removalFailures.isEmpty, retriedEntries.count == 3,
              Set(retriedEntries.compactMap { $0.original?.url.path }) == paths,
              paths.allSatisfy({ !manager.fileExists(atPath: $0) }) else {
            throw TestFailure(message: "Retry must remove the last app and its shared file once")
        }
        let firstTile = AppRemovalReview.Item.Target.dock(DockItem(url: primary, name: "当前名称"))
        let sameTile = AppRemovalReview.Item.Target.dock(DockItem(url: primary, name: "之前的名称"))
        guard firstTile == sameTile else { throw TestFailure(message: "One Dock path must be independent of its label") }
        print("PASS retry preserves the shared file until the last owner is removed, and Dock identity uses the path")
    }

    @MainActor
    private static func wait(_ operation: String, while running: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while running() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        if running() { throw TestFailure(message: "Timed out waiting for " + operation) }
    }

    private static func verifyTimeMachineCatalog(home: URL, token: String) throws {
        let root = home.appendingPathComponent("Time Machine fixture", isDirectory: true)
        let live = root.appendingPathComponent("Live/Live.app", isDirectory: true)
        let backup = root.appendingPathComponent("Mac.timemachine/Applications/Archived.app", isDirectory: true)
        let linked = home.appendingPathComponent("Link Target/Linked.app", isDirectory: true)
        let link = root.appendingPathComponent("Shortcut.app")
        let prefix = "org.clero.backup-\(token)"
        try createApp(live, id: prefix + ".live", originalName: "Live", name: "当前应用", version: "1", build: "1")
        try createApp(backup, id: prefix + ".backup", originalName: "Archived", name: "备份应用", version: "1", build: "1")
        try createApp(linked, id: prefix + ".linked", originalName: "Linked", name: "链接应用", version: "1", build: "1")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: linked)

        let rows = Scanner.shared.applications(extraLocations: [root.path], dock: DockPreferences(domain: prefix))
            .filter { $0.bundleID.hasPrefix(prefix) }
        let actual = Set(rows.map(\.path))
        guard actual == [live, linked] else {
            throw TestFailure(message: "expected Live.app and the canonical Linked.app; found \(actual.map(\.lastPathComponent).sorted())")
        }
        guard rows.first(where: { $0.path == linked })?.name == "链接应用" else {
            throw TestFailure(message: "the symbolic link did not use its target's localized display name")
        }
        print("PASS catalog: physical app and localized symbolic-link target found; Mac.timemachine backup omitted")
    }

    private static func verifyPermissionScope(bundleID: String, primary: URL, copy: URL, home: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var requirementData: CFData?
        guard SecStaticCodeCreateWithPath(copy as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyData(requirement, [], &requirementData) == errSecSuccess, let requirementData,
              let primaryExecutable = Bundle(url: primary)?.executableURL,
              let copyExecutable = Bundle(url: copy)?.executableURL else {
            throw TestFailure(message: "could not obtain the signed fixture's designated requirement and executable paths")
        }
        let hex = (requirementData as Data).map { String(format: "%02x", $0) }.joined()
        let databaseURL = home.appendingPathComponent("permissions.sqlite")
        var database: OpaquePointer?
        let opened = sqlite3_open(databaseURL.path, &database)
        defer { sqlite3_close(database) }
        guard opened == SQLITE_OK else { throw TestFailure(message: "could not create the permissions fixture") }
        func literal(_ value: String) -> String {
            "'\(value.replacingOccurrences(of: "'", with: "''"))'"
        }
        let setup = """
            CREATE TABLE access (
                service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, auth_reason INTEGER,
                policy_id INTEGER, csreq BLOB, indirect_object_identifier TEXT
            );
            INSERT INTO access VALUES
                ('kTCCServiceCamera', \(literal(primaryExecutable.path)), 1, 2, 2, NULL, X'\(hex)', 'UNUSED'),
                ('kTCCServiceScreenCapture', \(literal(primary.path)), 1, 2, 2, NULL, X'\(hex)', 'UNUSED'),
                ('kTCCServiceMicrophone', \(literal(copyExecutable.path)), 1, 2, 2, NULL, X'\(hex)', 'UNUSED'),
                ('kTCCServiceAccessibility', \(literal(copy.path)), 1, 2, 2, NULL, X'\(hex)', 'UNUSED'),
                ('kTCCServiceAppleEvents', \(literal(bundleID)), 0, 2, 2, NULL, X'\(hex)', 'org.clero.recipient');
            """
        guard sqlite3_exec(database, setup, nil, nil, nil) == SQLITE_OK else {
            throw TestFailure(message: "could not populate the permissions fixture")
        }
        let subject = AppPermissionSubject(bundleID: bundleID, bundles: [primary, copy])
        let snapshot = ApplicationPermissions.read(subject, databases: [databaseURL])
        let expected = ["Microphone", "Accessibility", "AppleEvents"]
        guard snapshot.readStores == 1, snapshot.rows.map(\.id) == expected,
              snapshot.rows.map(\.resetService) == [nil, nil, "AppleEvents"],
              snapshot.rows.last?.recipients == ["org.clero.recipient"] else {
            throw TestFailure(message: "expected permissions for the matching copy and bundle ID; found \(snapshot.rows.map(\.id))")
        }
        print("PASS permissions: stale executable and bundle paths rejected; matching path and bundle-ID grants retained")
    }

    private static func createApp(_ url: URL, id: String, originalName: String, name: String,
                                  version: String, build: String) throws {
        let fm = FileManager.default
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/Fixture")
        let strings = contents.appendingPathComponent("Resources/zh-Hans.lproj/InfoPlist.strings")
        for file in [executable, strings] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: executable.path) {
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        }
        let info = ["CFBundleIdentifier": id, "CFBundleName": originalName, "CFBundlePackageType": "APPL",
                    "CFBundleExecutable": "Fixture", "CFBundleShortVersionString": version, "CFBundleVersion": build]
        try writePlist(info, to: contents.appendingPathComponent("Info.plist"))
        try writePlist(["CFBundleDisplayName": name], to: strings)
        for arguments in [["--force", "--sign", "-", url.path], ["--verify", "--strict", url.path]] {
            let command = Process()
            command.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            command.arguments = arguments
            try command.run()
            command.waitUntilExit()
            guard command.terminationStatus == 0 else { throw TestFailure(message: "codesign failed for \(url.path)") }
        }
    }

    private static func writePlist(_ values: [String: String], to file: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: file)
    }
}
