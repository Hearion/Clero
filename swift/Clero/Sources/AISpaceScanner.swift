import Darwin
import Foundation

/// One thing removal moves: a file or folder, never a symbolic link.
struct AISpaceUnit: Hashable, Sendable {
    let url: URL
    let size: Int64
    let itemCount: Int
    let modified: Date?
    /// Session files are checked against the 24-hour window again right before removal.
    var guardsRecent = false
    /// Device and inode of a file with several hard links, so the names of one file count once in a total.
    var linkID: String? = nil

    /// Bytes the units take together, a hard-linked file once.
    static func total(_ units: [AISpaceUnit]) -> Int64 {
        var seen = Set<String>()
        return units.reduce(0) { sum, unit in
            if let id = unit.linkID, !seen.insert(id).inserted { return sum }
            return sum + unit.size
        }
    }
}

/// One row the page lists: a part of a tool's folder, a session group, a model or a cache folder.
struct AISpaceLeaf: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    var detail: String? = nil
    let path: URL
    let safety: AISafety
    /// Bytes on disk, including what removal keeps (recent sessions, project memory).
    var size: Int64 = 0
    /// Bytes the units account for.
    var removableSize: Int64 = 0
    var modified: Date? = nil
    var units: [AISpaceUnit] = []
    var note = ""
    /// The program Clero has to quit before cleaning this row (the tool runs and the part is not run-safe).
    var quitsProgram: String? = nil
    /// The tool, runtime or cache whose running state matters.
    var owner: String
    var runSafe = false
    /// Session groups; a row with children is a heading, its children are selected.
    var children: [AISpaceLeaf] = []

    var isSelectable: Bool { safety.isRemovable && !units.isEmpty && children.isEmpty }

    var selectableLeaves: [AISpaceLeaf] {
        children.isEmpty ? (isSelectable ? [self] : []) : children.flatMap(\.selectableLeaves)
    }
}

struct AISpaceEntry: Identifiable, Hashable, Sendable {
    /// `worktrees` and `processes` are what agents leave behind; see AISpaceWorktrees and AISpaceLeftovers.
    enum Kind: Hashable, Sendable { case tool, models, cache, worktrees, processes }

    let id: String
    let kind: Kind
    let name: String
    let symbol: String
    let path: URL
    var running: Bool
    var size: Int64
    var leaves: [AISpaceLeaf]
    /// False while the page shows the source from discovery (or the last scan) and its sizes are being measured.
    var isMeasured = true

    var selectableLeaves: [AISpaceLeaf] { leaves.flatMap(\.selectableLeaves) }
    var removableSize: Int64 { selectableLeaves.reduce(0) { $0 + $1.removableSize } }
}

struct AISpaceReport: Sendable {
    var tools: [AISpaceEntry] = []
    var models: [AISpaceEntry] = []
    var caches: [AISpaceEntry] = []
    var leftovers: [AISpaceEntry] = []
    var scannedAt = Date()

    var entries: [AISpaceEntry] { tools + models + caches + leftovers }
    var totalSize: Int64 { entries.reduce(0) { $0 + $1.size } }
    var removableSize: Int64 { entries.reduce(0) { $0 + $1.removableSize } }

    func leaf(withID id: String) -> AISpaceLeaf? {
        for entry in entries {
            if let leaf = entry.selectableLeaves.first(where: { $0.id == id }) { return leaf }
        }
        return nil
    }

    func entry(containing leafID: String) -> AISpaceEntry? {
        entries.first { $0.selectableLeaves.contains { $0.id == leafID } }
    }
}

struct AISpaceMeasurement: Sendable {
    var bytes: Int64 = 0
    /// Files and folders, the folder itself included.
    var items = 0
    var newest: Date?
}

/// Measures what the catalog describes under a home folder. It only reads; removal goes through Clero's removal review.
struct AISpaceScanner: Sendable {
    let home: URL
    var now = Date()
    /// Ids of the tools and caches that run; their parts that are not run-safe are marked as needing a quit.
    var running: Set<String> = []
    static let recentWindow: TimeInterval = 24 * 60 * 60

    var cutoff: Date { now.addingTimeInterval(-Self.recentWindow) }

    /// A tool, runtime or cache found on disk, before anything is measured.
    struct Source: Identifiable, Sendable {
        enum Rule: Sendable {
            case tool(AIToolRule)
            case runtime(AIModelRuntime)
            case cache(DevCacheRule)
        }

        let rule: Rule
        let path: URL

        var id: String {
            switch rule {
            case .tool(let tool): return tool.id
            case .runtime(let runtime): return runtime.id
            case .cache(let cache): return cache.id
            }
        }

