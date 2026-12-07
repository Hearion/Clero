import Foundation
import Security
import SQLite3

struct AppPermissionCategory: Identifiable, Hashable {
    enum Section: String, CaseIterable {
        case system = "系统权限"
        case files = "文件和文件夹"
    }

    let id: String
    let title: String
    let settings: String
    let resetService: String?
    let section: Section

    init(_ id: String, _ title: String, _ settings: String, reset: String? = nil, section: Section = .system) {
        self.id = id
        self.title = title
        self.settings = settings
        resetService = reset
        self.section = section
    }

    static let catalog: [Self] = [
        .init("Camera", "摄像头", "Camera", reset: "Camera"),
        .init("Microphone", "麦克风", "Microphone", reset: "Microphone"),
        .init("ScreenCapture", "屏幕录制", "ScreenCapture", reset: "ScreenCapture"),
        .init("AudioCapture", "系统音频录制", "AudioCapture"),
        .init("Photos", "照片", "Photos", reset: "Photos"),
        .init("AddressBook", "通讯录", "Contacts", reset: "AddressBook"),
        .init("Calendar", "日历", "Calendars", reset: "Calendar"),
        .init("Reminders", "提醒事项", "Reminders", reset: "Reminders"),
        .init("MediaLibrary", "媒体资料库", "Media", reset: "MediaLibrary"),
        .init("Accessibility", "辅助功能", "Accessibility", reset: "Accessibility"),
        .init("ListenEvent", "输入监控", "ListenEvent", reset: "ListenEvent"),
        .init("AppleEvents", "自动化", "Automation", reset: "AppleEvents"),
        .init("BluetoothAlways", "蓝牙", "Bluetooth", reset: "BluetoothAlways"),
        .init("SpeechRecognition", "语音识别", "SpeechRecognition", reset: "SpeechRecognition"),
        .init("DeveloperTool", "开发者工具", "DevTools"),
        .init("FocusStatus", "专注模式状态", "Focus"),
        .init("Motion", "运动与健身", "Motion"),
        .init("WebBrowserPublicKeyCredential", "通行密钥访问", "PasskeyAccess"),
        .init("SystemPolicyAllFiles", "完全磁盘访问权限", "AllFiles", reset: "SystemPolicyAllFiles", section: .files),
        .init("SystemPolicyDesktopFolder", "桌面文件夹", "FilesAndFolders", reset: "SystemPolicyDesktopFolder", section: .files),
        .init("SystemPolicyDocumentsFolder", "文稿文件夹", "FilesAndFolders", reset: "SystemPolicyDocumentsFolder", section: .files),
        .init("SystemPolicyDownloadsFolder", "下载文件夹", "FilesAndFolders", reset: "SystemPolicyDownloadsFolder", section: .files),
        .init("SystemPolicyNetworkVolumes", "网络卷", "FilesAndFolders", reset: "SystemPolicyNetworkVolumes", section: .files),
        .init("SystemPolicyRemovableVolumes", "可移动卷", "FilesAndFolders", reset: "SystemPolicyRemovableVolumes", section: .files),
        .init("SystemPolicyAppBundles", "应用管理", "AppBundles", section: .files),
    ]

    static let aliases = ["ContactsFull": "AddressBook", "ContactsLimited": "AddressBook", "PhotosAdd": "Photos"]

    static let settingsPrefix = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_"
}

struct AppPermissionSubject: Hashable {
    let bundleID: String
    let bundles: [URL]

    var canReset: Bool {
        !bundleID.isEmpty && !bundleID.hasPrefix("-") &&
            bundleID.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    var executablePaths: [String] {
        let paths = bundles.flatMap { bundle in
            [bundle, BundleInfo.executableURL(at: bundle)].compactMap { $0 }
        }
        return Set(paths.flatMap { [$0.path, $0.standardizedFileURL.resolvingSymlinksInPath().path] }).sorted()
    }
}

struct AppPermissionRow: Identifiable, Equatable {
    let category: AppPermissionCategory
    let authorization: String
    let recipients: [String]
    let resetService: String?

