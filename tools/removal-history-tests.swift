import Darwin
import Foundation

enum FixtureError: Error {
    case interrupted
}

func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() {
        FileHandle.standardError.write(Data(("FAIL: \(message)\n").utf8))
        exit(EXIT_FAILURE)
    }
}

let manager = FileManager.default
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let source = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let archive = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
let trash = source.appendingPathComponent(".Trashes/\(getuid())", isDirectory: true)
let dock = DockPreferences(domain: "local.clero.removal-history-tests")
let originalBytes = Data("original".utf8)
let editedBytes = Data("replaced".utf8)

guard let destinationVolume = FileIdentity(destination), let sourceVolume = FileIdentity(source) else {
    throw CocoaError(.fileNoSuchFile)
}
try require(destinationVolume.device != sourceVolume.device, "use separate mounted volumes")
try manager.createDirectory(at: trash, withIntermediateDirectories: true)

func makeEntry(_ name: String, isDirectory: Bool = false) throws -> (RemovalEntry, RemovalHistory) {
    let original = destination.appendingPathComponent(name, isDirectory: isDirectory)
    let trashed = trash.appendingPathComponent(name, isDirectory: isDirectory)
    if isDirectory { try manager.createDirectory(at: original, withIntermediateDirectories: false) }
    try originalBytes.write(to: contents(of: original, isDirectory: isDirectory))
    guard let originalTarget = RemovalTarget(original) else { throw CocoaError(.fileNoSuchFile) }
    // Simulate a recorded cross-volume removal entirely inside the mounted fixtures.
    try manager.copyItem(at: original, to: trashed)
    try manager.removeItem(at: original)
    guard let trashTarget = RemovalTarget(trashed) else { throw CocoaError(.fileNoSuchFile) }
    let entry = RemovalEntry(id: UUID(), session: UUID(), date: .now, size: Int64(originalBytes.count),
                             original: originalTarget, trashed: trashTarget, restored: false)
    let history = RemovalHistory(path: archive.appendingPathComponent(name + ".json"))
    try history.save(adding: [entry])
    return (entry, history)
}

func contents(of url: URL, isDirectory: Bool) -> URL {
    isDirectory ? url.appendingPathComponent("nested.txt") : url
}

func testInterruptedRestore(_ name: String, isDirectory: Bool, isolatedTrash: Bool) throws {
    let (entry, history) = try makeEntry(name, isDirectory: isDirectory)
    guard let original = entry.original, let trashed = entry.trashed else { throw CocoaError(.fileNoSuchFile) }
    let preview = RestorationPlan(entries: [entry], using: dock)
    try require(preview.ordered.map(\.id) == [entry.id], "\(name): include the ready record in the preview")

    // Stop at a real persisted checkpoint and resume through the production archive.
    do {
        _ = try CrossVolumeRestoration.restore(entry, using: dock) { receipt in
            var checkpoint = entry
            checkpoint.crossVolumeRestore = receipt
            try JSONEncoder().encode([checkpoint]).write(to: history.path, options: .atomic)
            if receipt.publishedFile(for: original) != nil,
               (receipt.trashCleanupStarted == true) == isolatedTrash {
                throw FixtureError.interrupted
            }
        }
        try require(false, "\(name): interrupted at the requested checkpoint")
    } catch FixtureError.interrupted { }

    guard let pending = try history.load().first,
          let receipt = pending.crossVolumeRestore,
          let published = receipt.publishedFile(for: original) else { throw CocoaError(.fileReadCorruptFile) }
    let preserved = isolatedTrash ? receipt.heldFile(for: trashed) : trashed
    guard let preserved else { throw CocoaError(.fileNoSuchFile) }
    let publishedContents = contents(of: published.url, isDirectory: isDirectory)
    let preservedContents = contents(of: preserved.url, isDirectory: isDirectory)
    try require(pending.status(using: dock) == .finishCrossVolumeRestore, "\(name): reopen as pending cleanup")
    try require(preserved.isCurrent, "\(name): source survives interruption")

    guard let editedFile = RemovalTarget(publishedContents) else { throw CocoaError(.fileNoSuchFile) }
    try editedBytes.write(to: publishedContents)
    try require(published.isCurrent && editedFile.isCurrent,
                "\(name): editing the published copy keeps its recorded identities")
    var refused = false
    do { _ = try history.restore(pending, using: dock) }
    catch RestoreStatus.crossVolumeDestinationChanged { refused = true }
    let retained = (try? Data(contentsOf: preservedContents)) == originalBytes
    try require(refused && retained,
                "\(name): changed destination must retain original bytes (refused: \(refused), retained: \(retained))")
    try require(try Data(contentsOf: publishedContents) == editedBytes, "\(name): preserve the user's edit")
    try require(try history.load().first?.restored == false, "\(name): leave the archive pending")

    try originalBytes.write(to: publishedContents)
    guard let retry = try history.load().first else { throw CocoaError(.fileReadCorruptFile) }
    let restored = try history.restore(retry, using: dock)
    try require(restored == published, "\(name): matching destination bytes allow the retry to finish")
    try require(!preserved.isCurrent && !trashed.isCurrent, "\(name): remove the duplicate source after verification")
    try require(try history.load().first?.restored == true, "\(name): recognize completion from the archive")
    print("PASS: \(name)")
}