        /// What the page lists while the source is being measured.
        var placeholder: AISpaceEntry {
            switch rule {
            case .tool(let tool):
                return AISpaceEntry(id: tool.id, kind: .tool, name: tool.name, symbol: tool.symbol, path: path,
                                    running: false, size: 0, leaves: [], isMeasured: false)
            case .runtime(let runtime):
                return AISpaceEntry(id: runtime.id, kind: .models, name: runtime.name, symbol: "cube", path: path,
                                    running: false, size: 0, leaves: [], isMeasured: false)
            case .cache(let cache):
                return AISpaceEntry(id: cache.id, kind: .cache, name: cache.name, symbol: cache.symbol, path: path,
                                    running: false, size: 0, leaves: [], isMeasured: false)
            }
        }
    }

    /// Which tools, runtimes and caches exist, from a few directory listings: fast enough to list them at once.
    func discover(tools: [AIToolRule] = AISpaceCatalog.tools,
                  runtimes: [AIModelRuntime] = AISpaceCatalog.modelRuntimes,
                  caches: [DevCacheRule] = AISpaceCatalog.devCaches) -> [Source] {
        let foundTools = tools.compactMap { tool -> Source? in
            let toolHome = url(tool.home)
            guard Self.kind(of: toolHome) == .directory,
                  tool.parts.contains(where: { $0.listed && !paths(of: $0).isEmpty }) else { return nil }
            return Source(rule: .tool(tool), path: toolHome)
        }
        let foundRuntimes = runtimes.compactMap { runtime -> Source? in
            guard let root = runtime.roots.map(url).first(where: { Self.kind(of: $0) == .directory }),
                  !Self.children(of: root).isEmpty else { return nil }
            return Source(rule: .runtime(runtime), path: root)
        }
        let foundCaches = caches.compactMap { cache -> Source? in
            guard let folder = cache.folders.map(url).first(where: {
                Self.kind(of: $0) == .directory && !Self.children(of: $0).isEmpty
            }) else { return nil }
            return Source(rule: .cache(cache), path: folder)
        }
        return foundTools + foundRuntimes + foundCaches
    }

    /// Measures one discovered source; nil when it turns out to hold nothing.
    func measure(_ source: Source) -> AISpaceEntry? {
        switch source.rule {
        case .tool(let tool): return scanTool(tool)
        case .runtime(let runtime): return scanRuntime(runtime)
        case .cache(let cache): return scanCache(cache)
        }
    }

    func scan(tools: [AIToolRule] = AISpaceCatalog.tools,
              runtimes: [AIModelRuntime] = AISpaceCatalog.modelRuntimes,
              caches: [DevCacheRule] = AISpaceCatalog.devCaches) -> AISpaceReport {
        // Every tool, runtime and cache is measured on its own, so they are measured side by side.
        let count = tools.count + runtimes.count + caches.count
        let results = Results(count: count)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let entry: AISpaceEntry?
            switch index {
            case ..<tools.count: entry = scanTool(tools[index])
            case ..<(tools.count + runtimes.count): entry = scanRuntime(runtimes[index - tools.count])
            default: entry = scanCache(caches[index - tools.count - runtimes.count])
            }
            results.set(entry, at: index)
        }
        let entries = results.values
        return AISpaceReport(tools: entries.prefix(tools.count).compactMap { $0 },
                             models: entries.dropFirst(tools.count).prefix(runtimes.count).compactMap { $0 },
                             caches: entries.suffix(caches.count).compactMap { $0 }, scannedAt: now)
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [AISpaceEntry?]

        init(count: Int) { stored = Array(repeating: nil, count: count) }

        func set(_ entry: AISpaceEntry?, at index: Int) {
            lock.lock()
            stored[index] = entry
            lock.unlock()
        }

        var values: [AISpaceEntry?] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    // MARK: Tools