    var id: String { category.id }
}

struct AppPermissionSnapshot {
    let rows: [AppPermissionRow]
    let readStores: Int
    /// The stores that exist. A store that is not there is not one Clero failed to read.
    let storeCount: Int
    /// The per-user store does not exist: newer macOS versions keep personal grants (camera, microphone,
    /// folders) where no app can read them, so they are only visible in System Settings.
    var personalStoreMissing = false
}

enum ApplicationPermissions {
    private static let stores = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
        URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db"),
    ]

    private struct Entry: Hashable {
        let service: String
        let clientPath: String?
        let value: Int32
        let managed: Bool
        let requirement: Data?
        let recipient: String?
    }

    static func read(_ subject: AppPermissionSubject, databases: [URL]? = nil) -> AppPermissionSnapshot {
        let candidates = databases ?? stores
        // Only a store that is reported as absent is left out; one that cannot even be looked at counts as unread.
        let locations = candidates.filter { url in
            var information = stat()
            return stat(url.path, &information) == 0 || errno != ENOENT
        }
        let personalMissing = databases == nil && !locations.contains(stores[0])
        let paths = subject.executablePaths
        let sources = locations.compactMap { access(in: $0, subject: subject, paths: paths) }
        var validation = [Data: [URL: Bool]]()
        return snapshot(subject, sources: sources, storeCount: locations.count, personalMissing: personalMissing,
                        validation: &validation)
    }

    /// Every subject at once, for sorting the application list: each store is opened and read once rather
    /// than once per app, and signing checks are shared between apps.
    static func readAll(_ subjects: [AppPermissionSubject], databases: [URL]? = nil,
                        isCancelled: () -> Bool = { false }) -> [AppPermissionSnapshot] {
        let locations = (databases ?? stores).filter { url in
            var information = stat()
            return stat(url.path, &information) == 0 || errno != ENOENT
        }
        let personalMissing = databases == nil && !locations.contains(stores[0])
        let indexes = locations.compactMap(allAccess(in:))
        var validation = [Data: [URL: Bool]]()
        var snapshots: [AppPermissionSnapshot] = []
        for subject in subjects {
            if isCancelled() { break }
            let sources = indexes.map { index in
                (index[ClientKey(path: false, client: subject.bundleID)] ?? [])
                    + subject.executablePaths.flatMap { index[ClientKey(path: true, client: $0)] ?? [] }
            }
            snapshots.append(snapshot(subject, sources: sources, storeCount: locations.count,
                                      personalMissing: personalMissing, validation: &validation))
        }
        return snapshots
    }

    /// Size, time and inode of each store and its write-ahead log: an unchanged stamp means unchanged grants.
    static func storeStamp() -> [Int64] {
        stores.flatMap { [$0.path, $0.path + "-wal"] }.flatMap { path -> [Int64] in
            var information = stat()
            guard stat(path, &information) == 0 else { return [-1, Int64(errno)] }
            return [Int64(information.st_size), Int64(information.st_mtimespec.tv_sec),
                    Int64(information.st_mtimespec.tv_nsec), Int64(bitPattern: UInt64(information.st_ino))]
        }
    }

    private struct ClientKey: Hashable {
        let path: Bool
        let client: String
    }

