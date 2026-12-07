import AppKit
import Darwin
import Foundation

extension AISpaceQuit {
    /// The programs whose processes make the given tools and caches count as running.
    static func programs(for owners: Set<String>) async -> [AISpaceProgram] {
        guard let result = try? await ProcessCommand.run(URL(fileURLWithPath: "/bin/ps"), arguments: ["-axww", "-o", "pid=,command="],
                                                         timeout: 10), result.status == 0 else { return [] }
        return programs(for: owners, in: String(decoding: result.data, as: UTF8.self), own: getpid(),
                        ownBundle: Bundle.main.bundlePath)
    }

    /// An app Clero asked to quit: its bundle and the processes it ran as, so a relaunch can tell the old
    /// instance winding down from one the user opened again.
    struct QuitApp: Sendable {
        let url: URL
        let pids: Set<Int32>
    }

    @MainActor static func runningApps(_ appURL: URL) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.standardizedFileURL.path == appURL.standardizedFileURL.path
        }
    }

    /// The apps among `programs` that run right now, as they should come back after the clean-up.
    @MainActor static func quitApps(in programs: [AISpaceProgram]) -> [QuitApp] {
        programs.compactMap { program in
            guard let url = program.appURL else { return nil }
            let pids = Set(runningApps(url).map(\.processIdentifier))
            return pids.isEmpty ? nil : QuitApp(url: url, pids: pids)
        }
    }

    /// Asks each program to quit the way macOS would (an app may still ask to save), signals command-line
    /// processes, then waits up to `timeout` for the owners to stop and the apps to finish quitting. Returns the
    /// owners still running.
    @MainActor static func quit(_ programs: [AISpaceProgram], owners: Set<String>,
                                timeout: TimeInterval = 10) async -> Set<String> {
        var asked: [NSRunningApplication] = []
        // The list was taken before the user answered; a process id may since belong to something else.
        // Only ids that still run the same program are signalled.
        let current = programs.contains { $0.appURL.map(runningApps)?.isEmpty ?? true }
            ? await self.programs(for: owners) : []
        for program in programs {
            let apps = program.appURL.map(runningApps) ?? []
            if apps.isEmpty {
                let still = Set(current.first { $0.id == program.id }?.pids ?? [])
                for pid in program.pids where still.contains(pid) { kill(pid, SIGTERM) }
            } else {
                apps.forEach { $0.terminate() }
                asked += apps
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        var running = owners
        repeat {
            try? await Task.sleep(nanoseconds: 500_000_000)
            running = await AISpaceStore.runningOwners().intersection(owners)
        } while (!running.isEmpty || asked.contains { !$0.isTerminated }) && Date() < deadline
        return running
    }

    /// Opens the apps again in the background, so Clero stays in front. Each one waits for its old instance to
    /// finish quitting; an app the user already opened again, or one that never quit, is left alone.
    @MainActor static func relaunch(_ apps: [QuitApp], timeout: TimeInterval = 15) async {
        for app in apps {
            let deadline = Date().addingTimeInterval(timeout)
            while runningApps(app.url).contains(where: { app.pids.contains($0.processIdentifier) }) && Date() < deadline {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            let current = runningApps(app.url)
            guard current.isEmpty else { continue }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            do { _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: configuration) }
            catch { NSLog("Clero could not reopen %@: %@", app.url.path, error.localizedDescription) }
        }
    }
}