    func scanTool(_ rule: AIToolRule) -> AISpaceEntry? {
        let toolHome = url(rule.home)
        guard Self.kind(of: toolHome) == .directory else { return nil }
        let isRunning = running.contains(rule.id)
        let matched = rule.parts.map { paths(of: $0) }
        // A folder that holds none of the tool's known parts belongs to something else (another app's data).
        guard rule.parts.indices.contains(where: { rule.parts[$0].listed && !matched[$0].isEmpty }) else { return nil }
        var covered = Set(matched.flatMap { $0.map(\.path) })
        var leaves: [AISpaceLeaf] = []

        for (index, part) in rule.parts.enumerated() where part.listed {
            let found = matched[index]
            guard let first = found.first else { continue }
            let skip = nestedPaths(inside: part, of: rule)
            var leaf = AISpaceLeaf(id: part.id, title: part.title,
                                   path: part.isGlob ? first.deletingLastPathComponent() : first,
                                   safety: part.safety, note: part.note, owner: rule.id, runSafe: part.runSafe)
            if part.isGlob { leaf.detail = (part.path as NSString).lastPathComponent }
            switch part.sessions {
            case .claudeProjects: leaf.children = claudeProjects(in: first, part: part, owner: rule.id)
            case .codexMonths: leaf.children = codexMonths(in: first, part: part, owner: rule.id)
            case .antigravityConversations:
                leaf.children = antigravityMonths(in: first, part: part, owner: rule.id)
                leaf.size += Self.measure(first.deletingLastPathComponent().appendingPathComponent("brain")).bytes
            case .none: break
            }
            if part.releases {
                let (keep, old) = Self.releaseFolders(in: first)
                leaf.units = old.map(unit)
                leaf.size = leaf.units.reduce(0) { $0 + $1.size }
                if let keep { leaf.detail = "保留正在使用的 \(keep)" }
                covered.formUnion(old.map(\.path))
            } else if part.safety.isRemovable && part.sessions == .none {
                // The units are the part's contents, so their sizes are the part's size: measured once.
                leaf.units = found.flatMap { path -> [AISpaceUnit] in
                    Self.kind(of: path) == .directory ? contents(of: path, skipping: skip) : [unit(path)]
                }
                leaf.size = AISpaceUnit.total(leaf.units)
                leaf.modified = leaf.units.compactMap(\.modified).max()
            } else {
                for path in found {
                    let measured = Self.measure(path, skipping: skip)
                    leaf.size += measured.bytes
                    leaf.modified = Self.later(leaf.modified, measured.newest)
                }
            }
            if !leaf.children.isEmpty {
                leaf.modified = leaf.children.compactMap(\.modified).max()
                leaf.removableSize = leaf.children.reduce(0) { $0 + $1.removableSize }
            } else {
                leaf.removableSize = AISpaceUnit.total(leaf.units)
            }
            if isRunning && !part.runSafe {
                leaf.quitsProgram = rule.name
                leaf.children = leaf.children.map { var child = $0; child.quitsProgram = rule.name; return child }
            }
            guard leaf.size > 0 || !leaf.units.isEmpty || !leaf.children.isEmpty else { continue }
            leaves.append(leaf)
        }

        // What the table does not know, grouped by the top-level entry it is in.
        var unknown: [String: [URL]] = [:]
        var order: [String] = []
        for path in Self.uncovered(in: toolHome, covered: covered) {
            let relative = String(path.path.dropFirst(toolHome.path.count + 1))
            let top = relative.split(separator: "/", maxSplits: 1).first.map(String.init) ?? relative
            if unknown[top] == nil { order.append(top) }
            unknown[top, default: []].append(path)
        }
        for top in order {
            let paths = unknown[top] ?? []
            let measured = paths.map { Self.measure($0) }
            let size = measured.reduce(0) { $0 + $1.bytes }
            guard size > 0 else { continue }
            leaves.append(AISpaceLeaf(id: "unknown:\(rule.id):\(top)", title: top, path: toolHome.appendingPathComponent(top),
                                      safety: .unknown, size: size,
                                      modified: measured.compactMap(\.newest).max(),
                                      note: "Clero 还不认识这一项，只显示占用，不提供清理。", owner: rule.id))
        }

        // The parts and unknown entries cover the whole folder, so their sum is its size.
        return AISpaceEntry(id: rule.id, kind: .tool, name: rule.name, symbol: rule.symbol, path: toolHome,
                            running: isRunning, size: leaves.reduce(0) { $0 + $1.size }, leaves: Self.ordered(leaves))
    }

    /// Paths of other parts inside `part`'s folder, which `part` leaves to them. Of a releases folder only the
    /// old releases are left out: the release in use counts in the parent.
    private func nestedPaths(inside part: AIPartRule, of rule: AIToolRule) -> Set<String> {
        guard part.isFolder, !part.isGlob else { return [] }
        let base = url(part.path).path
        var nested = Set<String>()
        for other in rule.parts where other.id != part.id && !other.isGlob {
            let path = url(other.path)
            guard path.path.hasPrefix(base + "/") else { continue }
            if other.releases { nested.formUnion(Self.releaseFolders(in: path).old.map(\.path)) }
            else { nested.insert(path.path) }
        }
        return nested
    }

    // MARK: Sessions