    private static func snapshot(_ subject: AppPermissionSubject, sources: [[Entry]], storeCount: Int,
                                 personalMissing: Bool, validation: inout [Data: [URL: Bool]]) -> AppPermissionSnapshot {
        var categories: [String: Set<Entry>] = [:]
        for item in sources.joined() {
            if let requirement = item.requirement {
                let candidates = item.clientPath.map { [URL(fileURLWithPath: $0)] } ?? subject.bundles
                let matches = candidates.contains { url in
                    if let cached = validation[requirement]?[url] { return cached }
                    let valid = matchesSigningRequirement(requirement, at: url)
                    validation[requirement, default: [:]][url] = valid
                    return valid
                }
                if !matches { continue }
            }
            let category = AppPermissionCategory.aliases[item.service] ?? item.service
            categories[category, default: []].insert(item)
        }
        let rows = AppPermissionCategory.catalog.compactMap { category -> AppPermissionRow? in
            guard let grants = categories[category.id], !grants.isEmpty else { return nil }
            let managed = grants.contains(where: \.managed)
            let canReset = subject.canReset && !managed &&
                grants.allSatisfy { $0.clientPath == nil && $0.service == category.resetService }
            let status = managed ? "由组织管理" : grants.allSatisfy { $0.value == 3 } ? "有限访问" : "已授权"
            return AppPermissionRow(category: category, authorization: status,
                                    recipients: Set(grants.compactMap(\.recipient)).sorted(),
                                    resetService: canReset ? category.resetService : nil)
        }
        return AppPermissionSnapshot(rows: rows, readStores: sources.count, storeCount: storeCount,
                                     personalStoreMissing: personalMissing)
    }

    /// Every app and path row of one store, by client.
    private static func allAccess(in url: URL) -> [ClientKey: [Entry]]? {
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard opened == SQLITE_OK, let handle else { return nil }
        sqlite3_busy_timeout(handle, 700)
        let query = """
            SELECT service, CASE WHEN client_type = 1 THEN client END, auth_value,
                   auth_reason, policy_id, csreq, indirect_object_identifier, client_type, client
            FROM access
            WHERE client_type IN (0, 1)
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var index: [ClientKey: [Entry]] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let entry = entry(statement), let client = columnText(statement, 8) {
                index[ClientKey(path: sqlite3_column_int(statement, 7) == 1, client: client), default: []].append(entry)
            }
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? index : nil
    }

    private static func entry(_ statement: OpaquePointer) -> Entry? {
        let value = sqlite3_column_int(statement, 2)
        guard value == 2 || value == 3, let name = columnText(statement, 0), name.hasPrefix("kTCCService") else { return nil }
        let size = Int(sqlite3_column_bytes(statement, 5))
        let requirement = size > 0 ? sqlite3_column_blob(statement, 5).map { Data(bytes: $0, count: size) } : nil
        let recipient = columnText(statement, 6).flatMap { $0.isEmpty || $0 == "UNUSED" ? nil : $0 }
        let managed = sqlite3_column_int(statement, 3) == 6 || sqlite3_column_type(statement, 4) != SQLITE_NULL
        return Entry(service: String(name.dropFirst("kTCCService".count)), clientPath: columnText(statement, 1),
                     value: value, managed: managed, requirement: requirement, recipient: recipient)
    }

    private static func access(in url: URL, subject: AppPermissionSubject, paths: [String]) -> [Entry]? {
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard opened == SQLITE_OK, let handle else { return nil }
        sqlite3_busy_timeout(handle, 700)
        let placeholders = Array(repeating: "?", count: max(1, paths.count)).joined(separator: ", ")
        let query = """
            SELECT service, CASE WHEN client_type = 1 THEN client END, auth_value,
                   auth_reason, policy_id, csreq, indirect_object_identifier
            FROM access
            WHERE (client_type = 0 AND client = ?) OR (client_type = 1 AND client IN (\(placeholders)))
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, subject.bundleID, -1, transient) == SQLITE_OK else { return nil }
        for (index, path) in paths.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 2), path, -1, transient) == SQLITE_OK else { return nil }
        }
        var entries: [Entry] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let entry = entry(statement) { entries.append(entry) }
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? entries : nil
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(statement, index).map { String(cString: $0) }
    }

    private static func matchesSigningRequirement(_ data: Data, at url: URL) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithData(data as CFData, [], &requirement) == errSecSuccess, let requirement else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSBasicValidateOnly) | UInt32(kSecCSDoNotValidateResources) | (1 << 29))
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
