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
    static func main() {
        do {
            try run()
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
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
