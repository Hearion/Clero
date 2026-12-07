import Darwin
import Foundation
import Security

private actor MaintenanceRunner {
    private let userID: uid_t
    private var running = false
    private var lastActivity = ContinuousClock.now

    init(userID: uid_t) { self.userID = userID }

    /// launchd starts the agent again on the next connection, so it does not need to stay resident.
    func isIdle(for duration: Duration) -> Bool {
        !running && ContinuousClock.now - lastActivity >= duration
    }

    func touch() { lastActivity = .now }

    func run(_ operation: MaintenanceAgentService.Operation) async -> (Int32, String) {
        guard !running else { return (-1, "已有维护任务正在执行。") }
        running = true
        defer {
            running = false
            lastActivity = .now
        }
        do {
            let result: CommandResult
            switch operation {
            case .dns:
                let cache = try await command("/usr/bin/dscacheutil", ["-flushcache"], timeout: 30)
                guard cache.status == 0 else { return (cache.status, detail(cache)) }
                result = try await command("/usr/bin/killall", ["-HUP", "mDNSResponder"], timeout: 30)
            case .spotlight:
                result = try await command("/usr/bin/mdutil", ["-E", "/"], timeout: 60)
            case .permissions:
                // Walks the whole home folder; stopping it part-way on a large one leaves the repair half done.
                result = try await command("/usr/sbin/diskutil", ["resetUserPermissions", "/", String(userID)],
                                           timeout: 2 * 60 * 60)
            }
            return (result.status, detail(result))
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    func takeOwnership(path: String, device: UInt64, inode: UInt64, contents: Bool) -> (Int32, String) {
        guard !running else { return (-1, "已有维护任务正在执行。") }
        running = true
        defer {
            running = false
            lastActivity = .now
        }
        // Only an app bundle, never anything macOS itself owns, and only the very folder the user reviewed.
        guard path.hasPrefix("/"), path.hasSuffix(".app"), !path.hasPrefix("/System/"),
              !path.split(separator: "/").contains("..") else { return (-1, "只能移除应用程序。") }
        // Without a password the helper only acts for an administrator, who could do the same with sudo: a
        // standard account must never turn a root-owned bundle a daemon may run into one it can rewrite.
        guard Self.isAdministrator(userID) else { return (-1, "当前账户不是管理员。") }
        // No component of the path may be a symbolic link, not only the bundle itself.
        let bundle = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard bundle >= 0 else { return (-1, "无法打开应用：\(String(cString: strerror(errno)))") }
        defer { close(bundle) }
        var info = stat()
        guard fstat(bundle, &info) == 0, UInt64(info.st_ino) == inode,
              UInt32(truncatingIfNeeded: device) == UInt32(bitPattern: info.st_dev) else {
            return (-1, "应用的位置已变化，请重新检查移除项目。")
        }
        // Installer packages leave root-owned bundles. Another person's app stays theirs: handing it over
        // would let this account rewrite what they run, so that case goes through the password prompt.
        guard info.st_uid == 0 else { return (-1, "应用不属于系统账户。") }
        if contents, let failure = Self.claimFolders(inside: bundle, owner: userID, depth: 0) { return (-1, failure) }
        guard Self.claim(bundle, owner: userID) else {
            return (-1, "无法更改应用的所有者：\(String(cString: strerror(errno)))")
        }
        return (0, "")
    }

    private static func isAdministrator(_ user: uid_t) -> Bool {
        guard let account = getpwuid(user), let admin = getgrnam("admin") else { return false }
        let adminID = Int32(bitPattern: admin.pointee.gr_gid)
        var groups = [Int32](repeating: 0, count: 256)
        var count = Int32(groups.count)
        guard getgrouplist(account.pointee.pw_name, Int32(bitPattern: account.pointee.pw_gid),
                           &groups, &count) == 0 else { return false }
        return groups.prefix(Int(count)).contains(adminID)
    }

    private static func claim(_ folder: Int32, owner: uid_t) -> Bool {
        var info = stat()
        guard fstat(folder, &info) == 0, fchown(folder, owner, gid_t.max) == 0 else { return false }
        return fchmod(folder, (info.st_mode & 0o7777) | 0o700) == 0
    }

    /// Deleting a file needs write access to the folder holding it, not to the file, so only folders change
    /// hands. Files keep their owner: a hard link planted in the bundle can then never hand a system file
    /// over. Folders are reached through descriptors opened without following links, children before their
    /// parent, so nothing on the way can be swapped while it still belongs to another account.
    private static func claimFolders(inside parent: Int32, owner: uid_t, depth: Int) -> String? {
        guard depth < 64 else { return "应用的文件夹层级过深。" }
        let listing = dup(parent)
        guard listing >= 0, let directory = fdopendir(listing) else {
            if listing >= 0 { close(listing) }
            return "无法读取应用内容：\(String(cString: strerror(errno)))"
        }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            guard entry.pointee.d_type == DT_DIR else { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            guard name != ".", name != ".." else { continue }
            let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { continue }
            defer { close(child) }
            if let failure = claimFolders(inside: child, owner: owner, depth: depth + 1) { return failure }
            guard claim(child, owner: owner) else {
                return "无法更改应用内容的所有者：\(String(cString: strerror(errno)))"
            }
        }
        return nil
    }

    private func command(_ path: String, _ arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        try await ProcessCommand.run(URL(fileURLWithPath: path), arguments: arguments,
                                     environment: ["LC_ALL": "C", "HOME": "/var/root",
                                                   "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                                     timeout: timeout)
    }

    private func detail(_ result: CommandResult) -> String {
        result.error.isEmpty ? String(decoding: result.data.suffix(2_048), as: UTF8.self) : result.error
    }
}

private final class MaintenanceAgent: NSObject, NSXPCListenerDelegate, MaintenanceAgentProtocol {
    let userID: uid_t
    let runner: MaintenanceRunner

    init(userID: uid_t) {
        self.userID = userID
        self.runner = MaintenanceRunner(userID: userID)
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == userID else { return false }
        connection.exportedInterface = NSXPCInterface(with: MaintenanceAgentProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func ping(reply: @escaping (Int32) -> Void) {
        Task { await runner.touch() }
        reply(MaintenanceAgentService.version)
    }

    func perform(_ name: String, reply: @escaping (Int32, String) -> Void) {
        guard let operation = MaintenanceAgentService.Operation(rawValue: name) else {
            reply(-1, "不支持此维护任务。")
            return
        }
        Task {
            let (status, detail) = await runner.run(operation)
            reply(status, detail)
        }
    }

    func takeOwnership(_ path: String, device: UInt64, inode: UInt64, contents: Bool,
                       reply: @escaping (Int32, String) -> Void) {
        Task {
            let (status, detail) = await runner.takeOwnership(path: path, device: device, inode: inode, contents: contents)
            reply(status, detail)
        }
    }
}

// launchd passes a UID and code-signing requirement from the root-owned manifest.
let arguments = CommandLine.arguments
guard geteuid() == 0, arguments.count == 3, let userID = uid_t(arguments[1]), userID != 0 else { exit(1) }
let requirement = arguments[2]
var parsedRequirement: SecRequirement?
guard SecRequirementCreateWithString(requirement as CFString, [], &parsedRequirement) == errSecSuccess else { exit(1) }
private let agent = MaintenanceAgent(userID: userID)
let listener = NSXPCListener(machServiceName: MaintenanceAgentService.name)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = agent
listener.resume()
// Exit after two quiet minutes instead of keeping a root process around for the rest of the session.
Task.detached {
    while true {
        try? await Task.sleep(for: .seconds(30))
        if await agent.runner.isIdle(for: .seconds(120)) { exit(0) }
    }
}
withExtendedLifetime(agent) { dispatchMain() }