try testInterruptedRestore("file-edited-before-trash-isolation", isDirectory: false, isolatedTrash: false)
try testInterruptedRestore("nested-file-edited-after-trash-isolation", isDirectory: true, isolatedTrash: true)

let (entry, history) = try makeEntry("uninterrupted")
guard let result = try history.restore(entry, using: dock) else { throw CocoaError(.fileNoSuchFile) }
try require(try Data(contentsOf: result.url) == originalBytes, "uninterrupted: restore the original bytes")
try editedBytes.write(to: result.url)
try require(try history.load().first?.revealedRestoration == result.url,
            "uninterrupted: recognize the completed restore even when the live file was edited later")
print("PASS: uninterrupted restore and later edit")

struct SafariFixture {
    let original: RemovalTarget
    let trashed: RemovalTarget
    let registryURL: URL
    let registration: LegacySafariRegistration
    let entry: RemovalEntry
    let history: RemovalHistory
    let row: [String: Any] = [
        "Archive File Name": "Fixture.safariextz", "Bundle Identifier": "local.clero.fixture", "Enabled": false
    ]
    let neighbor = ["Archive File Name": "Other.safariextz", "Bundle Identifier": "local.clero.other"]

    init(_ name: String, crossVolume: Bool) throws {
        let directory = destination.appendingPathComponent(name, isDirectory: true)
        let trashRoot = crossVolume ? trash : destination
        let trashDirectory = trashRoot.appendingPathComponent(name + "-trash", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try manager.createDirectory(at: trashDirectory, withIntermediateDirectories: false)
        registryURL = directory.appendingPathComponent("Extensions.plist")
        try Self.writeRegistry([neighbor, row], to: registryURL)
        let filename = "Fixture.safariextz"
        let originalURL = directory.appendingPathComponent(filename)
        let trashURL = trashDirectory.appendingPathComponent(filename)
        try originalBytes.write(to: originalURL)
        guard let captured = RemovalTarget(originalURL), let registry = RemovalTarget(registryURL),
              let registration = LegacySafariRegistration(registry: registry, entry: row, index: 1) else {
            throw CocoaError(.fileNoSuchFile)
        }
        self.registration = registration
        original = captured
        if crossVolume {
            try manager.copyItem(at: originalURL, to: trashURL)
            try manager.removeItem(at: originalURL)
        } else {
            try manager.moveItem(at: originalURL, to: trashURL)
        }
        guard let trashTarget = RemovalTarget(trashURL) else { throw CocoaError(.fileNoSuchFile) }
        trashed = trashTarget
        entry = RemovalEntry(id: UUID(), session: UUID(), date: .now, size: Int64(originalBytes.count),
                             original: captured, trashed: trashTarget, restored: false,
                             legacySafariRegistration: registration)
        history = RemovalHistory(path: archive.appendingPathComponent(name + ".json"))
        try history.save(adding: [entry])
        try Self.writeRegistry([neighbor], to: registryURL)
    }

    static func writeRegistry(_ rows: [[String: Any]], to url: URL) throws {
        let plist: [String: Any] = ["Installed Extensions": rows, "Unrelated": "preserved"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: url, options: .atomic)
    }

    func checkRestoredRegistry() throws {
        let data = try Data(contentsOf: registryURL)
        var format = PropertyListSerialization.PropertyListFormat.xml
        let document = try PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any]
        let entries = document?["Installed Extensions"] as? [[String: Any]]
        try require(format == .binary && document?["Unrelated"] as? String == "preserved",
                    "Safari restore preserves registry format and unrelated settings")
        try require(entries?.count == 2 && entries?.first as? [String: String] == neighbor &&
                    entries?.last?["Bundle Identifier"] as? String == "local.clero.fixture" &&
                    entries?.last?["Enabled"] as? Bool == false,
                    "Safari restore merges only the captured registration in its original position")
    }
}

func testSafariRegistryConflict() throws {
    let fixture = try SafariFixture("safari-conflict", crossVolume: false)
    var conflict = fixture.row
    conflict["Bundle Identifier"] = "local.clero.conflict"
    try SafariFixture.writeRegistry([fixture.neighbor, conflict], to: fixture.registryURL)
    let conflictedData = try Data(contentsOf: fixture.registryURL)
    do {
        _ = try fixture.history.restore(fixture.entry, using: dock)
        try require(false, "Safari registry conflict should block file restoration")
    } catch { }
    try require(fixture.trashed.isCurrent && !fixture.original.isCurrent, "Safari conflict left the archive in Trash")
    try require(try Data(contentsOf: fixture.registryURL) == conflictedData, "Safari conflict preserved the new entry")

    try SafariFixture.writeRegistry([fixture.neighbor, fixture.row], to: fixture.registryURL)
    try require(try fixture.history.load().first?.status(using: dock) == .ready,
                "Safari history does not infer completion from the registry alone")
    try require(try fixture.history.restore(fixture.entry, using: dock) == fixture.original,
                "Safari restore accepts an already registered, exact row and restores the missing archive")
    try fixture.checkRestoredRegistry()
    print("PASS: Safari registry preflight and exact-entry idempotency")
}

