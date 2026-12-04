import Darwin
import Foundation
import ServiceManagement

enum StartupKind: String, CaseIterable, Identifiable {
    case userLogin = "用户登录项"
    case appLogin = "应用程序登录项"
    case launchAgent = "启动代理"
    case launchDaemon = "系统监控程序"

    var id: String { rawValue }
}

enum StartupAction {
    case agent(StartupAgent)
    case login(StartupLoginItem)

    var canToggle: Bool {
        switch self {
        case .agent: return true
        case .login(let login): return login.registration.url != nil
        }
    }
}

enum StartupLabelConflict: Equatable {
    case differentPlist(URL)
    case unverifiedSource

    var summary: String {
        switch self {
        case .differentPlist: return "同标识符已从其他位置加载"
        case .unverifiedSource: return "同标识符已加载，无法确认来源"
        }
    }
}

struct StartupRecord: Identifiable {
    var id: String { key ?? kind.rawValue + "|" + (path?.path ?? identifier) }
    let name: String
    let identifier: String
    let path: URL?
    let kind: StartupKind
    var enabled: Bool?
    var running: Bool?
    let program: String?
    let owner: String?
    let action: StartupAction?
    var key: String? = nil
    var loaded: Bool? = nil
    var labelConflict: StartupLabelConflict? = nil
    var backgroundAuthorization: SMAppService.Status? = nil
    var ownerTarget: RemovalTarget? = nil
    var size: Int64 = 0
}

struct StartupError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

private struct LaunchJob: Decodable {
    private struct SessionTypes: Decodable {
        let values: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) { values = [value] }
            else { values = try container.decode([String].self) }
        }
    }

    let label: String
    let program: String?
    let programArguments: [String]?
    let bundleProgram: String?
    let disabled: Bool?
    private let sessionTypes: SessionTypes?

    var preferredAgentDomain: String {
        let sessions = sessionTypes?.values ?? []
        return sessions.contains("Background") && !sessions.contains("Aqua") ? Launchd.userDomain : Launchd.guiDomain
    }

    func executable(in bundle: URL? = nil) -> String? {
        if let bundleProgram, let bundle {
            let parts = bundleProgram.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
            let executable = bundle.appendingPathComponent(bundleProgram)
            return FileIdentity(executable)?.isDirectory == false ? executable.path : nil
        }
        return program ?? programArguments?.first
    }

    enum CodingKeys: String, CodingKey {
        case label = "Label", program = "Program", programArguments = "ProgramArguments"
        case bundleProgram = "BundleProgram", disabled = "Disabled"
        case sessionTypes = "LimitLoadToSessionType"
    }

    static func validLabel(_ label: String) -> Bool {
        !label.isEmpty && !label.contains("/") && label.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

private enum Launchd {
    struct Output {
        let status: Int32
        let text: String

        func requireSuccess() throws {
            if status != 0 {
                throw StartupError(text.isEmpty ? "launchctl 返回错误 \(status)。" : text)
            }
        }
    }

    struct Service {
        let path: URL?
        let running: Bool?
        let pid: pid_t?
        let programIdentifier: String?
        let parentIdentifier: String?
        let parentVersion: String?

        func matchesPath(_ expected: URL) -> Bool {
            guard let path else { return false }
            return Launchd.samePath(path, expected)
        }

        func otherPlist(than expected: URL) -> URL? {
            guard let path, expected.pathExtension.lowercased() == "plist", path.pathExtension.lowercased() == "plist",
                  !matchesPath(expected) else { return nil }
            return path
        }

        func matchesRunningExecutable(_ expected: URL) -> Bool {
            guard running == true, let pid, pid > 0 else { return false }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
            return Launchd.samePath(URL(fileURLWithPath: String(cString: path)), expected)
        }
    }

    static var guiDomain: String { "gui/\(getuid())" }
    static var userDomain: String { "user/\(getuid())" }

    static func agentDomains(preferred: String) -> [String] {
        [preferred, preferred == userDomain ? guiDomain : userDomain]
    }

    static func samePath(_ first: URL, _ second: URL) -> Bool {
        first.resolvingSymlinksInPath().path == second.resolvingSymlinksInPath().path
    }

    static func run(_ arguments: [String]) throws -> Output {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Output(status: process.terminationStatus, text: text)
    }

    static func command(_ arguments: String...) throws {
        try run(arguments).requireSuccess()
    }

    static func overrides(_ domain: String) throws -> [String: Bool] {
        let output = try run(["print-disabled", domain])
        try output.requireSuccess()
        var values: [String: Bool] = [:]
        for line in output.text.components(separatedBy: .newlines) {
            let pair = line.components(separatedBy: " => ")
            guard pair.count == 2 else { continue }
            let label = pair[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            switch pair[1].trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespaces)) {
            case "disabled", "true": values[label] = false
            case "enabled", "false": values[label] = true
            default: continue
            }
        }
        return values
    }

    static func service(_ domain: String, _ label: String) throws -> Service? {
        let output = try run(["print", "\(domain)/\(label)"])
        if output.status != 0 && (output.status == 113 || output.text.contains("Could not find service") ||
            output.text.contains("Could not find domain for")) {
            return nil
        }
        try output.requireSuccess()
        var path: URL?
        var running: Bool?
        var pid: pid_t?
        var programIdentifier: String?
        var parentIdentifier: String?
        var parentVersion: String?
        for line in output.text.components(separatedBy: .newlines)
            where line.hasPrefix("\t") && !line.hasPrefix("\t\t") {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("path = /") {
                path = URL(fileURLWithPath: String(field.dropFirst(7)))
            }
            if field == "state = running" { running = true }
            if field == "state = not running" { running = false }
            if field.hasPrefix("pid = ") { pid = pid_t(field.dropFirst(6)) }
            if field.hasPrefix("program identifier = ") {
                programIdentifier = field.dropFirst("program identifier = ".count).split(separator: " ").first.map(String.init)
            }
            if field.hasPrefix("parent bundle identifier = ") {
                parentIdentifier = String(field.dropFirst("parent bundle identifier = ".count))
            }
            if field.hasPrefix("parent bundle version = ") {
                parentVersion = String(field.dropFirst("parent bundle version = ".count))
            }
        }
        return Service(path: path, running: running, pid: pid, programIdentifier: programIdentifier,
                       parentIdentifier: parentIdentifier, parentVersion: parentVersion)
    }
}

