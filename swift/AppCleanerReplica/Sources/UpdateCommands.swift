import Darwin
import Foundation

struct UpdateCommandResult {
    let status: Int32
    let data: Data
    let error: String
}

enum UpdateCommand {
    static func run(_ executable: URL, arguments: [String], environment: [String: String] = [:],
                    timeout: TimeInterval? = nil,
                    validateBeforeLaunching: (@Sendable () throws -> Void)? = nil) async throws -> UpdateCommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try execute(executable, arguments: arguments, environment: environment, timeout: timeout,
                                validateBeforeLaunching: validateBeforeLaunching)
                })
            }
        }
    }

    private static func execute(_ executable: URL, arguments: [String], environment: [String: String],
                                timeout: TimeInterval?, validateBeforeLaunching: (() throws -> Void)?) throws -> UpdateCommandResult {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("app-organizer-update-\(UUID().uuidString)")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let outputFile = scratch.appendingPathComponent("output")
        let errorFile = scratch.appendingPathComponent("error")
        try Data().write(to: outputFile)
        try Data().write(to: errorFile)
        let output = try FileHandle(forWritingTo: outputFile)
        let errors = try FileHandle(forWritingTo: errorFile)
        defer {
            try? output.close()
            try? errors.close()
        }

        let command = Process()
        command.executableURL = executable
        command.arguments = arguments
        command.environment = ProcessInfo.processInfo.environment.merging(environment) { _, override in override }
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = output
        command.standardError = errors
        let completed = DispatchSemaphore(value: 0)
        command.terminationHandler = { _ in completed.signal() }
        try validateBeforeLaunching?()
        try command.run()
        if let timeout, completed.wait(timeout: .now() + timeout) == .timedOut {
            if command.isRunning { command.terminate() }
            if completed.wait(timeout: .now() + 2) == .timedOut, command.isRunning {
                kill(command.processIdentifier, SIGKILL)
            }
            command.waitUntilExit()
            throw UpdateFailure("更新检查超时。")
        }
        command.waitUntilExit()
        let size = try outputFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 4 * 1_024 * 1_024 || timeout == nil else {
            throw UpdateFailure("更新检查结果超出 4 MB。")
        }
        let stderr = try FileHandle(forReadingFrom: errorFile)
        defer { try? stderr.close() }
        let length = try errorFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if length > 6_144 { try stderr.seek(toOffset: UInt64(length - 6_144)) }
        let tail = try stderr.read(upToCount: 6_144) ?? Data()
        let error = String(decoding: tail, as: UTF8.self)
            .split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
        let data = size <= 4 * 1_024 * 1_024 ? try Data(contentsOf: outputFile) : Data()
        return UpdateCommandResult(status: command.terminationStatus, data: data, error: error)
    }
}

enum UpdateRequest {
    static func https(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false &&
            url.user == nil && url.password == nil
    }

    static func read(_ url: URL, headersOnly: Bool = false) async throws -> Data {
        guard https(url) else { throw UpdateFailure("更新来源需要可用的 HTTPS 地址。") }
        var arguments = [
            "--disable", "--globoff", "--silent", "--show-error", "--fail",
            "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "5",
            "--max-time", "12", "--max-filesize", "4194304", "--user-agent", "Application Update Inventory",
        ]
        arguments += headersOnly ? ["--head"] : ["--location", "--max-redirs", "4"]
        arguments += ["--url", url.absoluteString]
        let result = try await UpdateCommand.run(URL(fileURLWithPath: "/usr/bin/curl"), arguments: arguments, timeout: 15)
        guard result.status == 0 else {
            switch result.status {
            case 22: throw UpdateFailure("更新服务器返回了 HTTP 错误。")
            case 28: throw UpdateFailure("连接更新服务器超时。")
            case 63: throw UpdateFailure("更新订阅超出 4 MB。")
            default: throw UpdateFailure("无法连接更新来源。")
            }
        }
        return result.data
    }
}

struct UpdateCask: Hashable, Sendable {
    let token: String
    let name: String
    let appNames: [String]
    let installed: String
    let version: String
    let pinned: Bool
    let brew: URL
    var fullToken: String? = nil
    var applicationArtifactCount = 0
    var applicationTargets: [AppInstallation]? = nil

    var confirmedToken: String? {
        fullToken ?? (token.contains("/") ? token : nil)
    }

    var unavailableReason: String? {
        if pinned { return "此 Cask 已固定版本。" }
        if confirmedToken == nil { return "无法确认此 Cask 的安装来源，请重新检查。" }
        if applicationArtifactCount > 0 && applicationTargets?.count != applicationArtifactCount {
            return "无法确认 Homebrew 管理的应用或其安装位置，请重新检查。"
        }
        return nil
    }
}

