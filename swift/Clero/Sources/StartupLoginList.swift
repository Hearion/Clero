import Darwin
import Foundation
import StartupLoginBridge

struct StartupLoginItem {
    struct Registration: Codable, Equatable {
        let name: String
        let url: URL?
        let hidden: Bool?
        let previous: UInt32?
        let applicationIdentifier: String?

        init(name: String, url: URL?, hidden: Bool?, previous: UInt32?, applicationIdentifier: String? = nil) {
            self.name = name
            self.url = url
            self.hidden = hidden
            self.previous = previous
            self.applicationIdentifier = applicationIdentifier
        }

        static func identifier(at url: URL?) -> String? {
            guard let url, isApplicationURL(url), let identifier = applicationInfo(at: url)?["CFBundleIdentifier"] as? String,
                  !identifier.isEmpty else { return nil }
            return identifier.lowercased()
        }

        func verifyRestorationTarget() throws {
            guard let url, Self.isApplicationURL(url) else { return }
            guard let info = Self.applicationInfo(at: url) else {
                throw StartupError("找不到原登录项的应用程序。")
            }
            if let applicationIdentifier, (info["CFBundleIdentifier"] as? String)?.lowercased() != applicationIdentifier {
                throw StartupError("登录项路径上的应用已更改。请检查原安装位置。")
            }
        }

        private static func isApplicationURL(_ url: URL) -> Bool {
            url.isFileURL && url.pathExtension.lowercased() == "app"
        }

        private static func applicationInfo(at url: URL) -> [String: Any]? {
            let bundle = url.resolvingSymlinksInPath()
            guard FileIdentity(bundle)?.isDirectory == true,
                  let info = Scanner.shared.bundleInfo(at: bundle)
                      ?? NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any],
                  (info["CFBundlePackageType"] as? String ?? "APPL") == "APPL" else { return nil }
            return info
        }
    }

    let id: UInt32?
    let registration: Registration

    var row: StartupRecord {
        let url = registration.url
        let identifier = url?.absoluteString ?? id.map { "登录项 \($0)" } ?? registration.name
        let key = id.map { "login|\($0)" } ?? "disabled-login|\(identifier)"
        return StartupRecord(name: registration.name, identifier: identifier, path: url?.isFileURL == true ? url : nil,
            kind: .userLogin, enabled: id != nil, running: nil, program: url.map { $0.isFileURL ? $0.path : $0.absoluteString },
            owner: nil, action: .login(self), key: key)
    }
}

struct StartupLoginList {
    let home: URL

    private var disabledPath: URL {
        home.appendingPathComponent("Library/Application Support/Clero/disabled-login-items.json")
    }

    private func readDisabled() throws -> [StartupLoginItem.Registration] {
        let data: Data
        do {
            data = try Data(contentsOf: disabledPath)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return []
        }
        return try JSONDecoder().decode([StartupLoginItem.Registration].self, from: data)
    }

    private func saveDisabled(_ entries: [StartupLoginItem.Registration]) throws {
        try FileManager.default.createDirectory(at: disabledPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: disabledPath, options: .atomic)
    }

    private func withMutation(_ action: () throws -> Void) throws {
        let directory = disabledPath.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = directory.appendingPathComponent("disabled-login-items.lock").path
        let descriptor = Darwin.open(lock, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw StartupError("另一个 Clero 实例正在修改用户登录项。") }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        try action()
    }

    func rows() throws -> (items: [StartupRecord], note: String?) {
        let list = try LegacyUserLoginList()
        let counts = Dictionary(grouping: list.entries.compactMap { $0.registration.url }, by: { $0 })
        let active = list.entries.map { item in
            var row = item.row
            if let url = item.registration.url, counts[url]?.count == 1 {
                row.key = "login|\(url.absoluteString)"
            }
            return row
        }
        let saved: [StartupLoginItem.Registration]
        do { saved = try readDisabled() }
        catch { return (active, "无法读取已停用的用户登录项。\(error.localizedDescription)") }
        let inactive = saved.filter { entry in
            guard let url = entry.url else { return false }
            return counts[url] == nil
        }.map { registration in
            var row = StartupLoginItem(id: nil, registration: registration).row
            if let url = registration.url { row.key = "login|\(url.absoluteString)" }
            return row
        }
        return (active + inactive, nil)
    }

