import Foundation
import SwiftUI

/// One file or folder the AI & development page hands to the removal review.
struct AISpaceRemoval: Sendable {
    let unit: AISpaceUnit
    let entryID: String
    let entryName: String
    let leafTitle: String
    let forcesTrash: Bool
    /// The tool or cache the row belongs to, and whether it has to quit before the row is cleaned.
    let owner: String
    let needsQuit: Bool
}

/// Programs to quit before the selection can be cleaned, waiting for the user's answer.
struct AISpaceQuitRequest: Identifiable {
    let id = UUID()
    let programs: [AISpaceProgram]
    let removals: [AISpaceRemoval]
    let skipped: Int
}

@MainActor
final class AISpaceStore: ObservableObject {
    /// Every discovered source in page order. An entry with `isMeasured == false` is still being measured and
    /// shows either nothing yet or what the previous scan found.
    @Published private(set) var entries: [AISpaceEntry] = []
    @Published private(set) var scanning = false
    @Published private(set) var hasDiscovered = false
    @Published private(set) var selection = Set<String>()
    @Published var quitRequest: AISpaceQuitRequest?
    @Published private(set) var quittingNames: [String] = []
    /// What each source took after its last clean-up, so the page can say how much has grown back.
    /// Maintained in AISpaceGrowthDisplay.swift.
    @Published var growth = AISpaceGrowth(storageURL: AISpaceGrowth.standardURL)
    /// Development servers agents left running; filled and ended by the extension in AISpaceLeftoversView.
    @Published var leftovers = AgentLeftoverState()
    /// Opens the removal review with the checked units and an optional note; set by the app store.
    var openReview: (([AISpaceRemoval], String?) -> Void)?
    private var scanTask: Task<Void, Never>?
    /// What the last scan discovered, so a clean-up can measure again only the sources it touched.
    private var lastSources: [AISpaceScanner.Source] = []
    /// Apps Clero quit for the current clean-up, opened again once the removal is done or cancelled.
    private var appsToReopen: [AISpaceQuit.QuitApp] = []

    /// How many sources are measured at once. Measuring is disk-bound, so a few in parallel is the sweet spot.
    private static let parallelMeasurements = 4

    var report: AISpaceReport {
        AISpaceReport(tools: entries.filter { $0.kind == .tool }, models: entries.filter { $0.kind == .models },
                      caches: entries.filter { $0.kind == .cache }, leftovers: entries.filter { $0.kind == .worktrees })
    }

    var pendingCount: Int { entries.filter { !$0.isMeasured }.count }

    var selectedLeaves: [AISpaceLeaf] {
        let report = self.report
        return selection.compactMap(report.leaf(withID:))
    }

    var selectedSize: Int64 { selectedLeaves.reduce(0) { $0 + $1.removableSize } }

    /// Whether the selection can go to the review now. Rows of sources that are measured are final even while
    /// other sources are still being measured; only a checked row of a source being measured again waits.
    var selectionReady: Bool {
        let report = self.report
        return !selection.isEmpty && selection.allSatisfy { report.entry(containing: $0)?.isMeasured == true }
    }

    func scan() {
        scanTask?.cancel()
        scanning = true
        refreshLeftovers()
        let previous = Dictionary(entries.filter(\.isMeasured).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        scanTask = Task { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let running = await Self.runningOwners()
            let scanner = AISpaceScanner(home: home, now: Date(), running: running)
            let sources = await Task.detached(priority: .userInitiated) { scanner.discover() }.value
            guard !Task.isCancelled, let self else { return }
            self.lastSources = sources

            // List everything at once. A source the last scan measured keeps its numbers (marked as updating)
            // and its place, so a rescan does not make rows jump; a new one starts at the end of its section.
            var listed = sources.map { source -> AISpaceEntry in
                guard var known = previous[source.id] else { return source.placeholder }
                known.isMeasured = false
                return known
            }
            // Agent worktrees are found by asking git, so their source has no placeholder: it joins the list
            // when it is measured, and a rescan keeps the last one meanwhile.
            if var known = previous[AgentWorktreeScanner.entryID] {
                known.isMeasured = false
                listed.append(known)
            }
            self.entries = previous.isEmpty ? listed : Self.sortedBySize(listed)
            self.hasDiscovered = true

            let measuring = AISpaceScanner.measureCache.begin()
            defer { AISpaceScanner.measureCache.end(measuring) }
            await withTaskGroup(of: (String, AISpaceEntry?).self) { group in
                var next = 0
                func startNext() {
                    guard next < sources.count else { return }
                    let source = sources[next]
                    next += 1
                    group.addTask(priority: .userInitiated) { (source.id, scanner.measure(source)) }
                }
                group.addTask(priority: .userInitiated) {
                    (AgentWorktreeScanner.entryID, await AgentWorktreeScanner.entry(home: home, now: scanner.now))
                }
                for _ in 0..<Self.parallelMeasurements { startNext() }
                for await (id, entry) in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    self.apply(entry, for: id)
                    startNext()
                }
            }
            guard !Task.isCancelled else { return }
            withAnimation(Theme.motion(.easeInOut(duration: 0.3))) { self.entries = Self.sortedBySize(self.entries) }
            self.selection.formIntersection(self.entries.flatMap(\.selectableLeaves).map(\.id))
            self.scanning = false
        }
    }