    private func claudeProjects(in folder: URL, part: AIPartRule, owner: String) -> [AISpaceLeaf] {
        Self.children(of: folder).filter { Self.kind(of: $0) == .directory }.compactMap { project in
            var units: [AISpaceUnit] = []
            var sessions = 0
            var recent = 0
            var cwd: String?
            var measured = AISpaceMeasurement(items: 1)
            var sessionUnits: [String: AISpaceUnit] = [:]
            for child in Self.children(of: project) {
                var childUnit = unit(child)
                childUnit.guardsRecent = true
                measured.bytes += childUnit.size
                measured.newest = Self.later(measured.newest, childUnit.modified)
                sessionUnits[child.lastPathComponent] = childUnit
            }
            for file in Self.children(of: project) where file.pathExtension == "jsonl" && Self.kind(of: file) == .file {
                sessions += 1
                guard let sessionUnit = sessionUnits[file.lastPathComponent] else { continue }
                let companion = file.deletingPathExtension()
                let companionUnit = Self.kind(of: companion) == .directory ? sessionUnits[companion.lastPathComponent] : nil
                if cwd == nil { cwd = Self.jsonlString(file, field: "cwd") }
                if let newest = Self.later(sessionUnit.modified, companionUnit?.modified), newest > cutoff {
                    recent += 1
                    continue
                }
                units.append(sessionUnit)
                if let companionUnit { units.append(companionUnit) }
            }
            guard measured.bytes > 0 else { return nil }
            var detail = "\(sessions) 个会话"
            if recent > 0 { detail += "，\(recent) 个最近 24 小时内的会保留" }
            if let cwd, Self.kind(of: URL(fileURLWithPath: cwd)) == nil { detail += "，项目文件夹已不存在" }
            return AISpaceLeaf(id: "\(part.id):\(project.lastPathComponent)",
                               title: cwd.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? project.lastPathComponent,
                               detail: detail, path: project, safety: part.safety, size: measured.bytes,
                               removableSize: units.reduce(0) { $0 + $1.size }, modified: measured.newest,
                               units: units, note: part.note, owner: owner, runSafe: part.runSafe)
        }.sorted { $0.size > $1.size }
    }

    private func codexMonths(in folder: URL, part: AIPartRule, owner: String) -> [AISpaceLeaf] {
        struct Month { var units: [AISpaceUnit] = []; var size: Int64 = 0; var sessions = 0; var recent = 0; var newest: Date? }
        var months: [String: Month] = [:]
        for year in Self.children(of: folder) where Self.isNumber(year.lastPathComponent, digits: 4) {
            for month in Self.children(of: year) where Self.isNumber(month.lastPathComponent, digits: 2) {
                let key = "\(year.lastPathComponent)-\(month.lastPathComponent)"
                var group = months[key] ?? Month()
                for day in Self.children(of: month) where Self.kind(of: day) == .directory {
                    for file in Self.children(of: day) where Self.kind(of: file) == .file {
                        let measured = Self.measure(file)
                        group.size += measured.bytes
                        group.newest = Self.later(group.newest, measured.newest)
                        if Self.isSessionLog(file) { group.sessions += 1 }
                        if let newest = measured.newest, newest > cutoff {
                            if Self.isSessionLog(file) { group.recent += 1 }
                            continue
                        }
                        var fileUnit = unit(file, measured: measured)
                        fileUnit.guardsRecent = true
                        group.units.append(fileUnit)
                    }
                }
                months[key] = group
            }
        }
        return months.compactMap { key, month in
            guard month.size > 0 else { return nil }
            let parts = key.split(separator: "-")
            var detail = "\(month.sessions) 个会话"
            if month.recent > 0 { detail += "，\(month.recent) 个最近 24 小时内的会保留" }
            return AISpaceLeaf(id: "\(part.id):\(key)", title: "\(parts[0]) 年 \(Int(parts[1]) ?? 0) 月", detail: detail,
                               path: folder.appendingPathComponent(parts[0].description).appendingPathComponent(parts[1].description),
                               safety: part.safety, size: month.size, removableSize: month.units.reduce(0) { $0 + $1.size },
                               modified: month.newest, units: month.units, note: part.note, owner: owner, runSafe: part.runSafe)
        }.sorted { $0.id > $1.id }
    }

