import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct ScanAccessReportTests {
    static func main() {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try testDirectoryProbes(in: root)
            try testRecordedErrors(in: root)
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func testDirectoryProbes(in root: URL) throws {
        try require(geteuid() != 0, "Run as an unprivileged user so the fixture can deny directory access")
        let manager = FileManager.default
        let readable = root.appendingPathComponent("readable", isDirectory: true)
        let denied = root.appendingPathComponent("denied", isDirectory: true)
        let hiddenParent = root.appendingPathComponent("hidden-parent", isDirectory: true)
        let hiddenChild = hiddenParent.appendingPathComponent("child", isDirectory: true)
        let file = root.appendingPathComponent("file", isDirectory: false)
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        let readableLink = root.appendingPathComponent("readable-link", isDirectory: true)
        let deniedLink = root.appendingPathComponent("denied-link", isDirectory: true)
        let brokenLink = root.appendingPathComponent("broken-link", isDirectory: true)
        try manager.createDirectory(at: readable, withIntermediateDirectories: false)
        try manager.createDirectory(at: denied, withIntermediateDirectories: false)
        try manager.createDirectory(at: hiddenChild, withIntermediateDirectories: true)
        try Data().write(to: file)
        try manager.createSymbolicLink(at: readableLink, withDestinationURL: readable)
        try manager.createSymbolicLink(at: deniedLink, withDestinationURL: denied)
        try manager.createSymbolicLink(at: brokenLink, withDestinationURL: missing)

        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hiddenParent.path)
        }
        try manager.setAttributes([.posixPermissions: 0o100], ofItemAtPath: denied.path)
        try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: hiddenParent.path)

        var report = ScanAccessReport()
        try require(report.blockedFolders.isEmpty && ScanAccessReport.Scope.allCases.allSatisfy {
            report.blocked(in: $0).isEmpty
        }, "A new report should have no blocked folders")

        report.inspect([readable, missing, file, file.appendingPathComponent("child"), readableLink, brokenLink], for: .remains)
        try require(report.blockedFolders.isEmpty, "Readable directories, missing paths, regular files and dangling links should be ignored")

        report.inspect([hiddenChild, deniedLink, denied, denied], for: .applications)
        do {
            _ = try manager.contentsOfDirectory(at: denied, includingPropertiesForKeys: nil)
        } catch {
            report.record(error, at: denied, for: .extensions)
        }
        let blockedApplications = report.blocked(in: .applications)
        try require(blockedApplications == [denied, deniedLink, hiddenChild],
                    "Expected the denied folder, symlink and descendant in order, got \(blockedApplications.map(\.path))")
        try require(report.blocked(in: .extensions) == [denied] && report.blocked(in: .remains).isEmpty,
                    "Record an actual scanner enumeration error in its own scope")
        try require(report.blockedFolders == [denied, deniedLink, hiddenChild], "Deduplicate folders across scopes")

        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hiddenParent.path)
        var freshReport = ScanAccessReport()
        freshReport.inspect([denied, deniedLink, hiddenChild], for: .applications)
        try require(freshReport == ScanAccessReport(), "A fresh report should see restored access")
        print("PASS directory probes, symlinks, scopes, and restored access")
    }

    private static func testRecordedErrors(in root: URL) throws {
        let first = root.appendingPathComponent("a", isDirectory: true)
        let second = root.appendingPathComponent("b", isDirectory: true)
        let third = root.appendingPathComponent("c", isDirectory: true)
        let ignored = root.appendingPathComponent("ignored", isDirectory: true)
        let missing = POSIXError(.ENOENT)
        let accessDenied = POSIXError(.EACCES)
        let operationNotPermitted = POSIXError(.EPERM)
        let wrapped = NSError(domain: "Fixture", code: 1, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [
                NSUnderlyingErrorKey: operationNotPermitted
            ])
        ])

        var report = ScanAccessReport()
        report.record(missing, at: ignored, for: .remains)
        report.record(POSIXError(.ENOTDIR), at: ignored, for: .remains)
        report.record(CocoaError(.fileReadNoSuchFile), at: ignored, for: .remains)
        report.record(NSError(domain: "Fixture", code: NSFileReadNoPermissionError), at: ignored, for: .remains)
        try require(report == ScanAccessReport(), "Ignore non-permission errors and unrelated domains")

        report.record(wrapped, at: third, for: .remains)
        report.record(accessDenied, at: second, for: .remains)
        report.record(CocoaError(.fileReadNoPermission), at: first, for: .remains)
        report.record(operationNotPermitted, at: second, for: .remains)
        report.record(accessDenied, at: URL(fileURLWithPath: second.path, isDirectory: false), for: .remains)
        report.record(accessDenied, at: second, for: .extensions)
        try require(report.blocked(in: .remains) == [first, second, third],
                    "Record direct Cocoa and POSIX errors and nested POSIX permission errors")
        try require(report.blocked(in: .applications).isEmpty && report.blocked(in: .extensions) == [second],
                    "Keep recorded failures scoped to the scanner that supplied them")
        try require(report.blockedFolders == [first, second, third], "Sort and deduplicate recorded paths")
        print("PASS scanner-recorded Cocoa and POSIX errors, filtering, and deduplication")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(message: message) }
    }
}
