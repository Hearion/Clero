import Foundation

// Git worktrees AI coding agents create and often leave behind: Claude Code in `<repository>/.claude/worktrees/`,
// Codex in `~/.codex/worktrees/<id>/<repository>/`, Cursor in `~/.cursor/worktrees/`. A worktree is offered for
// removal only when git confirms nothing would be lost; everything else is listed with the reason it stays.

/// One linked worktree in a place agents use.
struct AgentWorktree: Hashable, Sendable {
    /// What git reports about the worktree; nil when git could not tell.
    struct Status: Hashable, Sendable {
        /// Entries of `git status --porcelain`: modified, staged and untracked files.
        var changes = 0
        /// Commits on HEAD that no other branch, remote branch or tag holds.
        var unmerged = 0
    }

    let path: URL
    let repository: URL
    /// The agent that keeps worktrees in this place.
    let agent: String
    /// nil for a detached HEAD.
    var branch: String?
    var status: Status?
    /// A process works in it, or the agent that locked it still runs.
    var inUse = false
    var size: Int64 = 0
    var itemCount = 0
    var modified: Date?

    /// Why the worktree is not offered, most important first; empty when it can go.
    func reasons(cutoff: Date) -> [String] {
        var reasons: [String] = []
        if inUse { reasons.append("正在使用中") }
        if let status {
            if status.changes > 0 { reasons.append("有 \(status.changes) 处未提交的改动") }
            if status.unmerged > 0 { reasons.append("有 \(status.unmerged) 个未合并的提交") }
        } else {
            reasons.append("无法确认状态")
        }
        if let modified, modified > cutoff { reasons.append("最近 24 小时内有改动") }
        return reasons
    }

    /// Clean worktrees are optional; any reason to keep one makes it protected, so no checkbox and no
    /// "select all" reaches it.
    func safety(cutoff: Date) -> AISafety { reasons(cutoff: cutoff).isEmpty ? .optional : .protected }
}

/// One record of `git worktree list --porcelain`.
struct ListedWorktree: Hashable, Sendable {
    var path: String
    var branch: String?
    var isBare = false
    /// The lock's reason; an empty string for a lock without one, nil when not locked.
    var locked: String?
    var isPrunable = false
}

struct AgentWorktreeScanner: Sendable {
    static let entryID = "leftovers.worktrees"

    let home: URL
    var now = Date()
    let git: URL
    /// Working folders of the running processes; a worktree that holds one is in use.
    var workingDirectories: Set<String> = []
    /// False when the running processes could not be listed; every worktree then counts as in use.
    var knowsProcesses = true
    /// The scan never walks the disk: it looks at this many session folders, repositories and worktrees at most.
    var projectLimit = 300
    var repositoryLimit = 100
    var worktreeLimit = 200

    var cutoff: Date { now.addingTimeInterval(-AISpaceScanner.recentWindow) }

    /// Folders in the home folder where agents keep the worktrees of every repository.
    static let sharedRoots: [(folder: String, agent: String)] = [
        (".codex/worktrees", "Codex"), (".cursor/worktrees", "Cursor"), (".claude-worktrees", "Claude Code"),
    ]
    /// Folders inside a repository where agents keep its worktrees.
    static let repositoryFolders: [(fragment: String, agent: String)] = [
        ("/.claude/worktrees/", "Claude Code"), ("/.codex/worktrees/", "Codex"), ("/.cursor/worktrees/", "Cursor"),
    ]

    /// An installed git. `/usr/bin/git` is left out on purpose: without developer tools it only opens the
    /// system's install prompt.
    static func locateGit() -> URL? {
        ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
         "/opt/homebrew/bin/git", "/usr/local/bin/git"]
            .first(where: FileManager.default.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }

    // MARK: Pure parts

    /// The agent whose worktrees live at `path`; nil for a worktree the user made somewhere else. A repository's
    /// agent folder counts only directly inside that repository, not anywhere up the path.
    static func agent(forWorktreeAt path: String, repository: String, home: String) -> String? {
        for root in sharedRoots where path.hasPrefix("\(home)/\(root.folder)/") { return root.agent }
        return repositoryFolders.first { path.hasPrefix(repository + $0.fragment) }?.agent
    }

