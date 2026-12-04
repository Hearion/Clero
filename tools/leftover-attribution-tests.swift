import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct LeftoverAttributionTests {
    static func main() {
        do {
            try run()
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard fm.homeDirectoryForCurrentUser.path == home.path,
              ("~/Library/Preferences" as NSString).expandingTildeInPath ==
                  home.appendingPathComponent("Library/Preferences").path else {
            throw TestFailure(message: "the scanner did not resolve both Home paths to the fixture")
        }
        let preferences = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        try fm.createDirectory(at: preferences, withIntermediateDirectories: true)

        let vendor = "cleroqa" + UUID().uuidString.lowercased()
        let owner = "org.\(vendor)"
        let owned = ["\(owner).widget", "\(owner).widget.helper"]
        let unrelated = ["com.\(vendor).widget", "\(owner)-other.widget"]
        for id in owned + unrelated {
            try writePlist(["Fixture": id], to: preferences.appendingPathComponent(id + ".plist"))
        }
        let app = home.appendingPathComponent("FixtureInstallations/Clero Owner.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Fixture")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try writePlist(["CFBundleExecutable": "Fixture", "CFBundleIdentifier": owner,
                        "CFBundleName": "Clero Owner", "CFBundlePackageType": "APPL",
                        "CFBundleVersion": "1"], to: app.appendingPathComponent("Contents/Info.plist"))
        try command("/usr/bin/codesign", ["--force", "--sign", "-", app.path])

        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        var needsUnregistration = true
        defer {
            if needsUnregistration { try? command(lsregister, ["-u", app.path]) }
        }
        try command(lsregister, ["-f", app.path])
        let scanner = Scanner.shared
        for _ in 0..<20 {
            if scanner.hasRegisteredApplication(withIdentifier: owner) { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard scanner.hasRegisteredApplication(withIdentifier: owner) else {
            throw TestFailure(message: "Launch Services did not resolve the executable fixture app")
        }

        func scannedIdentifiers() -> Set<String> {
            Set(scanner.orphanedFiles(apps: []).compactMap { file in
                guard file.path.deletingLastPathComponent().path == preferences.path,
                      let id = file.remainsOrigin?.identifier, id.contains(vendor) else { return nil }
                return id
            })
        }
        let registeredResult = scannedIdentifiers()
        let recheckResult = Set((owned + unrelated).filter { scanner.registeredApplicationOwnsService($0) })
        guard registeredResult == Set(unrelated), recheckResult == Set(owned) else {
            throw TestFailure(message: "with the off-list app registered, scan returned \(registeredResult.sorted()); ownership recheck protected \(recheckResult.sorted())")
        }
        print("PASS registered app: the scan and ownership recheck protect both descendants and leave both unrelated files eligible")

        try fm.removeItem(at: executable)
        try fm.createDirectory(at: executable, withIntermediateDirectories: false)
        let staleResult = scannedIdentifiers()
        guard staleResult == Set(owned + unrelated),
              !owned.contains(where: { scanner.registeredApplicationOwnsService($0) }) else {
            throw TestFailure(message: "an unusable executable still claimed a preference: \(staleResult.sorted())")
        }
        print("PASS unusable executable: all four fixture preferences are eligible")
        try command(lsregister, ["-u", app.path])
        needsUnregistration = false
    }

    private static func command(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        let executable = URL(fileURLWithPath: path)
        process.executableURL = executable
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TestFailure(message: "\(executable.lastPathComponent) exited with \(process.terminationStatus)")
        }
    }

    private static func writePlist(_ values: [String: String], to file: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: file)
    }
}