struct StartupAgent {
    let label: String
    let domain: String
    let target: RemovalTarget
    let contents: Data
    let size: Int64

    private func verify(home: URL) throws -> LaunchJob {
        guard [Launchd.guiDomain, Launchd.userDomain].contains(domain), LaunchJob.validLabel(label),
              target.url.deletingLastPathComponent().path == home.appendingPathComponent("Library/LaunchAgents").path,
              target.isCurrent else {
            throw StartupError("启动项的位置已更改，请重新扫描。")
        }
        let current = try Data(contentsOf: target.url)
        guard current == contents else { throw StartupError("启动项文件已修改，请重新扫描。") }
        let job = try PropertyListDecoder().decode(LaunchJob.self, from: current)
        guard job.label == label else { throw StartupError("启动项标识符已更改，请重新扫描。") }
        return job
    }

    private func matchesLoadedService(in domain: String, allowOtherPlist: Bool) throws -> Bool {
        guard let loaded = try Launchd.service(domain, label) else { return false }
        if loaded.matchesPath(target.url) { return true }
        if let other = loaded.otherPlist(than: target.url) {
            if allowOtherPlist { return false }
            throw StartupError(StartupLabelConflict.differentPlist(other).summary + "。")
        }
        throw StartupError(StartupLabelConflict.unverifiedSource.summary + "。")
    }

    private func loadedDomains(allowOtherPlist: Bool = false) throws -> [String] {
        try Launchd.agentDomains(preferred: domain).filter {
            try matchesLoadedService(in: $0, allowOtherPlist: allowOtherPlist)
        }
    }

    private func stop(in domains: [String], allowOtherPlist: Bool = false) throws {
        for scope in domains where try matchesLoadedService(in: scope, allowOtherPlist: allowOtherPlist) {
            try Launchd.command("bootout", "\(scope)/\(label)")
        }
    }

    private func restoreLoadedDomains(_ domains: [String], home: URL) throws {
        guard !domains.isEmpty else { return }
        _ = try verify(home: home)
        let current = try loadedDomains(allowOtherPlist: true)
        for scope in domains where !current.contains(scope) {
            try Launchd.command("bootstrap", scope, target.url.path)
        }
    }