    /// Antigravity keeps a conversation as `conversations/<id>.db` (with its -shm and -wal files) and its
    /// artifacts in `brain/<id>/`. Both go together, grouped by the month the conversation last changed.
    private func antigravityMonths(in folder: URL, part: AIPartRule, owner: String) -> [AISpaceLeaf] {
        let brain = folder.deletingLastPathComponent().appendingPathComponent("brain")
        var files: [String: [URL]] = [:]
        for file in Self.children(of: folder) where Self.kind(of: file) == .file {
            guard let range = file.lastPathComponent.range(of: ".db") else { continue }
            files[String(file.lastPathComponent[..<range.lowerBound]), default: []].append(file)
        }
        struct Month { var units: [AISpaceUnit] = []; var size: Int64 = 0; var sessions = 0; var recent = 0; var newest: Date? }
        var months: [String: Month] = [:]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        for (id, paths) in files {
            var conversation = paths.map(unit)
            let artifacts = brain.appendingPathComponent(id)
            if Self.kind(of: artifacts) == .directory { conversation.append(unit(artifacts)) }
            let newest = conversation.compactMap(\.modified).max()
            let parts = calendar.dateComponents([.year, .month], from: newest ?? now)
            let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
            var month = months[key] ?? Month()
            month.sessions += 1
            month.size += conversation.reduce(0) { $0 + $1.size }
            month.newest = Self.later(month.newest, newest)
            if let newest, newest > cutoff {
                month.recent += 1
            } else {
                month.units += conversation.map { var guarded = $0; guarded.guardsRecent = true; return guarded }
            }
            months[key] = month
        }
        return months.compactMap { key, month in
            guard month.size > 0 else { return nil }
            let parts = key.split(separator: "-")
            var detail = "\(month.sessions) 个会话"
            if month.recent > 0 { detail += "，\(month.recent) 个最近 24 小时内的会保留" }
            return AISpaceLeaf(id: "\(part.id):\(key)", title: "\(parts[0]) 年 \(Int(parts[1]) ?? 0) 月", detail: detail,
                               path: folder, safety: part.safety, size: month.size,
                               removableSize: AISpaceUnit.total(month.units), modified: month.newest, units: month.units,
                               note: part.note, owner: owner, runSafe: part.runSafe)
        }.sorted { $0.id > $1.id }
    }

