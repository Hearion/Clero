import Foundation

// Standalone regression harness for ExtensionNewestTracking.swift.
// Build and run with tools/run-extension-tracking-tests.sh.

var failures = 0
var checks = 0

func expect(_ condition: Bool, _ message: String, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("失败（第 \(line) 行）：\(message)")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    checks += 1
    if actual != expected {
        failures += 1
        print("失败（第 \(line) 行）：\(message)\n  实际：\(actual)\n  期望：\(expected)")
    }
}

let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("extension-tracking-tests-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func storage(_ name: String) -> URL {
    root.appendingPathComponent(name, isDirectory: true)
        .appendingPathComponent("extension-inventory.json", isDirectory: false)
}

func snapshot(at url: URL) -> ExtensionInventorySnapshot? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(ExtensionInventorySnapshot.self, from: data)
}

// MARK: - Key shape

let chromeA = "9bp:/Users/test/Library/Application Support/Google/Chrome/Default/Extensions/abcdefghijklmnopabcdefghijklmnop"
let chromeB = "9bp:/Users/test/Library/Application Support/Google/Chrome/Profile 1/Extensions/abcdefghijklmnopabcdefghijklmnop"
let installer = "inst:/Users/test/Downloads/Example.dmg"
expectEqual(ExtensionTrackingKey.make(group: "9bp", path: "/x"),
            "9bp:/x", "标识由分组和路径组成")
expect(chromeA != chromeB, "同一扩展在不同浏览器资料中的标识不同")
expect(ExtensionTrackingKey.make(group: "9bp", path: "/x") != ExtensionTrackingKey.make(group: "inst", path: "/x"),
       "同一路径在不同分组中的标识不同")

// MARK: - First run establishes a baseline

do {
    let url = storage("first-run")
    let first = ExtensionNewestTracker(storageURL: url)
    expectEqual(first.baseline, nil, "首次运行没有已保存清单")
    expectEqual(first.record([chromeA, installer]), Set<String>(), "首次运行不把现有扩展标为新增")
    let saved = snapshot(at: url)
    expect(saved != nil, "首次扫描后写入清单")
    expectEqual(saved?.version, ExtensionInventorySnapshot.currentVersion, "清单版本")
    expectEqual(saved?.identifiers, [installer, chromeA].sorted(), "清单按标识排序保存")
    expect(first.lastSaveError == nil, "首次写入没有错误")

    let second = ExtensionNewestTracker(storageURL: url)
    expectEqual(second.loadIfNeeded(), .loaded([chromeA, installer]), "再次启动能读取清单")
}

// MARK: - Relaunch without changes and with one addition

do {
    let url = storage("relaunch")
    let first = ExtensionNewestTracker(storageURL: url)
    first.record([chromeA, installer])

    let unchanged = ExtensionNewestTracker(storageURL: url)
    expectEqual(unchanged.record([chromeA, installer]), Set<String>(), "第二次启动没有变化时不标新增")

    let added = ExtensionNewestTracker(storageURL: url)
    expectEqual(added.record([chromeA, installer, chromeB]), [chromeB], "第二次启动前新增的扩展标为新增")
    expectEqual(snapshot(at: url)?.identifiers, [installer, chromeA, chromeB].sorted(), "新增后更新清单")
}

// MARK: - Normal update in the same profile keeps the identity

do {
    let url = storage("update")
    // The scanner's extension path is the extension folder, not the version
    // folder, so a version update keeps the same identity.
    let first = ExtensionNewestTracker(storageURL: url)
    first.record([chromeA])
    let updated = ExtensionNewestTracker(storageURL: url)
    expectEqual(updated.record([chromeA]), Set<String>(), "同一资料内扩展升级版本不算新增")
}

// MARK: - Profiles count independently

do {
    let url = storage("profiles")
    let first = ExtensionNewestTracker(storageURL: url)
    first.record([chromeA, chromeB])
    let newInB = "9bp:/Users/test/Library/Application Support/Google/Chrome/Profile 1/Extensions/ponmlkjihgfedcbaponmlkjihgfedcba"
    let added = ExtensionNewestTracker(storageURL: url)
    expectEqual(added.record([chromeA, chromeB, newInB]), [newInB],
                "只给第二个资料新增扩展时，只标记第二个资料的项目")
    expectEqual(added.baseline, [chromeA, chromeB, newInB], "两个资料的项目分别保留在清单中")
}