    func setEnabled(_ enabled: Bool, home: URL) throws {
        let job = try verify(home: home)
        let loaded = try loadedDomains()
        let configurationDomain = loaded.first ?? domain
        let service = "\(configurationDomain)/\(label)"
        let previous = try Launchd.overrides(configurationDomain)[label] ?? !(job.disabled ?? false)
        try Launchd.command(enabled ? "enable" : "disable", service)
        do {
            if enabled && loaded.isEmpty {
                _ = try verify(home: home)
                if try loadedDomains().isEmpty { try Launchd.command("bootstrap", domain, target.url.path) }
            }
            if !enabled { try stop(in: loadedDomains()) }
        } catch let operation {
            do {
                try Launchd.command(previous ? "enable" : "disable", service)
                try restoreLoadedDomains(loaded, home: home)
            } catch { throw StartupError("\(operation.localizedDescription)\n恢复先前的启用状态失败。\(error.localizedDescription)") }
            throw operation
        }
    }

    func remove(home: URL) throws -> RemovalEntry {
        _ = try verify(home: home)
        let loaded = try loadedDomains(allowOtherPlist: true)
        var location: NSURL?
        do {
            try stop(in: loaded, allowOtherPlist: true)
            _ = try verify(home: home)
            guard try loadedDomains(allowOtherPlist: true).isEmpty else {
                throw StartupError("所选启动代理已重新加载，请重新检查后移除。")
            }
            try FileManager.default.trashItem(at: target.url, resultingItemURL: &location)
        } catch let operation {
            do { try restoreLoadedDomains(loaded, home: home) }
            catch { throw StartupError("\(operation.localizedDescription)\n重新加载启动项失败。\(error.localizedDescription)") }
            throw operation
        }
        return RemovalEntry(id: UUID(), session: UUID(), date: Date(), size: size,
            original: target, trashed: location.flatMap { RemovalTarget($0 as URL) }, restored: false)
    }
}

struct StartupInventory {
    var items: [StartupRecord] = []
    var notes: [String] = []