    /// The release a `current` link next to `folder` points to, and the other releases in `folder`. Without a
    /// readable link pointing into `folder` nothing is offered.
    static func releaseFolders(in folder: URL) -> (keep: String?, old: [URL]) {
        let link = folder.deletingLastPathComponent().appendingPathComponent("current")
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return (nil, []) }
        let target = destination.hasPrefix("/") ? URL(fileURLWithPath: destination)
            : folder.deletingLastPathComponent().appendingPathComponent(destination)
        let resolved = target.standardizedFileURL
        guard resolved.deletingLastPathComponent().path == folder.standardizedFileURL.path,
              kind(of: resolved) == .directory else { return (nil, []) }
        let keep = resolved.lastPathComponent
        return (keep, children(of: folder).filter { $0.lastPathComponent != keep && kind(of: $0) == .directory })
    }

    // MARK: Models

    func scanRuntime(_ runtime: AIModelRuntime) -> AISpaceEntry? {
        guard let root = runtime.roots.map(url).first(where: { Self.kind(of: $0) == .directory }) else { return nil }
        let leaves: [AISpaceLeaf]
        switch runtime.layout {
        case .ollama: leaves = ollamaModels(in: root, runtime: runtime)
        case .huggingFace:
            leaves = Self.children(of: root).filter {
                $0.lastPathComponent.hasPrefix("models--") && Self.kind(of: $0) == .directory
            }.map { folder in
                let name = folder.lastPathComponent.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
                return modelLeaf(runtime: runtime, name: name, folder: folder)
            }
        case .publisherModel:
            leaves = Self.children(of: root).filter { Self.kind(of: $0) == .directory }.flatMap { publisher in
                Self.children(of: publisher).filter { Self.kind(of: $0) == .directory }.map { folder in
                    modelLeaf(runtime: runtime, name: "\(publisher.lastPathComponent)/\(folder.lastPathComponent)", folder: folder)
                }
            }
        case .flat: leaves = flatModels(in: root, runtime: runtime)
        }
        let size = Self.measure(root).bytes
        guard size > 0 else { return nil }
        return AISpaceEntry(id: runtime.id, kind: .models, name: runtime.name, symbol: "cube", path: root, running: false,
                            size: size, leaves: leaves.filter { $0.size > 0 }.sorted { $0.size > $1.size })
    }

    private func modelLeaf(runtime: AIModelRuntime, name: String, folder: URL) -> AISpaceLeaf {
        let folderUnit = unit(folder)
        return AISpaceLeaf(id: "model:\(runtime.id):\(name)", title: name, path: folder, safety: .optional,
                           size: folderUnit.size, removableSize: folderUnit.size, modified: folderUnit.modified,
                           units: [folderUnit], note: "删除后需要重新下载这个模型。", owner: runtime.id)
    }

    /// One row per entry of `root`. A file named after another entry plus a suffix is that model's metadata and
    /// goes with it: llama.cpp keeps `<model>.gguf.json` and `<model>.gguf.etag` next to `<model>.gguf`.
    private func flatModels(in root: URL, runtime: AIModelRuntime) -> [AISpaceLeaf] {
        let entries = Self.children(of: root).filter { !$0.lastPathComponent.hasPrefix(".") && Self.kind(of: $0) != nil }
        let names = entries.map(\.lastPathComponent)
        var companions: [String: [URL]] = [:]
        var models: [URL] = []
        for entry in entries {
            let name = entry.lastPathComponent
            // The shortest name it extends is the model itself, never another companion.
            if Self.kind(of: entry) == .file,
               let model = names.filter({ name.hasPrefix($0 + ".") }).min(by: { $0.count < $1.count }) {
                companions[model, default: []].append(entry)
            } else {
                models.append(entry)
            }
        }
        return models.map { model in
            let name = model.lastPathComponent
            let units = ([model] + (companions[name] ?? [])).map(unit)
            let size = AISpaceUnit.total(units)
            return AISpaceLeaf(id: "model:\(runtime.id):\(name)", title: name, path: model, safety: .optional,
                               size: size, removableSize: size, modified: units.compactMap(\.modified).max(),
                               units: units, note: "删除后需要重新下载这个模型。", owner: runtime.id)
        }
    }

    /// One row per manifest. Removing a model moves its manifest and the blobs no other manifest names; blobs it
    /// shares stay and are reported in the row's detail.
    private func ollamaModels(in root: URL, runtime: AIModelRuntime) -> [AISpaceLeaf] {
        let manifests = root.appendingPathComponent("manifests")
        var found: [(name: String, manifest: URL, blobs: Set<String>)] = []
        for registry in Self.children(of: manifests) {
            for namespace in Self.children(of: registry) {
                for model in Self.children(of: namespace) {
                    for tag in Self.children(of: model) where Self.kind(of: tag) == .file {
                        let blobs = Self.ollamaBlobs(in: tag)
                        guard !blobs.isEmpty else { continue }
                        var name = "\(model.lastPathComponent):\(tag.lastPathComponent)"
                        if namespace.lastPathComponent != "library" { name = "\(namespace.lastPathComponent)/\(name)" }
                        if registry.lastPathComponent != "registry.ollama.ai" { name = "\(registry.lastPathComponent)/\(name)" }
                        found.append((name, tag, blobs))
                    }
                }
            }
        }
        var references: [String: Int] = [:]
        for model in found { for blob in model.blobs { references[blob, default: 0] += 1 } }
        let blobFolder = root.appendingPathComponent("blobs")
        return found.map { model in
            var units = [unit(model.manifest)]
            var shared: Int64 = 0
            for blob in model.blobs.sorted() {
                let path = blobFolder.appendingPathComponent(blob)
                guard Self.kind(of: path) == .file else { continue }
                if references[blob] == 1 { units.append(unit(path)) }
                else { shared += Self.measure(path).bytes }
            }
            let size = units.reduce(0) { $0 + $1.size }
            return AISpaceLeaf(id: "model:\(runtime.id):\(model.name)", title: model.name,
                               detail: shared > 0 ? "另有 \(Self.byteText(shared)) 与其他模型共用，会保留" : nil,
                               path: model.manifest, safety: .optional, size: size, removableSize: size,
                               modified: units.compactMap(\.modified).max(), units: units,
                               note: "删除后需要重新下载这个模型。", owner: runtime.id)
        }
    }

    /// Blob file names (`sha256-<hex>`) an Ollama manifest names.
    static func ollamaBlobs(in manifest: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var layers = (json["layers"] as? [[String: Any]]) ?? []
        if let config = json["config"] as? [String: Any] { layers.append(config) }
        return Set(layers.compactMap { layer -> String? in
            guard let digest = layer["digest"] as? String else { return nil }
            let name = digest.replacingOccurrences(of: ":", with: "-")
            guard name.hasPrefix("sha256-"), !name.contains("/"), name.count == 71 else { return nil }
            return name
        })
    }

    // MARK: Developer caches

    func scanCache(_ rule: DevCacheRule) -> AISpaceEntry? {
        let isRunning = running.contains(rule.id)
        let leaves = rule.folders.compactMap { relative -> AISpaceLeaf? in
            let folder = url(relative)
            guard Self.kind(of: folder) == .directory else { return nil }
            guard rule.safety.isRemovable else {
                // Listed for its size only: no units, so nothing can select or remove it.
                let measured = Self.measure(folder)
                guard measured.bytes > 0 else { return nil }
                return AISpaceLeaf(id: "\(rule.id):\(relative)", title: "~/" + relative, path: folder, safety: rule.safety,
                                   size: measured.bytes, modified: measured.newest, note: rule.note, owner: rule.id)
            }
            let units = contents(of: folder, skipping: [])
            let size = AISpaceUnit.total(units)
            guard size > 0 else { return nil }
            return AISpaceLeaf(id: "\(rule.id):\(relative)", title: "~/" + relative, path: folder, safety: rule.safety,
                               size: size, removableSize: size, modified: units.compactMap(\.modified).max(), units: units,
                               note: rule.note, quitsProgram: isRunning ? rule.name : nil,
                               owner: rule.id)
        }
        guard !leaves.isEmpty else { return nil }
        return AISpaceEntry(id: rule.id, kind: .cache, name: rule.name, symbol: rule.symbol, path: leaves[0].path,
                            running: isRunning, size: leaves.reduce(0) { $0 + $1.size }, leaves: leaves)
    }

    // MARK: Paths

    func url(_ relative: String) -> URL {
        var path = relative
        while path.hasSuffix("/") { path.removeLast() }
        return home.appendingPathComponent(path)
    }

    /// The existing files and folders a part names, never symbolic links.
    func paths(of part: AIPartRule) -> [URL] {
        let location = url(part.path)
        if part.isGlob {
            let pattern = location.lastPathComponent
            return Self.children(of: location.deletingLastPathComponent()).filter { child in
                fnmatch(pattern, child.lastPathComponent, FNM_PERIOD) == 0 && Self.kind(of: child) != nil
            }.sorted { $0.path < $1.path }
        }
        guard let kind = Self.kind(of: location), (kind == .directory) == part.isFolder else { return [] }
        return [location]
    }

    /// A folder's entries as removal units, leaving out the paths in `skip` and the folders that hold one.
    private func contents(of folder: URL, skipping skip: Set<String>) -> [AISpaceUnit] {
        Self.children(of: folder).compactMap { child in
            guard child.lastPathComponent != ".DS_Store", Self.kind(of: child) != nil, !skip.contains(child.path),
                  !skip.contains(where: { $0.hasPrefix(child.path + "/") }) else { return nil }
            let measured = unit(child)
            return measured.size > 0 || measured.itemCount > 0 ? measured : nil
        }
    }

    private func unit(_ url: URL) -> AISpaceUnit { unit(url, measured: Self.measure(url)) }

    private func unit(_ url: URL, measured: AISpaceMeasurement) -> AISpaceUnit {
        var result = AISpaceUnit(url: url, size: measured.bytes, itemCount: max(1, measured.items), modified: measured.newest)
        var information = stat()
        if lstat(url.path, &information) == 0, information.st_mode & S_IFMT == S_IFREG, information.st_nlink > 1 {
            result.linkID = "\(information.st_dev):\(information.st_ino)"
        }
        return result
    }

    // MARK: File system

    enum Kind { case file, directory }

    /// A regular file or folder; nil for anything else, symbolic links included.
    static func kind(of url: URL) -> Kind? {
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return nil }
        switch information.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: return nil
        }
    }

    static func children(of folder: URL) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.sorted().map { folder.appendingPathComponent($0) }
    }

    /// Entries in `folder` that no covered path is or holds, going into the folders that hold one.
    static func uncovered(in folder: URL, covered: Set<String>) -> [URL] {
        children(of: folder).flatMap { child -> [URL] in
            guard child.lastPathComponent != ".DS_Store", !covered.contains(child.path) else { return [] }
            if covered.contains(where: { $0.hasPrefix(child.path + "/") }) {
                return kind(of: child) == .directory ? uncovered(in: child, covered: covered) : []
            }
            return [child]
        }
    }

    /// Folders already measured during the current scan. A source's parts are measured one by one and then the
    /// whole folder again (session logs, model runtimes, worktrees); with this, the second walk takes the
    /// measured folders' totals instead of walking them again.
    final class MeasureCache: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0
        private(set) var generation = 0
        private var folders: [String: AISpaceMeasurement] = [:]

        /// Each scan starts empty: a scan started after a clean-up must not see sizes from before it.
        func begin() -> Int {
            lock.withLock {
                active += 1
                generation += 1
                folders.removeAll()
                return generation
            }
        }
        func end(_ scan: Int) {
            lock.withLock {
                active = max(0, active - 1)
                if scan == generation { active = 0; folders.removeAll() }
            }
        }
        var current: Int { lock.withLock { active > 0 ? generation : -1 } }
        func lookup(_ path: String) -> AISpaceMeasurement? { lock.withLock { active > 0 ? folders[path] : nil } }
        /// Kept only when the measurement began in the scan still running.
        func store(_ path: String, _ value: AISpaceMeasurement, from scan: Int) {
            lock.withLock { if active > 0, scan == generation { folders[path] = value } }
        }
    }

    static let measureCache = MeasureCache()

    /// Space on disk without following links; a file with several hard links inside the path counts once.
    static func measure(_ url: URL, skipping skip: Set<String> = []) -> AISpaceMeasurement {
        if skip.isEmpty, let cached = measureCache.lookup(url.path) { return cached }
        let scan = measureCache.current
        var result = AISpaceMeasurement()
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return result }
        let type = information.st_mode & S_IFMT
        if type == S_IFREG {
            return AISpaceMeasurement(bytes: Int64(information.st_blocks) * 512, items: 1,
                                      newest: Date(timeIntervalSince1970: TimeInterval(information.st_mtimespec.tv_sec)))
        }
        guard type == S_IFDIR else { return result }
        result.items = 1
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                      .contentModificationDateKey, .linkCountKey]
        let keySet = Set(keys)
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { _, _ in true }) else { return result }
        var linked = Set<String>()
        for case let item as URL in walker {
            if !skip.isEmpty, skip.contains(item.path) {
                walker.skipDescendants()
                continue
            }
            guard let values = try? item.resourceValues(forKeys: keySet), values.isSymbolicLink != true else { continue }
            if values.isDirectory == true, let cached = measureCache.lookup(item.path),
               skip.isEmpty || !skip.contains(where: { $0.hasPrefix(item.path + "/") }) {
                walker.skipDescendants()
                result.items += cached.items
                result.bytes += cached.bytes
                result.newest = later(result.newest, cached.newest)
                continue
            }
            result.items += 1
            guard values.isRegularFile == true else { continue }
            if (values.linkCount ?? 1) > 1 {
                var linkInformation = stat()
                if lstat(item.path, &linkInformation) == 0,
                   !linked.insert("\(linkInformation.st_dev):\(linkInformation.st_ino)").inserted { continue }
            }
            result.bytes += Int64(values.totalFileAllocatedSize ?? 0)
            result.newest = later(result.newest, values.contentModificationDate)
        }
        if skip.isEmpty, scan >= 0 { measureCache.store(url.path, result, from: scan) }
        return result
    }

    /// The first string value of `field` in a JSON-lines file, reading at most its first 256 KB. The file is
    /// read in small pieces until a line has the field (usually the first one), not 256 KB at a time, and the
    /// answer is kept while the file stays the same: two scanners ask about the same sessions on every scan.
    static func jsonlString(_ file: URL, field: String) -> String? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        let stamp = JSONLStamp(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                               modified: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
        let key = file.path + "\u{0}" + field
        if let cached = jsonlCache.withLock({ $0[key] }), cached.stamp == stamp { return cached.value }
        let value = readJSONLString(file, field: field)
        jsonlCache.withLock { cache in
            if cache.count > 4_096 { cache.removeAll() }
            cache[key] = (stamp, value)
        }
        return value
    }

    private struct JSONLStamp: Equatable {
        let device: dev_t, inode: ino_t, size: off_t, modified: Int, nanoseconds: Int
    }

    private static let jsonlCache = JSONLCache()

    private final class JSONLCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (stamp: JSONLStamp, value: String?)] = [:]
        func withLock<T>(_ body: (inout [String: (stamp: JSONLStamp, value: String?)]) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&entries)
        }
    }

    private static func readJSONLString(_ file: URL, field: String) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let limit = 256 * 1024
        var pending = Data()
        var total = 0
        func value(in line: Data) -> String? {
            guard !line.isEmpty, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let value = object[field] as? String, !value.isEmpty else { return nil }
            return value
        }
        while total < limit {
            guard let chunk = try? handle.read(upToCount: min(16 * 1024, limit - total)), !chunk.isEmpty else { break }
            total += chunk.count
            pending.append(chunk)
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = pending[pending.startIndex..<newline]
                if let found = value(in: Data(line)) { return found }
                pending = Data(pending[pending.index(after: newline)...])
            }
        }
        // What is left is the last line inside the limit, possibly cut short.
        return value(in: pending)
    }

    /// A session log, plain (`.jsonl`) or compressed (`.jsonl.zst`).
    static func isSessionLog(_ file: URL) -> Bool { file.lastPathComponent.contains(".jsonl") }

    static func later(_ first: Date?, _ second: Date?) -> Date? {
        switch (first, second) {
        case let (first?, second?): return max(first, second)
        default: return first ?? second
        }
    }

    static func isNumber(_ text: String, digits: Int) -> Bool {
        text.count == digits && text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber)
    }

    static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    /// Safe parts first, then by size.
    static func ordered(_ leaves: [AISpaceLeaf]) -> [AISpaceLeaf] {
        leaves.sorted { $0.safety != $1.safety ? $0.safety < $1.safety : $0.size > $1.size }
    }
}
