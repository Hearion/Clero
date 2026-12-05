import Darwin
import Foundation
import Security

private actor MaintenanceRunner {
    private let userID: uid_t
    private var running = false

    init(userID: uid_t) { self.userID = userID }

    func run(_ operation: MaintenanceAgentService.Operation) async -> (Int32, String) {
        guard !running else { return (-1, "已有维护任务正在执行。") }
        running = true
        defer { running = false }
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
                result = try await command("/usr/sbin/diskutil", ["resetUserPermissions", "/", String(userID)], timeout: 600)
            }
            return (result.status, detail(result))
        } catch {
            return (-1, error.localizedDescription)
        }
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
withExtendedLifetime(agent) { dispatchMain() }
