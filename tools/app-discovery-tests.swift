import Darwin
import Foundation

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
        try createApp(copy, id: id.uppercased(), originalName: originalName, name: copyName, version: "2.1", build: "12")
        try verifyCatalog(copyVersion: "2.1")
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
