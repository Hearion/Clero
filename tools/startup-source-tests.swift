import Darwin
import Foundation

@main
struct StartupSourceTests {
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
        let agents = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let label = "org.clero.fixture.startup." + UUID().uuidString.lowercased()
        let selected = agents.appendingPathComponent("Selected.plist")
        let other = home.appendingPathComponent("Other.plist")
        try writePlist(at: selected, label: label, session: "Aqua")
        try writePlist(at: other, label: label, session: "Background")

        let gui = "gui/\(getuid())"
        let user = "user/\(getuid())"
        let guiTarget = "\(gui)/\(label)"
        let userTarget = "\(user)/\(label)"
        try require(try launchctl("print", guiTarget).status == 113 &&
                    launchctl("print", userTarget).status == 113, "Fixture label must start unloaded")

        func row() throws -> StartupRecord {
            guard let found = StartupInventory.read(apps: [], home: home).items.first(where: { $0.path == selected }) else {
                throw StartupError("Fixture did not appear in the startup inventory")
            }
            return found
        }

        let unloaded = try row()
        try require(unloaded.loaded == false && unloaded.enabled == true && unloaded.action?.canToggle == true,
                    "The unoccupied plist should offer its normal controls")

        try withService(["bootstrap", gui, selected.path], target: guiTarget) { _ in
            let loaded = try row()
            try require(loaded.loaded == true && loaded.running == false && loaded.action?.canToggle == true,
                        "The selected plist should remain controllable while loaded and idle")
        }
        print("PASS selected plist: unloaded and loaded-but-idle states preserve the controls")

        try withService(["bootstrap", user, other.path], target: userTarget) { _ in
            let collision = try row()
            try require(collision.loaded == false && collision.enabled == nil && collision.action != nil,
                        "The other domain's known plist should offer file-only removal")
            try require(collision.labelConflict == .differentPlist(other), "The inventory should identify the other plist")
        }
        print("PASS other domain: another plist with the same label leaves file-only removal")

        try withService(["submit", "-l", label, "--", "/usr/bin/true"], target: guiTarget) { output in
            try require(output.contains("path = (submitted by launchctl"), "Fixture must occupy the label without a plist path")
            let submitted = try row()
            try require(submitted.loaded == nil && submitted.enabled == nil && submitted.action == nil,
                        "An occupied label without a verifiable source must hide both controls")
            try require(submitted.labelConflict == .unverifiedSource &&
                        submitted.labelConflict?.summary == "同标识符已加载，无法确认来源",
                        "The startup page should explain why the actions are unavailable")
        }
        print("PASS submitted service: no controls for a plist whose label is occupied without a verifiable source")
    }

    private static func writePlist(at url: URL, label: String, session: String) throws {
        let job: [String: Any] = ["Label": label, "LimitLoadToSessionType": session, "ProgramArguments": ["/usr/bin/true"]]
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: url)
    }

    private static func withService(_ command: [String], target: String, check: (String) throws -> Void) throws {
        let registration = try launchctl(command)
        try require(registration.status == 0, registration.output)
        let result = Result {
            let probe = try launchctl("print", target)
            try require(probe.status == 0, probe.output)
            try check(probe.output)
        }
        let cleanup = try launchctl("bootout", target)
        try require(cleanup.status == 0, cleanup.output)
        try require(try launchctl("print", target).status == 113, "Fixture service is still loaded")
        try result.get()
    }

    private static func launchctl(_ arguments: String...) throws -> (status: Int32, output: String) {
        try launchctl(arguments)
    }

    private static func launchctl(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw StartupError(message) }
    }
}
