import AppKit
import Darwin

struct RunningRemovalApplication: Identifiable {
    let process: NSRunningApplication
    let target: RemovalTarget
    private let launchedAt: Date?

    var id: pid_t { process.processIdentifier }
    var name: String { process.localizedName ?? target.url.deletingPathExtension().lastPathComponent }

    private init(process: NSRunningApplication, target: RemovalTarget) {
        self.process = process
        self.target = target
        self.launchedAt = process.launchDate
    }

    func matches(_ other: Self) -> Bool {
        !process.isTerminated && id == other.id && launchedAt == other.launchedAt
            && target.url == other.target.url && target.identity == other.target.identity
    }

    static func active(for targets: [RemovalTarget]) -> [Self] {
        guard !targets.isEmpty else { return [] }
        let byPath = Dictionary(uniqueKeysWithValues: targets.map { ($0.url.path, $0) })
        return NSWorkspace.shared.runningApplications.compactMap { process in
            guard !process.isTerminated, process.processIdentifier > 1,
                  process.processIdentifier != getpid() else { return nil }
            // A helper app embedded in the bundle (login item, framework helper) has its own bundle URL,
            // so fall back to the containment check instead of ignoring it.
            if let bundle = process.bundleURL?.resolvingSymlinksInPath().path {
                if let target = byPath[bundle] ?? targets.first(where: { bundle.hasPrefix($0.url.path + "/Contents/") }) {
                    return Self(process: process, target: target)
                }
                return nil
            }
            guard let path = process.executableURL?.resolvingSymlinksInPath().path,
                  let target = targets.first(where: { path.hasPrefix($0.url.path + "/Contents/") }) else { return nil }
            return Self(process: process, target: target)
        }
    }
}
