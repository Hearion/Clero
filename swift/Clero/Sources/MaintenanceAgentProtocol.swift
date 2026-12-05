import Foundation

enum MaintenanceAgentService {
    static let name = "local.clero.maintenance"
    static let version: Int32 = 3

    enum Operation: String {
        case dns, spotlight, permissions
    }
}

@objc(CleroMaintenanceAgentProtocol)
protocol MaintenanceAgentProtocol {
    func ping(reply: @escaping (Int32) -> Void)
    func perform(_ operation: String, reply: @escaping (Int32, String) -> Void)
    /// Hands an app bundle that another account owns to the connecting user, so it can be moved to the Trash.
    /// `device` and `inode` name the bundle the user reviewed; `contents` also covers the folders inside it,
    /// which deleting in place needs.
    func takeOwnership(_ path: String, device: UInt64, inode: UInt64, contents: Bool,
                       reply: @escaping (Int32, String) -> Void)
}