    static func read(apps: [AppRecord], home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let gui = Launchd.guiDomain
        let guiStates = try? Launchd.overrides(gui)
        let overridesByDomain = [
            gui: guiStates,
            Launchd.userDomain: try? Launchd.overrides(Launchd.userDomain),
            "system": try? Launchd.overrides("system"),
        ].compactMapValues { $0 }
        let roots: [(URL, StartupKind, Bool)] = [
            (home.appendingPathComponent("Library/LaunchAgents"), .launchAgent, true),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .launchAgent, false),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .launchDaemon, false),
        ]
        var inventory = Self()
        var runtime = StartupRuntimeProbe()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey]
        for (root, kind, personal) in roots {
            let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
            for url in entries where url.pathExtension == "plist" {
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink == false,
                      let data = try? Data(contentsOf: url),
                      let job = try? PropertyListDecoder().decode(LaunchJob.self, from: data),
                      LaunchJob.validLabel(job.label) else { continue }
                let status = runtime.jobStatus(job, kind: kind, path: url)
                let states = overridesByDomain[status.domain]
                let enabled = status.labelConflict == nil ? states.map { $0[job.label] ?? !(job.disabled ?? false) } : nil
                let target = personal && states != nil && status.labelConflict != .unverifiedSource ? RemovalTarget(url) : nil
                let action = target.map {
                    StartupAction.agent(StartupAgent(label: job.label, domain: status.domain, target: $0, contents: data,
                        size: Int64(values.totalFileAllocatedSize ?? 0)))
                }
                let namedApplication = (job.programArguments ?? []).compactMap(application(containing:)).last
                let owner = namedApplication ?? job.executable().flatMap(application(containing:))
                inventory.items.append(StartupRecord(name: namedApplication.map(displayName) ?? job.label,
                    identifier: job.label, path: url, kind: kind, enabled: enabled, running: status.running,
                    program: job.executable(), owner: owner.map(displayName), action: action, loaded: status.loaded,
                    labelConflict: status.labelConflict, backgroundAuthorization: SMAppService.statusForLegacyPlist(at: url),
                    ownerTarget: owner))
            }
        }
        do {
            let login = try StartupLoginList(home: home).rows()
            inventory.items += login.items
            if let note = login.note { inventory.notes.append(note) }
        }
        catch { inventory.notes.append(error.localizedDescription) }
        inventory.items += embeddedItems(in: apps, enabled: guiStates, runtime: &runtime)
        var known: Set<String> = []
        inventory.items = inventory.items.filter { known.insert($0.id).inserted }
            .map(measure).sorted(by: namePrecedes)
        return inventory
    }

    func includingBackgroundDiagnostics() async -> Self {
        var inventory = self
        do {
            let records = try await BackgroundStartup.records()
            let reported = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var known = Set(inventory.items.map(\.id))
            for index in inventory.items.indices
                where inventory.items[index].enabled == nil && inventory.items[index].labelConflict == nil {
                inventory.items[index].enabled = reported[inventory.items[index].id]?.enabled
            }
            for record in records where known.insert(record.id).inserted {
                try Task.checkCancellation()
                inventory.items.append(Self.measure(record))
            }
            inventory.items.sort(by: Self.namePrecedes)
        } catch is CancellationError {
            return self
        } catch {
            inventory.notes.append(error.localizedDescription)
        }
        return inventory
    }

    private static func measure(_ item: StartupRecord) -> StartupRecord {
        var item = item
        if let path = item.path, FileIdentity(path) != nil {
            item.size = FileMeasurement.read(at: path, using: .default).bytes
        }
        return item
    }

    private static func namePrecedes(_ first: StartupRecord, _ second: StartupRecord) -> Bool {
        first.name.localizedStandardCompare(second.name) == .orderedAscending
    }

    private static func application(containing absolutePath: String) -> RemovalTarget? {
        guard absolutePath.hasPrefix("/") else { return nil }
        let resolved = URL(fileURLWithPath: absolutePath).resolvingSymlinksInPath()
        guard FileIdentity(resolved) != nil else { return nil }
        let parts = (absolutePath as NSString).pathComponents
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for part in parts.dropFirst() {
            current.appendPathComponent(part)
            if current.pathExtension.lowercased() == "app" {
                let bundle = current.resolvingSymlinksInPath()
                if resolved.path == bundle.path || resolved.path.hasPrefix(bundle.path + "/"),
                   Bundle(url: bundle)?.bundleIdentifier != nil,
                   let target = RemovalTarget(bundle), target.identity.isDirectory {
                    return target
                }
            }
        }
        return nil
    }

    private static func displayName(_ target: RemovalTarget) -> String {
        FileManager.default.displayName(atPath: target.url.path)
    }

    private static func embeddedItems(in apps: [AppRecord], enabled: [String: Bool]?,
                                      runtime: inout StartupRuntimeProbe) -> [StartupRecord] {
        let groups: [(String, String, StartupKind)] = [
            ("LoginItems", "app", .appLogin),
            ("LaunchAgents", "plist", .launchAgent),
            ("LaunchDaemons", "plist", .launchDaemon),
        ]
        let assistant = BackgroundAssistantService.bundleURL
        let installationsByID = Dictionary(grouping: apps.filter { !$0.isSystem }, by: \.bundleID)
            .mapValues { $0.flatMap(\.installations) }
        var items: [StartupRecord] = []
        if let assistant, let item = embeddedLoginItem(assistant, owner: "应用整理",
                                                       authorization: BackgroundAssistantService.status,
                                                       enabled: enabled, runtime: &runtime) {
            items.append(item)
        }
        for app in apps where !app.isSystem {
            for installation in app.installations {
                let host = RemovalTarget(installation.path).flatMap { $0.identity == installation.identity ? $0 : nil }
                guard let host else { continue }
                let hostName = displayName(host)
                for (folder, ext, kind) in groups {
                    let root = installation.path.appendingPathComponent("Contents/Library/\(folder)")
                    guard FileIdentity(root)?.isDirectory == true else { continue }
                    let urls = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                                options: [.skipsHiddenFiles])) ?? []).filter { url in
                        url.pathExtension.lowercased() == ext && FileIdentity(url)?.isDirectory == (kind == .appLogin)
                    }
                    for url in urls {
                        if kind == .appLogin {
                            if let assistant, Launchd.samePath(assistant, url) { continue }
                            let name = urls.count == 1 ? hostName : FileManager.default.displayName(atPath: url.path)
                            if let item = embeddedLoginItem(url, owner: hostName, name: name, ownerTarget: host,
                                                           hostCopies: installationsByID[app.bundleID] ?? [], authorization: nil,
                                                           enabled: enabled, runtime: &runtime) {
                                items.append(item)
                            }
                            continue
                        }
                        guard let data = try? Data(contentsOf: url),
                              let job = try? PropertyListDecoder().decode(LaunchJob.self, from: data),
                              LaunchJob.validLabel(job.label) else { continue }
                        let executable = job.executable(in: installation.path)
                        let status = runtime.jobStatus(job, kind: kind, path: url,
                                                       executable: executable.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil })
                        items.append(StartupRecord(name: hostName, identifier: job.label, path: url, kind: kind,
                            enabled: status.labelConflict == nil ? status.loaded : nil, running: status.running,
                            program: executable, owner: hostName, action: nil, loaded: status.loaded,
                            labelConflict: status.labelConflict, ownerTarget: host))
                    }
                }
            }
        }
        return items
    }

    private static func embeddedLoginItem(_ url: URL, owner: String, name: String? = nil,
                                          ownerTarget: RemovalTarget? = nil, hostCopies: [AppBundleCopy] = [],
                                          authorization: SMAppService.Status?, enabled: [String: Bool]?,
                                          runtime: inout StartupRuntimeProbe) -> StartupRecord? {
        guard FileIdentity(url)?.isDirectory == true, let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, LaunchJob.validLabel(id) else { return nil }
        let executable = bundle.executableURL
        let status = runtime.status(Launchd.guiDomain, id, path: url, executable: executable,
                                    owner: ownerTarget, hostCopies: hostCopies)
        let isEnabled = authorization.map { $0 == .enabled } ?? enabled?[id] ?? status.loaded
        return StartupRecord(name: name ?? FileManager.default.displayName(atPath: url.path), identifier: id, path: url,
            kind: .appLogin, enabled: isEnabled,
            running: status.running, program: executable?.path, owner: owner, action: nil,
            loaded: status.loaded, backgroundAuthorization: authorization, ownerTarget: ownerTarget)
    }
}

