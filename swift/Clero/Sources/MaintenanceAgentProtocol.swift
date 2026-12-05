import Foundation

enum MaintenanceAgentService {
    static let name = "local.clero.maintenance"
    static let version: Int32 = 2

    enum Operation: String {
        case dns, spotlight, permissions
    }
}

@objc(CleroMaintenanceAgentProtocol)
protocol MaintenanceAgentProtocol {
    func ping(reply: @escaping (Int32) -> Void)
    func perform(_ operation: String, reply: @escaping (Int32, String) -> Void)
}