func interruptSafariRegistration(_ fixture: SafariFixture) throws -> RemovalEntry {
    // The file flag allows registry preflight to read the plist but makes its atomic replacement fail.
    try require(chflags(fixture.registryURL.path, UInt32(UF_IMMUTABLE)) == 0,
                "set the isolated Safari registry fixture immutable")
    defer { _ = chflags(fixture.registryURL.path, 0) }
    try fixture.registration.validateRestore()
    do {
        _ = try fixture.history.restore(fixture.entry, using: dock)
        try require(false, "Safari registry write should fail after the file is recovered")
    } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EPERM) { }

    let reopened = RemovalHistory(path: fixture.history.path)
    guard let pending = try reopened.load().first, let target = pending.restoredTarget else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try require(pending.legacySafariRegistration == fixture.registration, "Safari registration survives history serialization")
    try require(!pending.restored && target.isCurrent && !fixture.trashed.isCurrent,
                "Safari archive is restored and the record remains partial when the registry write fails")
    try require(pending.status(using: dock) == .finishSafariRegistrationRestore && pending.revealedRestoration == nil,
                "Safari history presents a registration retry until both steps are confirmed")
    var earlyCompletion = pending
    earlyCompletion.restored = true
    try require(try reopened.save(restoring: [earlyCompletion]).first?.restored == false,
                "Safari history refuses to save a completion claim while registration is pending")
    return pending
}

func testSafariRegistryRetry() throws {
    let fixture = try SafariFixture("safari-cross-volume-retry", crossVolume: true)
    let pending = try interruptSafariRegistration(fixture)
    let trashDirectory = fixture.trashed.url.deletingLastPathComponent()
    let hiddenTrash = trashDirectory.deletingLastPathComponent().appendingPathComponent("unavailable-source")
    try manager.moveItem(at: trashDirectory, to: hiddenTrash)
    let reopened = RemovalHistory(path: fixture.history.path)
    guard let reloaded = try reopened.load().first else { throw CocoaError(.fileReadCorruptFile) }
    try require(RestorationPlan(entries: [reloaded], using: dock).ordered.map(\.id) == [pending.id],
                "Safari registration retry is available even without the original Trash parent")
    let restored = try reopened.restore(reloaded, using: dock)
    try require(restored == pending.restoredTarget && restored?.isCurrent == true,
                "Safari retry registers the verified archive without moving it again")
    try fixture.checkRestoredRegistry()
    try require(try reopened.load().first?.restored == true && reopened.load().first?.crossVolumeRestore == nil,
                "Safari history records completion and retires the cross-volume checkpoint")
    try require(try reopened.restore(pending, using: dock) == restored, "Safari retry is idempotent after completion")
    print("PASS: Safari registry write failure and reopened cross-volume retry")
}

func testSafariRestoreRecognition() throws {
    let fixture = try SafariFixture("safari-recognize-completion", crossVolume: false)
    let pending = try interruptSafariRegistration(fixture)
    guard let restored = pending.restoredTarget else { throw CocoaError(.fileReadCorruptFile) }
    let moved = restored.url.appendingPathExtension("moved")
    try manager.moveItem(at: restored.url, to: moved)
    try editedBytes.write(to: restored.url)
    let reopened = RemovalHistory(path: fixture.history.path)
    try require(try reopened.load().first?.status(using: dock) == .safariArchiveChanged,
                "Safari history detects that the checkpointed archive was replaced")
    do {
        _ = try reopened.restore(pending, using: dock)
        try require(false, "Safari retry should reject the replaced archive")
    } catch RestoreStatus.safariArchiveChanged { }
    try require(!fixture.registration.isRestored && (try? Data(contentsOf: restored.url)) == editedBytes,
                "Safari retry leaves the registry and conflicting file untouched")
    try manager.removeItem(at: restored.url)
    try manager.moveItem(at: moved, to: restored.url)

    try fixture.registration.restore()
    try require(try reopened.load().first?.restored == true,
                "Safari history recognizes completion after the registry write even if no final status was saved")
    let persisted = try JSONDecoder().decode([RemovalEntry].self, from: Data(contentsOf: fixture.history.path))
    try require(persisted.first?.restored == true && persisted.first?.restoredTarget == restored,
                "Safari history persists the fully verified completion")
    try fixture.checkRestoredRegistry()
    print("PASS: Safari replaced-archive guard and recovered final history write")
}

try testSafariRegistryConflict()
try testSafariRegistryRetry()
try testSafariRestoreRecognition()
