import Darwin
import Foundation

@main
struct StartupSourceTests {
    static func main() async {
        do {
            try run()
            try await backgroundRead()
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func backgroundRead() async throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let known = home.appendingPathComponent("Known.plist")
        let discovered = home.appendingPathComponent("New.plist")
        try writePlist(at: known, label: "org.clero.known", session: "Aqua")
        try writePlist(at: discovered, label: "org.clero.new", session: "Aqua")
        let dump = """
        Records for UID -2 : SYSTEM
            #1:
                Name: Known
                Type: legacy agent (0x10002)
                Disposition: [enabled allowed visible notified] (11)
                Identifier: org.clero.known
                URL: \(known.absoluteString)
        Records for UID \(getuid()): USER
            #1:
                Name: Known
                Type: legacy agent (0x10002)
                Disposition: [disabled, disallowed] (0)
                Identifier: org.clero.known
                URL: \(known.absoluteString)
            #2:
                Name: New
                Type: legacy agent (0x10002)
                Disposition: [enabled allowed visible notified] (11)
                Identifier: org.clero.new
                URL: \(discovered.absoluteString)
        """
        let command = home.appendingPathComponent("background-dump-fixture")
        try Data("""
        #!/bin/sh
        /bin/sleep 7
        /bin/cat <<'CLERO_FIXTURE'
        \(dump)
        CLERO_FIXTURE

        """.utf8).write(to: command)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let records = try await BackgroundStartup.records(executable: command)
        let localRecord = StartupRecord(name: "Known", identifier: "org.clero.known", path: known,
                                        kind: .launchAgent, enabled: true, running: true, program: nil,
                                        owner: nil, action: nil)
        let catalog = StartupInventory(items: [localRecord])
        let report = catalog.mergingBackgroundRecords(records)
        guard case .completed(added: 1, updated: 1) = report.feedback else {
            throw StartupError("Expected one added item and one updated item after delayed authorization")
        }
        try require(report.items.first { $0.path == known }?.backgroundPermission == .disallowed,
                    "Current-user permission should supersede the shared record")
        try require(report.items.first { $0.path == known }?.enabled == true,
                    "Supplementary permissions should preserve the known launchd setting")
        try require(report.items.first { $0.path == discovered }?.enabled == true,
                    "Space-delimited flags should populate new background items")
        guard case .completed(added: 0, updated: 0) = catalog.mergingBackgroundRecords([]).feedback else {
            throw StartupError("An empty report should show a successful read with no changes")
        }
        print("PASS background read: delayed result, per-user permission, updated and empty reports")

        let unexpected = Result { try BackgroundStartup.interpret(Data("authorization failed".utf8),
                                                                  status: 0, message: "", uid: getuid()) }
        if case .failure(let error) = unexpected {
            try require(error.localizedDescription.contains("未获授权"), "Authorization denial needs an actionable message")
        } else {
            throw StartupError("Authorization errors must not be treated as empty successful reports")
        }

        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: command)
        let read = Task { try await BackgroundStartup.records(executable: command) }
        try await Task.sleep(for: .milliseconds(250))
        let cancelledAt = ContinuousClock.now
        read.cancel()
        guard case .failure(let error) = await read.result, error is CancellationError else {
            throw StartupError("Cancelling a background read must cancel the subprocess")
        }
        try require(cancelledAt.duration(to: .now) < .seconds(3), "Cancelling the read should return promptly")
        print("PASS background read: rejected authorization and cancellation")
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