struct UpdateBrewReport {
    var casks: [UpdateCask] = []
    var issue: String?
}

enum UpdateHomebrew {
    private struct Outdated: Decodable {
        struct Entry: Decodable {
            let name: String
            let installed_versions: [String]
            let current_version: String
            let pinned: Bool?
        }
        let casks: [Entry]
    }

    private struct Inventory: Decodable {
        struct Entry: Decodable {
            let token: String
            let fullToken: String?
            let tap: String?
            let name: [String]
            let appNames: [String]
            let appArtifactCount: Int
            let installed: String?

            enum CodingKeys: String, CodingKey {
                case token, tap, name, artifacts, installed
                case fullToken = "full_token"
            }
            private enum ArtifactKey: String, CodingKey { case app }

            init(from decoder: Decoder) throws {
                let record = try decoder.container(keyedBy: CodingKeys.self)
                token = try record.decode(String.self, forKey: .token)
                fullToken = try record.decodeIfPresent(String.self, forKey: .fullToken)
                tap = try record.decodeIfPresent(String.self, forKey: .tap)
                name = try record.decodeIfPresent([String].self, forKey: .name) ?? []
                installed = try record.decodeIfPresent(String.self, forKey: .installed)
                var values = try record.nestedUnkeyedContainer(forKey: .artifacts)
                var apps: [String] = []
                var appCount = 0
                while !values.isAtEnd {
                    let artifact = try values.superDecoder()
                    guard let entry = try? artifact.container(keyedBy: ArtifactKey.self), entry.contains(.app) else { continue }
                    appCount += 1
                    if var arguments = try? entry.nestedUnkeyedContainer(forKey: .app),
                       let name = try? arguments.decode(String.self) { apps.append(name) }
                }
                appNames = apps
                appArtifactCount = appCount
            }

            var qualifiedToken: String {
                if let fullToken, fullToken.contains("/") { return fullToken }
                if let tap, !tap.isEmpty { return "\(tap)/\(token)" }
                return token
            }

            func matches(_ requestedToken: String) -> Bool {
                requestedToken.contains("/") ? qualifiedToken == requestedToken : token == requestedToken
            }
        }
        let casks: [Entry]
    }

    private static let environment = [
        "HOMEBREW_NO_AUTO_UPDATE": "1",
        "HOMEBREW_NO_ANALYTICS": "1",
        "HOMEBREW_NO_COLOR": "1",
        "HOMEBREW_NO_INSTALL_CLEANUP": "1",
    ]

