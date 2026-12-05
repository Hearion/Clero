import Darwin
import Foundation

@MainActor
final class MaintenanceAgentClient {
    struct Output {
        let status: Int32
        let detail: String
    }

    private let connection: NSXPCConnection

    private init(requirement: String) {
        connection = NSXPCConnection(machServiceName: MaintenanceAgentService.name, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: MaintenanceAgentProtocol.self)
        connection.setCodeSigningRequirement(requirement)
        connection.resume()
    }

    deinit { connection.invalidate() }

    static func connect(userID: uid_t, authorizing: () -> Void) async throws -> MaintenanceAgentClient {
        let installation = try MaintenanceAgentInstallation(userID: userID)
        let existing = MaintenanceAgentClient(requirement: installation.agentRequirement)
        let version = try? await existing.ping()
        // A Team ID requirement keeps matching across releases, so an answering helper is not proof that it is
        // the one this build ships.
        if version == MaintenanceAgentService.version, installation.installedHelperMatchesBuild { return existing }
        if version == nil, installation.hasCurrentConfiguration {
            throw CommandFailure("Clero 维护代理当前无法连接。请在“系统设置 → 通用 → 登录项与扩展”中检查后台项目状态。")
        }

        authorizing()
        try await installation.install()
        let activated = MaintenanceAgentClient(requirement: installation.agentRequirement)
        guard try await activated.ping() == MaintenanceAgentService.version else {
            throw CommandFailure("Clero 维护代理的版本不兼容。")
        }
        return activated
    }

    func perform(_ operation: MaintenanceAgentService.Operation) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) })
                as? MaintenanceAgentProtocol else {
                continuation.resume(throwing: CommandFailure("无法连接 Clero 维护代理。"))
                return
            }
            proxy.perform(operation.rawValue) { status, detail in
                continuation.resume(returning: Output(status: status, detail: detail))
            }
        }
    }

    func takeOwnership(of path: String, device: UInt64, inode: UInt64, contents: Bool) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) })
                as? MaintenanceAgentProtocol else {
                continuation.resume(throwing: CommandFailure("无法连接 Clero 维护代理。"))
                return
            }
            proxy.takeOwnership(path, device: device, inode: inode, contents: contents) { status, detail in
                continuation.resume(returning: Output(status: status, detail: detail))
            }
        }
    }

    private func ping() async throws -> Int32 {
        let expiration = DispatchWorkItem { [connection] in connection.invalidate() }
        // launchd starts the helper on demand, which can take several seconds on a busy Mac.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: expiration)
        defer { expiration.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) })
                as? MaintenanceAgentProtocol else {
                continuation.resume(throwing: CommandFailure("无法检查 Clero 维护代理。"))
                return
            }
            proxy.ping { continuation.resume(returning: $0) }
        }
    }
}