private struct StartupRuntimeProbe {
    private enum Lookup {
        case service(Launchd.Service)
        case absent
        case unavailable
    }

    private var results: [String: Lookup] = [:]

    mutating func jobStatus(_ job: LaunchJob, kind: StartupKind, path: URL, executable: URL? = nil)
        -> (domain: String, loaded: Bool?, running: Bool?, labelConflict: StartupLabelConflict?) {
        let preferred = kind == .launchDaemon ? "system" : job.preferredAgentDomain
        let primary = status(preferred, job.label, path: path, executable: executable)
        if kind == .launchAgent, primary.loaded != true, primary.labelConflict == nil {
            let alternate = preferred == Launchd.userDomain ? Launchd.guiDomain : Launchd.userDomain
            let secondary = status(alternate, job.label, path: path, executable: executable)
            if secondary.loaded == true || secondary.labelConflict != nil {
                return (alternate, secondary.loaded, secondary.running, secondary.labelConflict)
            }
        }
        return (preferred, primary.loaded, primary.running, primary.labelConflict)
    }

    mutating func status(_ domain: String, _ label: String, path: URL, executable: URL? = nil,
                         owner: RemovalTarget? = nil, hostCopies: [AppBundleCopy] = [])
        -> (loaded: Bool?, running: Bool?, labelConflict: StartupLabelConflict?) {
        let key = "\(domain)/\(label)"
        if results[key] == nil {
            do { results[key] = try Launchd.service(domain, label).map(Lookup.service) ?? .absent }
            catch { results[key] = .unavailable }
        }
        switch results[key] {
        case .service(let service):
            // Submitted login items may only expose their executable through the live PID.
            if service.matchesPath(path) { return (true, service.running, nil) }
            if let other = service.otherPlist(than: path) { return (false, nil, .differentPlist(other)) }
            let matchesExecutable = executable.map { service.matchesRunningExecutable($0) } ?? false
            if matchesExecutable { return (true, service.running, nil) }
            if service.running == false, service.programIdentifier == label,
               let owner, let bundle = Bundle(url: owner.url), let parent = service.parentIdentifier,
               bundle.bundleIdentifier == parent {
                let copies = hostCopies.filter {
                    guard let version = service.parentVersion else { return true }
                    return Bundle(url: $0.path)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String == version
                }
                if copies.count == 1 && copies[0].identity == owner.identity { return (true, false, nil) }
            }
            return (nil, nil, path.pathExtension.lowercased() == "plist" ? .unverifiedSource : nil)
        case .absent: return (false, false, nil)
        case .unavailable, nil: return (nil, nil, nil)
        }
    }
}

