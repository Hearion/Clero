import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw TestFailure(message: message) }
}

@main
struct InstallerTests {
    static func main() {
        do {
            let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
            let apps = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
            try testWords()
            try testMatching()
            try testScan(home: home, apps: apps)
            print("installer tests passed")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func app(_ name: String, _ keys: [String]) -> InstallerScanner.App {
        .init(name: name, url: URL(fileURLWithPath: "/Applications/\(name).app"),
              keys: Set(keys.map(InstallerScanner.key)))
    }

    private static func testWords() throws {
        let cases: [(String, [String])] = [
            ("WebStorm-2026.2-aarch64.dmg", ["webstorm"]),
            ("Visual Studio Code 1.96.2.dmg", ["visual", "studio", "code"]),
            ("Docker (1).dmg", ["docker"]),
            ("ZoomInstaller.pkg", ["zoom"]),
            ("googlechrome.dmg", ["googlechrome"]),
            ("Clero-v1.4.0.dmg", ["clero"]),
            ("Xcode_16.2.xip", ["xcode"]),
        ]
        for (name, words) in cases {
            let found = InstallerScanner.significantWords(of: name)
            try expect(found == words, "\(name): expected \(words), got \(found)")
        }
    }

    private static func testMatching() throws {
        let apps = [
            app("Visual Studio Code", ["Visual Studio Code", "Code", "VSCode"]),
            app("Google Chrome", ["Google Chrome", "Chrome"]),
            app("Docker", ["Docker"]),
            app("WebStorm", ["WebStorm"]),
            app("Codex", ["Codex"]),
        ]
        let cases: [(String, String?)] = [
            ("VSCode-darwin-universal.zip", "Visual Studio Code"),
            ("Visual Studio Code 1.96.dmg", "Visual Studio Code"),
            ("googlechrome.dmg", "Google Chrome"),
            ("Docker-arm64 (2).dmg", "Docker"),
            ("WebStorm-2026.2-aarch64.dmg", "WebStorm"),
            ("CodeRunner-4.dmg", nil),
            ("Figma.dmg", nil),
        ]
        // An archive only counts when it carries the app's whole name.
        let archives: [(String, String?)] = [
            ("VSCode-darwin-universal.zip", "Visual Studio Code"),
            ("Docker Chat export.zip", nil),
            ("Chrome backup.zip", nil),
        ]
        for (name, expected) in archives {
            let found = InstallerScanner.match(name, among: apps, wholeName: true)?.name
            try expect(found == expected, "\(name): expected \(expected ?? "nil"), got \(found ?? "nil")")
        }
        for (name, expected) in cases {
            let found = InstallerScanner.match(name, among: apps)?.name
            try expect(found == expected, "\(name): expected \(expected ?? "nil"), got \(found ?? "nil")")
        }
    }

    private static func testScan(home: URL, apps: URL) throws {
        let manager = FileManager.default
        func write(_ path: String, bytes: Int = 4096) throws {
            let url = home.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: bytes).write(to: url)
        }
        let docker = apps.appendingPathComponent("Docker.app/Contents")
        try manager.createDirectory(at: docker, withIntermediateDirectories: true)
        try (["CFBundleName": "Docker", "CFBundleIdentifier": "com.docker.docker"] as NSDictionary)
            .write(to: docker.appendingPathComponent("Info.plist"))
        try write("Downloads/Docker.dmg")
        try write("Downloads/Unknown-Tool-2.pkg")
        try write("Downloads/photos.zip")
        try write("Downloads/Docker.zip")
        try write("Downloads/Docker Chat export.zip")
        try write("Downloads/unpacked/inner/Too-Deep.dmg")
        try write("Downloads/unpacked/Shallow.dmg")
        try write("Desktop/Old.dmg")
        try write("Desktop/nested/Hidden.dmg")
        var scanner = InstallerScanner(home: home)
        scanner.applicationFolders = [apps]
        let found = scanner.scan { url in home.appendingPathComponent(url.pathComponents[home.pathComponents.count]).path }
        let names = Set(found.map(\.file.name))
        try expect(names == ["Docker.dmg", "Unknown-Tool-2.pkg", "Docker.zip", "Shallow.dmg", "Old.dmg"],
                   "unexpected installers: \(names.sorted())")
        let docked = found.filter { $0.installedApp?.name == "Docker" }.map(\.file.name).sorted()
        try expect(docked == ["Docker.dmg", "Docker.zip"], "Docker matches: \(docked)")
        let root = found.first { $0.file.name == "Shallow.dmg" }?.file.rootID
        try expect(root == home.appendingPathComponent("Downloads").path, "root id: \(root ?? "nil")")
    }
}
