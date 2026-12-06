import Foundation

/// A program that has to quit before some selected rows can be cleaned: an app (all of its processes) or the
/// command-line processes of one tool.
struct AISpaceProgram: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let appURL: URL?
    let pids: [Int32]
    let owners: Set<String>

    var summary: String {
        appURL != nil ? name : "\(name) 命令行（\(pids.count) 个进程）"
    }
}

enum AISpaceQuit {
    /// Groups the processes in `ps -o pid=,command=` output by the outermost app bundle they run from; the rest
    /// by tool. Clero's own processes are never listed.
    static func programs(for owners: Set<String>, in output: String, own: Int32, ownBundle: String) -> [AISpaceProgram] {
        let fragments = AIProcessMatcher.allOwners.filter { owners.contains($0.id) }
        var grouped: [String: (name: String, app: URL?, pids: [Int32], owners: Set<String>)] = [:]
        var order: [String] = []
        for line in output.split(separator: "\n") {
            let trimmed = line.drop { $0 == " " }
            guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]), pid != own else { continue }
            let command = String(trimmed[trimmed.index(after: space)...])
            guard !command.hasPrefix(ownBundle + "/") else { continue }
            let matching = Set(fragments.filter { owner in owner.fragments.contains { (command + "\n").contains($0) } }.map(\.id))
            guard let owner = matching.sorted().first else { continue }
            let key: String
            let name: String
            var app: URL?
            // An app the user launched lives in an Applications folder; an .app bundle elsewhere (Claude Code's
            // runtime under Application Support) is a command-line tool packaged as a bundle.
            if let range = command.range(of: ".app/"), command.contains("/Applications/"),
               !String(command[..<range.lowerBound]).contains("/Library/") {
                let bundle = String(command[..<range.lowerBound]) + ".app"
                key = bundle
                app = URL(fileURLWithPath: bundle)
                name = (bundle as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            } else {
                key = "cli:" + owner
                name = AIProcessMatcher.displayName(for: owner)
            }
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = (name, app, [], [])
            }
            grouped[key]?.pids.append(pid)
            grouped[key]?.owners.formUnion(matching)
        }
        return order.compactMap { key in
            grouped[key].map { AISpaceProgram(id: key, name: $0.name, appURL: $0.app, pids: $0.pids, owners: $0.owners) }
        }
    }
}