    private func apply(_ entry: AISpaceEntry?, for id: String) {
        noteMeasurement(of: id, size: entry?.size ?? 0)
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            if let entry, entry.kind == .worktrees, entry.size > 0 { entries.append(entry) }
            return
        }
        if let entry, entry.size > 0 { entries[index] = entry }
        else { entries.remove(at: index) }
    }

    /// Largest first within each section; sections keep their order.
    private static func sortedBySize(_ entries: [AISpaceEntry]) -> [AISpaceEntry] {
        let kinds: [AISpaceEntry.Kind] = [.tool, .models, .cache, .worktrees]
        return kinds.flatMap { kind in
            entries.enumerated().filter { $0.element.kind == kind }
                .sorted { $0.element.size != $1.element.size ? $0.element.size > $1.element.size : $0.offset < $1.offset }
                .map(\.element)
        }
    }

    func isSelected(_ leaf: AISpaceLeaf) -> Bool { selection.contains(leaf.id) }

    func setSelected(_ selected: Bool, leaves: [AISpaceLeaf]) {
        let ids = leaves.filter(\.isSelectable).map(\.id)
        if selected { selection.formUnion(ids) } else { selection.subtract(ids) }
    }

    func check(for leaves: [AISpaceLeaf]) -> AppRemovalCheck {
        let selectable = leaves.filter(\.isSelectable)
        let chosen = selectable.filter { selection.contains($0.id) }.count
        return chosen == 0 ? .none : chosen == selectable.count ? .all : .some
    }

    var hasSafeLeaves: Bool { entries.contains { $0.selectableLeaves.contains { $0.safety == .safe } } }

    func selectSafe() {
        selection.formUnion(entries.flatMap(\.selectableLeaves).filter { $0.safety == .safe }.map(\.id))
    }

    func clearSelection() { selection.removeAll() }

    /// Checks the selection again and either opens the removal review or, when a selected row needs a running
    /// program to quit first, asks the user through `quitRequest`.
    func requestRemoval() async {
        let (removals, skipped) = await validatedRemovals()
        let owners = Set(removals.filter(\.needsQuit).map(\.owner))
        let programs = owners.isEmpty ? [] : await AISpaceQuit.programs(for: owners)
        if programs.isEmpty {
            openReview?(removals, Self.note(skipped: skipped, stillRunning: []))
        } else {
            quitRequest = AISpaceQuitRequest(programs: programs, removals: removals, skipped: skipped)
        }
    }

    /// The user's answer to `quitRequest`: quit the programs and clean everything, or clean only what does not
    /// need them to quit. Cancelling clears the request.
    func resolveQuit(_ quit: Bool) async {
        guard let request = quitRequest, quittingNames.isEmpty else { return }
        var stillRunning = Set<String>()
        if quit {
            // The sheet stays up and shows the wait, so the user sees what Clero is doing.
            quittingNames = request.programs.map(\.name)
            appsToReopen = AISpaceQuit.quitApps(in: request.programs)
            stillRunning = await AISpaceQuit.quit(request.programs, owners: Set(request.removals.filter(\.needsQuit).map(\.owner)))
            quittingNames = []
        }
        quitRequest = nil
        // Let the sheet finish closing before the removal review opens in its place.
        try? await Task.sleep(nanoseconds: 350_000_000)
        let kept = request.removals.filter { !$0.needsQuit || (quit && !stillRunning.contains($0.owner)) }
        let names = stillRunning.map(AIProcessMatcher.displayName(for:)).sorted()
        openReview?(kept, Self.note(skipped: request.skipped + (quit ? 0 : request.removals.count - kept.count),
                                    stillRunning: names))
        if quit { scan() }
    }

    private static func note(skipped: Int, stillRunning: [String]) -> String? {
        if !stillRunning.isEmpty {
            return "\(stillRunning.joined(separator: "、")) 没有退出，相关项目没有列入。"
        }
        return skipped > 0 ? "有 \(skipped) 个项目没有列入：它们在最近 24 小时内有改动，或需要退出的程序仍在运行。" : nil
    }

    /// The selection as removal units, checked again right now: rows of a tool that started since the scan are
    /// marked as needing it to quit, and a session written in the last 24 hours stays.
    func validatedRemovals() async -> (removals: [AISpaceRemoval], skipped: Int) {
        let report = self.report
        let running = await Self.runningOwners()
        let picked = selection.compactMap { id -> (AISpaceLeaf, AISpaceEntry)? in
            guard let leaf = report.leaf(withID: id), let entry = report.entry(containing: id) else { return nil }
            return (leaf, entry)
        }
        return await Task.detached(priority: .userInitiated) {
            let cutoff = Date().addingTimeInterval(-AISpaceScanner.recentWindow)
            var removals: [AISpaceRemoval] = []
            var skipped = 0
            for (leaf, entry) in picked.sorted(by: { $0.0.id < $1.0.id }) {
                let needsQuit = running.contains(leaf.owner) && !leaf.runSafe
                for unit in leaf.units {
                    if unit.guardsRecent, let newest = AISpaceScanner.measure(unit.url).newest, newest > cutoff {
                        skipped += 1
                        continue
                    }
                    removals.append(AISpaceRemoval(unit: unit, entryID: entry.id, entryName: entry.name,
                                                   leafTitle: leaf.title, forcesTrash: leaf.safety.forcesTrash,
                                                   owner: leaf.owner, needsQuit: needsQuit))
                }
            }
            return (removals, skipped)
        }.value
    }

    /// Opens the apps quit for this clean-up again. Called when the removal finishes, when its review closes,
    /// and when the review could not open; only the first call does anything.
    func reopenQuitApps() {
        guard !appsToReopen.isEmpty else { return }
        let apps = appsToReopen
        appsToReopen = []
        Task { await AISpaceQuit.relaunch(apps) }
    }

    /// Called after a removal batch with the paths it removed; scans again when any of them was on this page.
    func didRemove(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        AgentWorktreeScanner.didRemove(paths)
        let listed = entries.contains { entry in
            entry.selectableLeaves.contains { leaf in leaf.units.contains { paths.contains($0.url.path) } }
        }
        guard listed else { return }
        let touched = Set(entries.filter { entry in
            entry.selectableLeaves.contains { leaf in leaf.units.contains { paths.contains($0.url.path) } }
        }.map(\.id))
        noteCleanUp(paths)
        remeasure(touched)
    }

    /// Measures only the given sources again, after a clean-up. Rescanning the whole page walked every AI tool,
    /// model and cache folder and ran ps, lsof and git again for a change in one or two of them.
    /// Falls back to a full scan while one is running or when a source is no longer known.
    private func remeasure(_ ids: Set<String>) {
        let sources = lastSources.filter { ids.contains($0.id) }
        let worktrees = ids.contains(AgentWorktreeScanner.entryID)
        guard !scanning, sources.count + (worktrees ? 1 : 0) == ids.count else { return scan() }
        scanTask?.cancel()
        scanning = true
        for index in entries.indices where ids.contains(entries[index].id) { entries[index].isMeasured = false }
        scanTask = Task { [weak self] in
            let home = FileManager.default.homeDirectoryForCurrentUser
            let running = await Self.runningOwners()
            let scanner = AISpaceScanner(home: home, now: Date(), running: running)
            guard !Task.isCancelled, let self else { return }
            let measuring = AISpaceScanner.measureCache.begin()
            defer { AISpaceScanner.measureCache.end(measuring) }
            await withTaskGroup(of: (String, AISpaceEntry?).self) { group in
                for source in sources {
                    group.addTask(priority: .userInitiated) { (source.id, scanner.measure(source)) }
                }
                if worktrees {
                    group.addTask(priority: .userInitiated) {
                        (AgentWorktreeScanner.entryID, await AgentWorktreeScanner.entry(home: home, now: scanner.now))
                    }
                }
                for await (id, entry) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    self.apply(entry, for: id)
                }
            }
            guard !Task.isCancelled else { return }
            withAnimation(Theme.motion(.easeInOut(duration: 0.3))) { self.entries = Self.sortedBySize(self.entries) }
            self.selection.formIntersection(self.entries.flatMap(\.selectableLeaves).map(\.id))
            self.scanning = false
        }
    }

    /// Ids of the tools and caches whose processes run. When `ps` fails every one counts as running.
    nonisolated static func runningOwners() async -> Set<String> {
        var output: String?
        if let result = try? await ProcessCommand.run(URL(fileURLWithPath: "/bin/ps"), arguments: ["-axww", "-o", "command="],
                                                      timeout: 10), result.status == 0 {
            output = String(decoding: result.data, as: UTF8.self)
        }
        return AIProcessMatcher.running(AIProcessMatcher.allOwners, in: output)
    }
}