    static func installedExecutable() -> URL? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }.map { URL(fileURLWithPath: $0) }
    }

    static func check(brew: URL? = installedExecutable()) async -> UpdateBrewReport {
        guard let brew else { return .init(issue: "这台 Mac 未安装 Homebrew。") }
        do {
            let results = try await outdated(brew: brew)
            guard !results.isEmpty else { return .init() }
            let info = try? await inventory(brew: brew)
            var casks: [UpdateCask] = []
            for entry in results {
                let matches = info?.filter { $0.matches(entry.name) }
                let details = matches?.count == 1 ? matches?.first : nil
                let count = details?.appArtifactCount ?? 0
                let targets: [AppInstallation]?
                if let details, count > 0 {
                    targets = try? await installedApplications(brew: brew, token: details.token, count: count)
                } else {
                    targets = nil
                }
                casks.append(UpdateCask(token: entry.name, name: details?.name.first ?? entry.name, appNames: details?.appNames ?? [],
                                        installed: entry.installed_versions.joined(separator: "、"), version: entry.current_version,
                                        pinned: entry.pinned == true, brew: brew, fullToken: details?.qualifiedToken,
                                        applicationArtifactCount: count, applicationTargets: targets))
            }
            return .init(casks: casks)
        } catch {
            return .init(issue: error.localizedDescription)
        }
    }

    static func upgrade(_ cask: UpdateCask, validate: (@MainActor () throws -> Void)? = nil) async throws {
        guard validToken(cask.token), !cask.pinned else {
            throw UpdateFailure("此 Cask 已固定版本或标识符无效。")
        }
        guard let expectedToken = cask.confirmedToken, validToken(expectedToken) else {
            throw UpdateFailure("无法确认此 Cask 的安装来源，请重新检查。")
        }
        let latest = try await outdated(brew: cask.brew).first { $0.name == cask.token }
        guard let latest else { throw UpdateFailure("此 Cask 已无可用更新，请重新检查。") }
        guard latest.pinned != true, latest.current_version == cask.version,
              latest.installed_versions.joined(separator: "、") == cask.installed else {
            throw UpdateFailure("Homebrew 的安装版本、可用版本或固定状态已变更，请重新检查。")
        }
        let before = try? await inventory(brew: cask.brew).filter { $0.matches(cask.token) }
        guard before?.count == 1, let installedCask = before?.first,
              let installed = installedCask.installed, latest.installed_versions.contains(installed),
              installedCask.qualifiedToken == expectedToken else {
            throw UpdateFailure("Homebrew 无法确认待更新的已安装 Cask，请重新检查。")
        }
        guard installedCask.appArtifactCount == cask.applicationArtifactCount else {
            throw UpdateFailure("Homebrew 的应用位置已变更，请重新检查。")
        }
        if installedCask.appArtifactCount > 0 {
            let current = try await installedApplications(brew: cask.brew, token: installedCask.token,
                                                          count: installedCask.appArtifactCount)
            guard current.map(\.target) == cask.applicationTargets?.map(\.target) else {
                throw UpdateFailure("Homebrew 的应用位置已变更，请重新检查。")
            }
            guard current == cask.applicationTargets, current.allSatisfy(\.isCurrent) else {
                throw UpdateFailure("Homebrew 管理的应用标识或版本已变更，请重新检查更新。")
            }
        }
        try await validate?()
        let target = installedCask.qualifiedToken
        let command = try await UpdateCommand.run(
            cask.brew, arguments: ["upgrade", "--cask", "--greedy-auto-updates", "--", target],
            environment: environment
        ) {
            guard (cask.applicationTargets ?? []).allSatisfy(\.isCurrent) else {
                throw UpdateFailure("Homebrew 管理的应用标识或版本已变更，请重新检查更新。")
            }
        }
        guard command.status == 0 else {
            throw UpdateFailure(command.error.isEmpty ? "Homebrew 未能完成升级。" : command.error)
        }
        let matches = try? await inventory(brew: cask.brew).filter { $0.qualifiedToken == target }
        guard matches?.count == 1, matches?.first?.installed == cask.version else {
            throw UpdateFailure("Homebrew 已处理升级请求，安装版本仍待确认。")
        }
    }

    private static func installedApplications(brew: URL, token: String, count: Int) async throws -> [AppInstallation] {
        let failure = UpdateFailure("无法确认 Homebrew 管理的应用位置，请重新检查。")
        guard validToken(token), !token.contains("/") else { throw failure }
        let command = try await UpdateCommand.run(brew, arguments: ["list", "--cask", "--", token],
                                                  environment: environment, timeout: 10)
        guard command.status == 0 else { throw failure }
        let output = String(decoding: command.data, as: UTF8.self)
        var inApplications = false
        var targets: [AppInstallation] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("==>") {
                let section = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                inApplications = section == "App" || section == "Apps"
            } else if inApplications, line.hasPrefix("/") || line.hasPrefix("~/") {
                // brew list prints the installed path, followed by a size in parentheses.
                let location = line.range(of: ".app (", options: [.caseInsensitive, .backwards])
                    .map { String(line[..<line.index($0.lowerBound, offsetBy: 4)]) } ?? line
                let pathname = (location as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: pathname, isDirectory: true).standardizedFileURL
                guard url.pathExtension.lowercased() == "app", let target = AppInstallation(at: url) else { throw failure }
                targets.append(target)
            }
        }
        guard targets.count == count, Set(targets.map(\.url)).count == count else { throw failure }
        return targets.sorted { $0.url.path < $1.url.path }
    }

    private static func outdated(brew: URL) async throws -> [Outdated.Entry] {
        let command = try await UpdateCommand.run(
            brew, arguments: ["outdated", "--cask", "--greedy-auto-updates", "--json=v2"],
            environment: environment, timeout: 30
        )
        guard command.status == 0 else { throw UpdateFailure("Homebrew 未能读取可更新的 Cask。") }
        guard let report = try? JSONDecoder().decode(Outdated.self, from: command.data) else {
            throw UpdateFailure("Homebrew 返回了无法读取的 Cask 列表。")
        }
        return report.casks.filter { validToken($0.name) && !$0.installed_versions.isEmpty && !$0.current_version.isEmpty }
    }

    private static func inventory(brew: URL) async throws -> [Inventory.Entry] {
        let command = try await UpdateCommand.run(
            brew, arguments: ["info", "--cask", "--installed", "--json=v2"], environment: environment, timeout: 25
        )
        guard command.status == 0 else { throw UpdateFailure("Homebrew 未能读取已安装的 Cask。") }
        return try JSONDecoder().decode(Inventory.self, from: command.data).casks
    }

    private static func validToken(_ token: String) -> Bool {
        let components = token.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 1 || components.count == 3, token.utf8.count <= 256 else { return false }
        return components.allSatisfy { part in
            guard let first = part.utf8.first, first != 45, first != 46 else { return false }
            return part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [43, 45, 46, 64, 95].contains($0) }
        }
    }
}
