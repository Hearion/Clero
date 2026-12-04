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