    static func parseWorktreeList(_ output: String) -> [ListedWorktree] {
        var listed: [ListedWorktree] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            if parts.first == "worktree" {
                listed.append(ListedWorktree(path: value))
                continue
            }
            guard let last = listed.indices.last else { continue }
            switch parts.first {
            case "branch": listed[last].branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : value
            case "bare": listed[last].isBare = true
            case "locked": listed[last].locked = value
            case "prunable": listed[last].isPrunable = true
            default: break
            }
        }
        return listed
    }

    /// The process id an agent wrote into its lock ("claude agent … (pid 123 start …)").
    static func lockingProcess(_ reason: String) -> Int32? {
        guard let range = reason.range(of: "pid ") else { return nil }
        return Int32(reason[range.upperBound...].prefix { $0.isNumber })
    }

    /// The main repository a worktree's `.git` file points to: `gitdir: <repository>/.git/worktrees/<name>`.
    static func repository(fromGitFile contents: String) -> (repository: String, administration: String)? {
        guard let line = contents.split(separator: "\n").first, line.hasPrefix("gitdir: ") else { return nil }
        let folder = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
        guard let range = folder.range(of: "/.git/worktrees/"), folder.hasPrefix("/") else { return nil }
        return (String(folder[..<range.lowerBound]), folder)
    }

    // MARK: Discovery

    private static func gitFile(in folder: URL) -> (repository: String, administration: String)? {
        let file = folder.appendingPathComponent(".git")
        guard AISpaceScanner.kind(of: file) == .file, let data = try? Data(contentsOf: file), data.count < 4_096 else { return nil }
        return repository(fromGitFile: String(decoding: data, as: UTF8.self))
    }

    /// The repository `folder` is in, looking a few levels up; a folder inside a linked worktree gives the main one.
    private func repository(containing folder: URL) -> URL? {
        var current = folder.standardizedFileURL
        for _ in 0..<8 {
            guard current.path.count > 1 else { return nil }
            let marker = current.appendingPathComponent(".git")
            if AISpaceScanner.kind(of: marker) == .directory { return current }
            if let linked = Self.gitFile(in: current) { return URL(fileURLWithPath: linked.repository) }
            current.deleteLastPathComponent()
        }
        return nil
    }

    /// Repositories agents worked in: the folders Claude Code's sessions name, and the repositories the worktrees
    /// in the shared folders point back to.
    func repositories() -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        func add(_ repository: URL?) {
            guard let repository, found.count < repositoryLimit, AISpaceScanner.kind(of: repository) == .directory,
                  seen.insert(repository.path).inserted else { return }
            found.append(repository)
        }
        for folder in sharedWorktreeFolders() { add(Self.gitFile(in: folder).map { URL(fileURLWithPath: $0.repository) }) }
        let projects = home.appendingPathComponent(".claude/projects")
        for project in AISpaceScanner.children(of: projects).prefix(projectLimit) {
            // The folder's name is the path with every separator replaced, so the path comes from a session.
            let sessions = AISpaceScanner.children(of: project).filter { $0.pathExtension == "jsonl" }.prefix(3)
            guard let cwd = sessions.lazy.compactMap({ AISpaceScanner.jsonlString($0, field: "cwd") }).first else { continue }
            add(repository(containing: URL(fileURLWithPath: cwd)))
        }
        return found
    }

    /// Worktree folders (they hold a `.git` file) up to three levels into the shared folders.
    private func sharedWorktreeFolders() -> [URL] {
        var found: [URL] = []
        var visited = 0
        func walk(_ folder: URL, depth: Int) {
            for child in AISpaceScanner.children(of: folder) where AISpaceScanner.kind(of: child) == .directory {
                visited += 1
                guard visited <= 1_000, found.count < worktreeLimit else { return }
                if AISpaceScanner.kind(of: child.appendingPathComponent(".git")) == .file { found.append(child) }
                else if depth < 3 { walk(child, depth: depth + 1) }
            }
        }
        for root in Self.sharedRoots { walk(home.appendingPathComponent(root.folder), depth: 1) }
        return found
    }

    // MARK: Git

    /// Runs git without letting it write (no index refresh), prompt, or run what a repository configures.
    func run(_ arguments: [String], in folder: URL, timeout: TimeInterval = 10) async -> String? {
        let fixed = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                     "-c", "core.attributesFile=/dev/null", "-C", folder.path]
        // Attributes come from the empty tree, so no `.gitattributes` in a repository found on disk can name
        // a clean filter for `git status` to run.
        let environment = ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
                           "GIT_CONFIG_NOSYSTEM": "1",
                           "GIT_ATTR_SOURCE": "4b825dc642cb6eb9a060e54bf8d69288fbee4904"]
        guard let result = try? await ProcessCommand.run(git, arguments: fixed + arguments, environment: environment,
                                                         timeout: timeout), result.status == 0 else { return nil }
        return String(decoding: result.data, as: UTF8.self)
    }

    /// Uncommitted changes, and commits only this worktree's HEAD holds. nil when either question fails.
    func status(of worktree: URL, branch: String?) async -> AgentWorktree.Status? {
        guard let changes = await run(["status", "--porcelain"], in: worktree, timeout: 20) else { return nil }
        // Everything reachable from HEAD that no other branch, remote branch or tag reaches.
        var arguments = ["rev-list", "--count", "HEAD", "--not"]
        if let branch { arguments.append("--exclude=\(branch)") }
        arguments += ["--branches", "--remotes", "--tags"]
        guard let counted = await run(arguments, in: worktree),
              let unmerged = Int(counted.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return AgentWorktree.Status(changes: changes.split(separator: "\n").count, unmerged: unmerged)
    }

    // MARK: Scan

    func worktrees() async -> [AgentWorktree] {
        var pending: [AgentWorktree] = []
        var locks: [String: String] = [:]
        var unlisted = Set<String>()
        var seen = Set<String>()
        for repository in repositories() {
            guard let output = await run(["worktree", "list", "--porcelain"], in: repository, timeout: 5) else { continue }
            // The first record is the repository's own working tree, as git spells its path.
            let records = Self.parseWorktreeList(output)
            let main = records.first?.path ?? repository.path
            for listed in records.dropFirst() where !listed.isBare && !listed.isPrunable {
                let path = URL(fileURLWithPath: listed.path)
                guard pending.count < worktreeLimit, let agent = Self.agent(forWorktreeAt: listed.path, repository: main, home: home.path),
                      AISpaceScanner.kind(of: path) == .directory, seen.insert(listed.path).inserted else { continue }
                pending.append(AgentWorktree(path: path, repository: repository, agent: agent, branch: listed.branch))
                locks[listed.path] = listed.locked
            }
        }
        // A worktree in a shared folder whose repository is gone or no longer lists it: shown, never offered.
        for folder in sharedWorktreeFolders() where seen.insert(folder.path).inserted {
            let repository = Self.gitFile(in: folder).map { URL(fileURLWithPath: $0.repository) } ?? folder
            guard let agent = Self.agent(forWorktreeAt: folder.path, repository: repository.path, home: home.path) else { continue }
            pending.append(AgentWorktree(path: folder, repository: repository, agent: agent))
            unlisted.insert(folder.path)
        }

        var inspected: [AgentWorktree] = []
        await withTaskGroup(of: AgentWorktree.self) { group in
            var next = 0
            func startNext() {
                guard next < pending.count else { return }
                let worktree = pending[next]
                let lock = locks[worktree.path.path]
                let isListed = !unlisted.contains(worktree.path.path)
                next += 1
                group.addTask { await inspect(worktree, lock: lock, isListed: isListed) }
            }
            for _ in 0..<4 { startNext() }
            for await worktree in group {
                inspected.append(worktree)
                startNext()
            }
        }
        return inspected.sorted { $0.path.path < $1.path.path }
    }

    private func inspect(_ pending: AgentWorktree, lock: String?, isListed: Bool) async -> AgentWorktree {
        var worktree = pending
        let path = worktree.path.path
        worktree.inUse = !knowsProcesses || workingDirectories.contains { $0 == path || $0.hasPrefix(path + "/") }
        if let lock, let pid = Self.lockingProcess(lock), AgentLeftovers.isAlive(pid) { worktree.inUse = true }
        // Unlisted worktrees keep a nil status: git does not know them, so nothing about them is confirmed.
        if isListed { worktree.status = await status(of: worktree.path, branch: worktree.branch) }
        let measured = AISpaceScanner.measure(worktree.path)
        worktree.size = measured.bytes
        worktree.itemCount = measured.items
        worktree.modified = measured.newest
        // A commit or checkout touches the worktree's files in the repository, not necessarily the folder.
        if let administration = Self.gitFile(in: worktree.path)?.administration {
            for name in ["HEAD", "index", "logs/HEAD"] {
                let file = URL(fileURLWithPath: administration).appendingPathComponent(name)
                worktree.modified = AISpaceScanner.later(worktree.modified, AISpaceScanner.measure(file).newest)
            }
        }
        return worktree
    }

    /// The page's source for the worktrees found; nil when there are none.
    func entry() async -> AISpaceEntry? {
        let found = await worktrees()
        guard !found.isEmpty else { return nil }
        AgentWorktreeRegistry.shared.remember(found)
        let leaves = found.map(leaf)
        return AISpaceEntry(id: Self.entryID, kind: .worktrees, name: "工作树", symbol: "arrow.triangle.branch",
                            path: Self.commonFolder(of: found.map(\.path)) ?? home, running: false,
                            size: leaves.reduce(0) { $0 + $1.size }, leaves: AISpaceScanner.ordered(leaves))
    }

    /// The source as the page scans it: with the installed git and the working folders of what runs now.
    static func entry(home: URL, now: Date) async -> AISpaceEntry? {
        guard let git = locateGit() else { return nil }
        let folders = Set(await AgentLeftovers.workingDirectories().values)
        return await AgentWorktreeScanner(home: home, now: now, git: git, workingDirectories: folders,
                                          knowsProcesses: !folders.isEmpty).entry()
    }

    func leaf(_ worktree: AgentWorktree) -> AISpaceLeaf {
        let reasons = worktree.reasons(cutoff: cutoff)
        let removable = reasons.isEmpty
        var detail = [worktree.agent]
        if let modified = worktree.modified {
            detail.append("\(AgentLeftovers.durationText(now.timeIntervalSince(modified)))前修改")
        }
        var unit = AISpaceUnit(url: worktree.path, size: worktree.size, itemCount: max(1, worktree.itemCount),
                               modified: worktree.modified)
        // Checked against the 24-hour window again right before removal, like sessions.
        unit.guardsRecent = true
        return AISpaceLeaf(
            id: "worktrees:\(worktree.path.path)",
            title: "\(worktree.repository.lastPathComponent) · \(worktree.branch ?? "分离的 HEAD")",
            detail: (detail + reasons).joined(separator: " · "), path: worktree.path,
            safety: removable ? .optional : .protected, size: worktree.size, removableSize: removable ? worktree.size : 0,
            modified: worktree.modified, units: removable ? [unit] : [],
            note: removable
                ? "没有未提交的改动，也没有只在这里的提交。移除后分支仍留在仓库里，Clero 会让 git 清掉这个工作树的登记。"
                : "Clero 不会清理这个工作树：\(reasons.joined(separator: "，"))。确认不需要后，可以在仓库里运行 git worktree remove。",
            owner: Self.entryID, runSafe: true)
    }

    static func commonFolder(of paths: [URL]) -> URL? {
        guard var common = paths.first?.deletingLastPathComponent().pathComponents else { return nil }
        for path in paths.dropFirst() {
            let components = path.deletingLastPathComponent().pathComponents
            common = Array(zip(common, components).prefix { $0 == $1 }.map(\.0))
        }
        return common.isEmpty ? nil : URL(fileURLWithPath: NSString.path(withComponents: common))
    }

    // MARK: After removal

    /// Has git forget the worktrees whose folders were removed: a locked one is unlocked first (prune skips
    /// locked worktrees), then `git worktree prune` drops every record in that repository whose folder is gone.
    func prune(removed: [(path: URL, repository: URL)]) async {
        var repositories: [URL] = []
        for (path, repository) in removed where AISpaceScanner.kind(of: path) == nil {
            _ = await run(["worktree", "unlock", path.path], in: repository)
            if !repositories.contains(repository) { repositories.append(repository) }
        }
        for repository in repositories { _ = await run(["worktree", "prune"], in: repository) }
    }

    /// Called after a removal batch with the paths it removed.
    static func didRemove(_ paths: Set<String>) {
        let removed = AgentWorktreeRegistry.shared.worktrees(at: paths)
        guard !removed.isEmpty, let git = locateGit() else { return }
        let scanner = AgentWorktreeScanner(home: FileManager.default.homeDirectoryForCurrentUser, git: git)
        Task.detached(priority: .utility) { await scanner.prune(removed: removed) }
    }
}

/// Which repository each listed worktree belongs to, so a removal can tell git about it afterwards.
final class AgentWorktreeRegistry: @unchecked Sendable {
    static let shared = AgentWorktreeRegistry()
    private let lock = NSLock()
    private var repositories: [String: URL] = [:]

    func remember(_ worktrees: [AgentWorktree]) {
        lock.lock()
        defer { lock.unlock() }
        repositories = Dictionary(worktrees.map { ($0.path.path, $0.repository) }, uniquingKeysWith: { first, _ in first })
    }

    func worktrees(at paths: Set<String>) -> [(path: URL, repository: URL)] {
        lock.lock()
        defer { lock.unlock() }
        return paths.sorted().compactMap { path in repositories[path].map { (URL(fileURLWithPath: path), $0) } }
    }
}