    func setEnabled(_ enabled: Bool, item: StartupLoginItem) throws {
        guard let url = item.registration.url else { throw StartupError("登录项缺少可恢复的目标。") }
        try withMutation {
            let saved = try readDisabled()
            let list = try LegacyUserLoginList()
            var remaining = saved.filter { $0.url != url }
            if enabled {
                guard item.id == nil, saved.contains(item.registration) else {
                    throw StartupError("此登录项的停用记录已更改，请重新扫描。")
                }
                try list.insert(item.registration)
                try saveDisabled(remaining)
            } else {
                let current = try list.matching(item)
                guard list.entries.filter({ $0.registration.url == url }).count == 1 else {
                    throw StartupError("此目标在用户登录项中存在多个注册。可在系统设置中检查这些项目。")
                }
                remaining.append(current.registration)
                try removeActive(current, from: list, saved: saved, updated: remaining)
            }
        }
    }

    func remove(_ item: StartupLoginItem) throws {
        try withMutation {
            let saved = try readDisabled()
            let remaining = saved.filter { item.registration.url == nil || $0.url != item.registration.url }
            if item.id != nil {
                let list = try LegacyUserLoginList()
                let current = try list.matching(item)
                try removeActive(current, from: list, saved: saved, updated: remaining)
            } else {
                guard item.registration.url != nil, saved.contains(item.registration) else {
                    throw StartupError("此登录项的停用记录已更改，请重新扫描。")
                }
                try saveDisabled(remaining)
            }
        }
    }

    private func removeActive(_ item: StartupLoginItem, from list: LegacyUserLoginList,
                              saved: [StartupLoginItem.Registration], updated: [StartupLoginItem.Registration]) throws {
        if updated != saved { try saveDisabled(updated) }
        do { try list.remove(item) }
        catch let operation {
            if updated != saved {
                do { try saveDisabled(saved) }
                catch { throw StartupError("\(operation.localizedDescription)\n恢复本地记录失败。\(error.localizedDescription)") }
            }
            throw operation
        }
    }
}

// ServiceManagement controls the calling app's own services. The legacy Core
// Services API is used for the current user's general login list.
private struct LegacyUserLoginList {
    let entries: [StartupLoginItem]

    init() throws {
        guard let items = OrganizerCopyLoginItems() as? [[String: Any]] else {
            throw StartupError("当前用户的登录项清单无法读取。")
        }
        var previous: UInt32?
        entries = items.compactMap { item in
            guard let id = (item["id"] as? NSNumber)?.uint32Value else { return nil }
            let name = item["name"] as? String ?? ""
            let url = item["url"] as? URL
            let hidden = item["hidden"] as? Bool
            let entry = StartupLoginItem(id: id, registration: .init(
                name: name.isEmpty ? "登录项 \(id)" : name, url: url, hidden: hidden, previous: previous,
                applicationIdentifier: StartupLoginItem.Registration.identifier(at: url)))
            previous = id
            return entry
        }
    }

    func matching(_ entry: StartupLoginItem) throws -> StartupLoginItem {
        guard let id = entry.id,
              let current = entries.first(where: { $0.id == id }),
              current.registration.url == entry.registration.url,
              entry.registration.url != nil || current.registration.name == entry.registration.name else {
            throw StartupError("登录项目标已更改，请重新扫描。")
        }
        if let expected = entry.registration.applicationIdentifier, current.registration.applicationIdentifier != expected {
            throw StartupError("登录项路径上的应用已更改，请重新扫描。")
        }
        return current
    }

    func remove(_ entry: StartupLoginItem) throws {
        guard let id = entry.id else { throw StartupError("登录项目标已更改，请重新扫描。") }
        let result = OrganizerRemoveLoginItem(id, entry.registration.url.map { $0 as CFURL },
                                              entry.registration.name as CFString)
        guard result == 0 else { throw StartupError("macOS 无法移除登录项。错误 \(result)。") }
    }

    func insert(_ registration: StartupLoginItem.Registration) throws {
        guard let url = registration.url else { throw StartupError("无法恢复没有有效目标的登录项。") }
        try registration.verifyRestorationTarget()
        if entries.contains(where: { $0.registration.url == url }) { return }
        let hidden: CFBoolean? = registration.hidden.map { $0 ? kCFBooleanTrue : kCFBooleanFalse } ?? nil
        let result = OrganizerInsertLoginItem(url as CFURL, registration.name as CFString, hidden,
                                              registration.previous ?? 0, registration.previous != nil)
        guard result == 0 else {
            throw StartupError("macOS 无法注册登录项。错误 \(result)。")
        }
    }
}
