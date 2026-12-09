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

extension RunningRemovalApplication {
    /// Unloads the launchd jobs that own these processes. A login item or launch agent with KeepAlive is
    /// restarted by launchd the moment it is killed, so force quitting alone never gets it to stay down.
    /// Apps opened from the Dock or Finder are jobs too (`application.*`); those are left to force quit.
    /// Blocks on `launchctl`, so call it off the main thread.
    nonisolated static func unloadLaunchdJobs(owning pids: Set<pid_t>) {
        guard !pids.isEmpty, let list = launchctl(["list"]) else { return }
        let labels = list.text.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let pid = pid_t(fields[0]), pids.contains(pid) else { return nil }
            let label = String(fields[2])
            return label.hasPrefix("application.") ? nil : label
        }
        let domain = "gui/\(getuid())"
        for label in Set(labels) {
            if launchctl(["bootout", "\(domain)/\(label)"])?.status != 0 {
                _ = launchctl(["remove", label])
            }
        }
    }

    private nonisolated static func launchctl(_ arguments: [String]) -> (status: Int32, text: String)? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
