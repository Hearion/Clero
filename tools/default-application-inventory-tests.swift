import AppKit
import UniformTypeIdentifiers

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct DefaultApplicationInventoryTests {
    static func main() {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try verifyLegacyText(in: root)
            try verifyDistinctMedia(in: root)
        } catch {
            fputs("FAIL: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func verifyLegacyText(in root: URL) throws {
        let legacyType = "com.apple.traditional-mac-plain-text"
        let aliases = ["txt", "text"]
        let declaration: [String: Any] = [
            "CFBundleTypeExtensions": aliases,
            "CFBundleTypeName": "Legacy text fixture",
            "CFBundleTypeOSTypes": ["TEXT"],
            "CFBundleTypeRole": "Viewer",
        ]
        let fixture = try makeApp("LegacyText", documents: [declaration], in: root)
        let workspace = NSWorkspace.shared
        let defaultBefore = workspace.urlForApplication(toOpen: .plainText)

        for suffix in aliases {
            let file = root.appendingPathComponent("fixture.\(suffix)")
            try Data("plain text\n".utf8).write(to: file)
            guard try file.resourceValues(forKeys: [.contentTypeKey]).contentType == .plainText else {
                throw TestFailure(message: ".\(suffix) fixture is not classified as public.plain-text")
            }
        }

        let records = DefaultApplicationInventory.scan(applications: [fixture])
        let text = records.first { $0.type == .plainText }
        let duplicates = records.filter { $0.id == legacyType || Set($0.extensions) == Set(aliases) }
        guard duplicates.count == 1, duplicates.first?.type == .plainText,
              text?.claims.first?.app.url.path == fixture.path,
              text?.claims.first?.extensions == aliases else {
            throw TestFailure(message: "expected a single public.plain-text row with the legacy claim, got \(records.map(\.id))")
        }
        guard text?.apps.contains(where: { $0.url.path == fixture.path }) == false else {
            throw TestFailure(message: "an unregistered fixture appeared as a compatible app")
        }
        print("PASS legacy TEXT declaration: a single public.plain-text row and no unregistered candidate")

        guard let scriptEditor = workspace.urlForApplication(withBundleIdentifier: "com.apple.ScriptEditor2")?
            .resolvingSymlinksInPath() else {
            throw TestFailure(message: "the macOS Script Editor installation was not found")
        }
        let paths = DefaultApplicationInventory.registeredApplications(for: .plainText).map(\.path)
        guard paths.contains(scriptEditor.path) else {
            throw TestFailure(message: "Launch Services did not list Script Editor as a plain-text handler")
        }
        let systemApps = [scriptEditor] + ["com.apple.TextEdit", "com.apple.Safari"].compactMap {
            workspace.urlForApplication(withBundleIdentifier: $0)
        }
        let liveRows = DefaultApplicationInventory.scan(applications: systemApps)
        let liveText = liveRows.filter { !$0.extensions.isEmpty && Set($0.extensions) == Set(aliases) }
        guard liveText.count == 1, let live = liveText.first, live.type == .plainText,
              live.apps.contains(where: { $0.url.path == scriptEditor.path }),
              workspace.urlForApplication(toOpen: .plainText) == defaultBefore else {
            throw TestFailure(message: "the installed plain-text row did not show Script Editor and retain its default")
        }
        print("PASS installed TXT row: \(live.apps.map(\.associationID).joined(separator: ", "))")
    }

    private static func verifyDistinctMedia(in root: URL) throws {
        let media = [UTType.mpeg4Movie, .mpeg4Audio]
        let documents: [[String: Any]] = media.map { type in
            ["LSItemContentTypes": [type.identifier], "CFBundleTypeRole": "Viewer"]
        }
        let fixture = try makeApp("ExplicitMedia", documents: documents, in: root)
        let records = DefaultApplicationInventory.scan(applications: [fixture])
        guard Set(records.map(\.type)) == Set(media), records.allSatisfy({
            $0.extensions.contains("mp4") && $0.claims.first?.app.url.path == fixture.path
        }) else {
            throw TestFailure(message: "distinct MPEG-4 audio and movie declarations did not retain both rows")
        }
        print("PASS explicit MPEG-4 declarations: distinct audio and video rows sharing mp4")
    }

    private static func makeApp(_ name: String, documents: [[String: Any]], in root: URL) throws -> URL {
        let app = root.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "org.clero.fixture.default-application.\(UUID().uuidString.lowercased())",
            "CFBundleName": name,
            "CFBundlePackageType": "APPL",
            "CFBundleDocumentTypes": documents,
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }
}