// MARK: - Cleared badges stay cleared across a relaunch

do {
    let url = storage("cleared")
    let first = ExtensionNewestTracker(storageURL: url)
    first.record([chromeA])
    let second = ExtensionNewestTracker(storageURL: url)
    expectEqual(second.record([chromeA, installer]), [installer], "首次发现新增项目")
    // markExtensionsSeen only changes the UI state; the inventory already
    // contains the item after the scan.
    let third = ExtensionNewestTracker(storageURL: url)
    expectEqual(third.record([chromeA, installer]), Set<String>(), "清除新增标记后再次启动不会重新标记")
}

// MARK: - Scan scope changes replace the inventory

do {
    let url = storage("scope")
    ExtensionNewestTracker(storageURL: url).record([chromeA, installer])
    // A reduced scan scope drops the installer from the saved inventory.
    ExtensionNewestTracker(storageURL: url).record([chromeA])
    // Restoring the scope finds the installer missing from the inventory.
    expectEqual(ExtensionNewestTracker(storageURL: url).record([chromeA, installer]), [installer],
                "恢复扫描范围后，范围外的项目重新标为新增")
}

// MARK: - Removal and reinstall

do {
    let url = storage("reinstall")
    ExtensionNewestTracker(storageURL: url).record([chromeA, installer])
    ExtensionNewestTracker(storageURL: url).record([chromeA])
    expectEqual(ExtensionNewestTracker(storageURL: url).record([chromeA, installer]), [installer],
                "移除后重新安装的扩展标为新增")
}

// MARK: - Corrupt, empty and future inventories

do {
    let url = storage("corrupt")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: url)
    let tracker = ExtensionNewestTracker(storageURL: url)
    expectEqual(tracker.record([chromeA, installer]), Set<String>(), "损坏的清单按首次运行处理")
    expectEqual(snapshot(at: url)?.identifiers, [installer, chromeA].sorted(), "损坏的清单被重写")
}

do {
    let url = storage("empty")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let empty = ExtensionInventorySnapshot(identifiers: [])
    try JSONEncoder().encode(empty).write(to: url)
    // The reference treats a present but empty content array as "no previous
    // items", so every current item is new.
    expectEqual(ExtensionNewestTracker(storageURL: url).record([chromeA, installer]),
                [chromeA, installer], "空清单中的现有扩展全部标为新增")
}

do {
    let url = storage("future")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let future = ExtensionInventorySnapshot(version: 99, identifiers: [chromeA])
    try JSONEncoder().encode(future).write(to: url)
    let tracker = ExtensionNewestTracker(storageURL: url)
    expectEqual(tracker.record([chromeA, installer]), Set<String>(), "不兼容版本的清单按首次运行处理")
    expectEqual(snapshot(at: url)?.version, ExtensionInventorySnapshot.currentVersion, "不兼容清单被当前版本覆盖")
}

// MARK: - Empty identifiers and duplicates

do {
    let url = storage("sanitize")
    let tracker = ExtensionNewestTracker(storageURL: url)
    expectEqual(tracker.record(["", chromeA, chromeA]), Set<String>(), "首次运行忽略空标识")
    expectEqual(snapshot(at: url)?.identifiers, [chromeA], "清单忽略空标识并去重")
}

// MARK: - Write failures stay in memory and recover

do {
    let directory = root.appendingPathComponent("readonly", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
    let url = directory.appendingPathComponent("extension-inventory.json")
    let tracker = ExtensionNewestTracker(storageURL: url)
    expectEqual(tracker.record([chromeA]), Set<String>(), "写入失败时仍返回比较结果")
    expect(tracker.lastSaveError != nil, "写入失败被记录")
    expectEqual(tracker.baseline, [chromeA], "写入失败时内存清单仍更新")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    expectEqual(tracker.record([chromeA, installer]), [installer], "目录可写后继续比较")
    expect(tracker.lastSaveError == nil, "写入恢复后清除错误")
    expectEqual(snapshot(at: url)?.identifiers, [installer, chromeA].sorted(), "写入恢复后保存完整清单")
}

print("扩展跨重启检测：\(checks) 项检查，\(failures) 项失败。")
exit(failures == 0 ? 0 : 1)