private enum BackgroundStartup {
    static func records() async throws -> [StartupRecord] {
        try Task.checkCancellation()
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("organizer-startup-" + UUID().uuidString)
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: scratch) }
        let path = scratch.appendingPathComponent("background-items.txt")
        guard fileManager.createFile(atPath: path.path, contents: nil) else {
            throw StartupError("无法读取 macOS 后台项目。")
        }
        let output = try FileHandle(forWritingTo: path)
        defer { try? output.close() }
        let process = Process()
        let done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sfltool")
        process.arguments = ["dumpbtm"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { _ in done.signal() }
        return try await withTaskCancellationHandler {
            try run(process, completion: done, output: path)
        } onCancel: {
            stop(process)
        }
    }

    private static func stop(_ process: Process) {
        if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
    }

    private static func run(_ process: Process, completion: DispatchSemaphore, output: URL) throws -> [StartupRecord] {
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning {
                stop(process)
                process.waitUntilExit()
            }
        }
        try Task.checkCancellation()
        if completion.wait(timeout: .now() + .seconds(6)) == .timedOut {
            try Task.checkCancellation()
            throw StartupError("macOS 后台项目清单暂不可用。")
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw StartupError("无法读取 macOS 后台项目。") }
        let input = try FileHandle(forReadingFrom: output)
        defer { try? input.close() }
        let data = try input.read(upToCount: 8 * 1024 * 1024) ?? Data()
        return parse(String(decoding: data, as: UTF8.self), uid: getuid())
    }

    private struct Record {
        let uid: Int?
        var values: [String: String] = [:]

        var identifier: String { values["Identifier", default: ""] }
        var parent: String { values["Parent Identifier", default: ""] }

        func file(relativeTo base: URL? = nil) -> URL? {
            guard let url = values["URL"], !url.isEmpty else { return nil }
            if url.hasPrefix("/") { return URL(fileURLWithPath: url) }
            if url.hasPrefix("file://") { return URL(string: url) }
            if let base, !url.contains("://") {
                return URL(string: url, relativeTo: base.appendingPathComponent("", isDirectory: true))?.absoluteURL
            }
            return nil
        }
    }

    private static func parse(_ text: String, uid: uid_t) -> [StartupRecord] {
        var owner: Int?
        var current = Record(uid: nil)
        var records: [Record] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Records for UID ") {
                records.append(current)
                let value = line.dropFirst("Records for UID ".count)
                owner = value.split(separator: " ").first.flatMap { Int($0) }
                current = Record(uid: owner)
            } else if line.hasPrefix("#"), line.hasSuffix(":") {
                records.append(current)
                current = Record(uid: owner)
            } else if let separator = line.firstIndex(of: ":") {
                current.values[String(line[..<separator])] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            }
        }
        records.append(current)
        let visible = records.filter {
            guard let owner = $0.uid else { return false }
            return owner == -2 || owner == 0 || owner == Int(uid)
        }
        var parents: [String: URL] = [:]
        for record in visible {
            if !record.identifier.isEmpty, let path = record.file() { parents[record.identifier] = path }
        }
        return visible.compactMap { record in
            let kind: StartupKind
            switch record.values["Type"]?.components(separatedBy: " (").first {
            case "legacy daemon", "daemon", "modern daemon": kind = .launchDaemon
            case "legacy agent", "agent", "modern agent": kind = .launchAgent
            case "login item", "legacy login item": kind = .appLogin
            default: return nil
            }
            guard !record.identifier.isEmpty else { return nil }
            let parent = parents[record.parent]
            let url = record.file(relativeTo: parent)
            if let url, !FileManager.default.fileExists(atPath: url.path) { return nil }
            let disposition = record.values["Disposition", default: ""].components(separatedBy: "]")[0]
            let flags = disposition.trimmingCharacters(in: CharacterSet(charactersIn: "["))
                .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let enabled: Bool?
            if flags.contains("disabled") || flags.contains("disallowed") { enabled = false }
            else if flags.contains("enabled") && flags.contains("allowed") { enabled = true }
            else { enabled = nil }
            return StartupRecord(name: record.values["Name"] ?? record.identifier,
                identifier: record.identifier, path: url, kind: kind, enabled: enabled,
                running: nil, program: record.values["Executable Path"],
                owner: parent?.deletingPathExtension().lastPathComponent, action: nil)
        }
    }
}
