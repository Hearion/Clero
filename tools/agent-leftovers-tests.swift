import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct AgentLeftoversTests {
    static func main() async {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try testListeners()
            try testProcessTable()
            try testWorkingDirectoriesAndJobs()
            try testServerNames()
            try testLeftoverDecision()
            try testWorktreeParsing()
            try await testWorktrees(in: root)
            print("agent-leftovers tests passed")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    // MARK: Parsing

    private static func testListeners() throws {
        let output = """
        p473
        f10
        n*:7000
        f11
        n*:7000
        p5173
        f20
        n127.0.0.1:5173
        f21
        n[::1]:5173
        f22
        n[::1]:24678
        p900
        f3
        nlocalhost:notaport
        """
        let ports = AgentLeftovers.parseListeners(output)
        try expect(ports[473] == [7000], "duplicate sockets of one port count once")
        try expect(ports[5173] == [5173, 24678], "IPv4 and IPv6 sockets merge, sorted: \(ports[5173] ?? [])")
        try expect(ports[900] == nil, "a name without a numeric port is ignored")
    }

    private static func testProcessTable() throws {
        try expect(AgentLeftovers.parseElapsed("02:14") == 134, "mm:ss")
        try expect(AgentLeftovers.parseElapsed("06:18:49") == TimeInterval(22_729), "hh:mm:ss")
        try expect(AgentLeftovers.parseElapsed("01-20:47:59") == TimeInterval(161_279), "dd-hh:mm:ss")
        try expect(AgentLeftovers.parseElapsed("x:10") == nil && AgentLeftovers.parseElapsed("10") == nil, "bad elapsed")

        let table = """
        10659 10658   501 ttys003  01-20:47:59  12464 /usr/local/bin/node /p/node_modules/.bin/vite --port 5173
          930   925   501 ??       05-06:44:35  94144 /Applications/Docker.app/Contents/MacOS/com.docker.backend services
        garbage line
        """
        let rows = AgentLeftovers.parseProcesses(table)
        try expect(rows.count == 2, "two rows parse, the garbage line does not")
        try expect(rows[0].terminal == "ttys003" && rows[0].parent == 10658 && rows[0].memory == 12464 * 1024,
                   "tty, parent and memory of the first row")
        try expect(rows[0].command == "/usr/local/bin/node /p/node_modules/.bin/vite --port 5173", "command keeps its spaces")
        try expect(rows[1].terminal == nil && rows[1].elapsed == TimeInterval(456_275),
                   "?? means no controlling terminal")
    }

    private static func testWorkingDirectoriesAndJobs() throws {
        let cwd = AgentLeftovers.parseWorkingDirectories("p10\nfcwd\nn/Users/me/project\np11\nfcwd\nn/\np12\nfcwd\n")
        try expect(cwd == [10: "/Users/me/project", 11: "/"], "cwd per process: \(cwd)")
        let jobs = AgentLeftovers.parseJobs("PID\tStatus\tLabel\n473\t0\tcom.apple.controlcenter\n-\t0\tcom.apple.idle\n75242\t0\tapplication.x\n")
        try expect(jobs == [473, 75242], "launchctl jobs: \(jobs)")
    }

    private static func testServerNames() throws {
        let home = "/Users/me"
        let cases: [(String, String?)] = [
            ("/Users/me/.nvm/versions/node/v22/bin/node /Users/me/app/node_modules/.bin/vite", "vite"),
            ("node /Users/me/app/node_modules/.bin/next dev", "next"),
            ("node server.js", "node server.js"),
            ("/opt/homebrew/bin/python3.12 -m http.server 8000", "python3.12 http.server"),
            ("python3 -m uvicorn main:app --reload", "uvicorn"),
            ("/usr/local/bin/bun run dev.ts", "bun dev.ts"),
            ("php -S localhost:8000", "php -S"),
            ("php artisan serve", "php artisan"),
            ("/var/folders/x/T/go-build123/b001/exe/api", "go run api"),
            ("vite --host", "vite"),
            // Not development servers, or not ours to judge.
            ("/opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16", nil),
            ("/usr/local/bin/redis-server 127.0.0.1:6379", nil),
            ("/Applications/Docker.app/Contents/MacOS/com.docker.backend services", nil),
            ("/Applications/WebStorm.app/Contents/MacOS/webstorm", nil),
            ("/usr/libexec/rapportd", nil),
            ("node /Users/me/.npm/_npx/abc/node_modules/.bin/some-mcp-server", nil),
            ("node /Users/me/.vscode/extensions/x/server.js", nil),
            ("/Users/me/.claude/local/node /Users/me/.claude/local/cli.js", nil),
            ("node /usr/local/lib/node_modules/typescript/lib/tsserver.js", nil),
            ("node /usr/local/lib/node_modules/pm2/lib/Daemon.js", nil),
            ("/usr/bin/ruby /Users/me/bin/backup", "backup"),
        ]
        for (command, expected) in cases {
            let name = AgentLeftovers.serverName(for: command, home: home)
            try expect(name == expected, "serverName(\(command)) = \(name ?? "nil"), expected \(expected ?? "nil")")
        }
    }

    private static func row(_ pid: Int32, _ parent: Int32, user: UInt32 = 501, tty: String? = nil,
                            hours: Double = 5, _ command: String) -> AgentLeftovers.ProcessRow {
        AgentLeftovers.ProcessRow(pid: pid, parent: parent, user: user, terminal: tty, elapsed: hours * 3600,
                                  memory: 50 << 20, command: command)
    }

    private static func testLeftoverDecision() throws {
        let vite = "/usr/local/bin/node /Users/me/app/node_modules/.bin/vite"
        let rows = [
            row(1, 0, user: 0, "/sbin/launchd"),
            row(100, 1, vite),                                              // orphaned: listed
            row(101, 1, tty: "ttys001", vite),                              // in a terminal tab
            row(102, 1, hours: 0.2, vite),                                  // started minutes ago
            row(103, 1, user: 502, vite),                                   // another user's
            row(200, 1, "/Applications/iTerm.app/Contents/MacOS/iTerm2"),
            row(201, 200, "/bin/zsh -l"),
            row(104, 201, vite),                                            // under an app
            row(300, 1, "tmux new -s dev"),
            row(105, 300, vite),                                            // under a multiplexer
            row(106, 1, vite),                                              // a launchd job (login item)
            row(107, 1, "/opt/homebrew/opt/postgresql@16/bin/postgres -D /x"),  // a database
            row(108, 999, vite),                                            // parent not listed
            row(400, 1, "/bin/sh -c npm run dev"),
            row(109, 400, "node /Users/me/site/node_modules/.bin/next dev"),  // shell wrapper left over too
            row(110, 1, vite),                                              // Clero itself
            row(111, 1, vite),                                              // not listening
        ]
        let listeners: [Int32: [Int]] = [100: [5173], 101: [5174], 102: [5175], 103: [5176], 104: [5177], 105: [5178],
                                         106: [5179], 107: [5432], 108: [5180], 109: [3000, 3001], 110: [5181]]
        let found = AgentLeftovers.leftovers(listeners: listeners, processes: rows, jobs: [106, 200],
                                             directories: [100: "/Users/me/app"], user: 501, own: 110, home: "/Users/me")
        try expect(found.map(\.pid) == [100, 109], "leftover pids: \(found.map(\.pid))")
        try expect(found[0].title == "vite · 端口 5173" && found[0].directory == "/Users/me/app", "title and folder: \(found[0].title)")
        try expect(found[1].title == "next · 端口 3000、3001", "several ports: \(found[1].title)")

        // A pid that now runs something else is not ended.
        let later = [AgentLeftoverProcess(pid: 100, name: "x", ports: [], elapsed: 1, memory: 0, command: "other"),
                     found[1]]
        try expect(AgentLeftovers.stillLeftover(found, in: later).map(\.pid) == [109], "stillLeftover matches the command")

        try expect(AgentLeftovers.durationText(30) == "不到 1 分钟", "duration under a minute")
        try expect(AgentLeftovers.durationText(5 * 60) == "5 分钟", "duration minutes")
        try expect(AgentLeftovers.durationText(5 * 3600) == "5 小时", "duration hours")
        try expect(AgentLeftovers.durationText(3 * 86_400) == "3 天", "duration days")
    }

    // MARK: Worktrees

    private static func testWorktreeParsing() throws {
        let listed = AgentWorktreeScanner.parseWorktreeList("""
        worktree /r
        HEAD abc
        branch refs/heads/main

        worktree /r/.claude/worktrees/a
        HEAD abc
        branch refs/heads/feature/a
        locked claude agent agent-a (pid 4242 start 1)

        worktree /h/.codex/worktrees/e7ae/r
        HEAD abc
        detached
        prunable gitdir file points to non-existent location
        """)
        try expect(listed.count == 3 && listed[1].branch == "feature/a" && listed[2].branch == nil, "worktree list records")
        try expect(listed[1].locked == "claude agent agent-a (pid 4242 start 1)" && listed[2].isPrunable, "locked and prunable")
        try expect(AgentWorktreeScanner.lockingProcess(listed[1].locked ?? "") == 4242, "pid from lock reason")
        try expect(AgentWorktreeScanner.agent(forWorktreeAt: "/h/.codex/worktrees/e7ae/r", repository: "/r", home: "/h") == "Codex", "codex folder")
        try expect(AgentWorktreeScanner.agent(forWorktreeAt: "/r/.claude/worktrees/a", repository: "/r", home: "/h") == "Claude Code", "claude folder")
        try expect(AgentWorktreeScanner.agent(forWorktreeAt: "/r-feature", repository: "/r", home: "/h") == nil, "a user's own worktree")
        try expect(AgentWorktreeScanner.agent(forWorktreeAt: "/w/.claude/worktrees/x/src/r-feature", repository: "/w/.claude/worktrees/x/src/r",
                                              home: "/h") == nil, "an agent folder further up the path does not count")
        let parsed = AgentWorktreeScanner.repository(fromGitFile: "gitdir: /src/r/.git/worktrees/a\n")
        try expect(parsed?.repository == "/src/r" && parsed?.administration == "/src/r/.git/worktrees/a", ".git file")
    }

    private static func testWorktrees(in root: URL) async throws {
        guard let git = AgentWorktreeScanner.locateGit() else { throw TestFailure(message: "no git installed") }
        let home = root.appendingPathComponent("home")
        let repository = root.appendingPathComponent("src/shop")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        func run(_ arguments: [String], in folder: URL) throws {
            let command = Process()
            command.executableURL = git
            command.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false",
                                 "-c", "core.hooksPath=/dev/null", "-c", "init.defaultBranch=main", "-C", folder.path] + arguments
            command.standardOutput = FileHandle.nullDevice
            command.standardError = FileHandle.nullDevice
            try command.run()
            command.waitUntilExit()
            guard command.terminationStatus == 0 else { throw TestFailure(message: "git \(arguments.joined(separator: " ")) failed") }
        }
        try run(["init", "-q"], in: repository)
        try Data("hello\n".utf8).write(to: repository.appendingPathComponent("README"))
        try run(["add", "README"], in: repository)
        try run(["commit", "-q", "-m", "first"], in: repository)

        let folder = repository.appendingPathComponent(".claude/worktrees")
        let clean = folder.appendingPathComponent("clean"), dirty = folder.appendingPathComponent("dirty")
        let ahead = folder.appendingPathComponent("ahead"), busy = folder.appendingPathComponent("busy")
        let codex = home.appendingPathComponent(".codex/worktrees/e7ae/shop")
        let mine = root.appendingPathComponent("src/shop-mine")
        try run(["worktree", "add", "-q", "-b", "agent-clean", clean.path], in: repository)
        try run(["worktree", "add", "-q", "-b", "agent-dirty", dirty.path], in: repository)
        try run(["worktree", "add", "-q", "-b", "agent-ahead", ahead.path], in: repository)
        try run(["worktree", "add", "-q", "-b", "agent-busy", busy.path], in: repository)
        try run(["worktree", "add", "-q", "--detach", codex.path], in: repository)
        try run(["worktree", "add", "-q", "-b", "mine", mine.path], in: repository)
        try Data("edit\n".utf8).write(to: dirty.appendingPathComponent("README"))
        try Data("new\n".utf8).write(to: ahead.appendingPathComponent("NEW"))
        try run(["add", "NEW"], in: ahead)
        try run(["commit", "-q", "-m", "only here"], in: ahead)
        // A Codex folder whose repository is gone: listed, never offered.
        let stray = home.appendingPathComponent(".codex/worktrees/ff00/gone")
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try Data("gitdir: \(root.path)/src/gone/.git/worktrees/gone\n".utf8).write(to: stray.appendingPathComponent(".git"))
        // Claude Code's session names the repository, from a folder inside it.
        let session = home.appendingPathComponent(".claude/projects/-src-shop/s.jsonl")
        try FileManager.default.createDirectory(at: session.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"type\":\"summary\"}\n{\"cwd\":\"\(repository.path)/sub\"}\n".utf8).write(to: session)
        try FileManager.default.createDirectory(at: repository.appendingPathComponent("sub"), withIntermediateDirectories: true)

        // Two days on, nothing counts as recent.
        let later = Date().addingTimeInterval(2 * 86_400)
        let scanner = AgentWorktreeScanner(home: home, now: later, git: git, workingDirectories: [busy.path + "/src"])
        let found = await scanner.worktrees()
        func named(_ url: URL) throws -> AgentWorktree {
            guard let worktree = found.first(where: { $0.path.standardizedFileURL.path == url.standardizedFileURL.path })
            else { throw TestFailure(message: "\(url.path) not found among \(found.map(\.path.path))") }
            return worktree
        }
        try expect(found.count == 6, "five agent worktrees and the stray folder, not the user's own: \(found.map(\.path.lastPathComponent))")
        try expect(!found.contains { $0.path.lastPathComponent == "shop-mine" }, "a worktree outside agent folders is left out")

        let cleanTree = try named(clean)
        try expect(cleanTree.branch == "agent-clean" && cleanTree.status == .init(changes: 0, unmerged: 0), "clean status")
        try expect(cleanTree.safety(cutoff: scanner.cutoff) == .optional, "a clean worktree is optional")
        let cleanLeaf = scanner.leaf(cleanTree)
        try expect(cleanLeaf.isSelectable && cleanLeaf.units.count == 1 && cleanLeaf.title == "shop · agent-clean",
                   "the clean leaf can be checked: \(cleanLeaf.title)")
        try expect(cleanLeaf.units[0].guardsRecent && cleanLeaf.runSafe, "checked for recency again before removal")

        let dirtyTree = try named(dirty)
        try expect(dirtyTree.status?.changes == 1 && dirtyTree.safety(cutoff: scanner.cutoff) == .protected, "dirty is protected")
        let dirtyLeaf = scanner.leaf(dirtyTree)
        try expect(!dirtyLeaf.isSelectable && dirtyLeaf.units.isEmpty && dirtyLeaf.note.contains("未提交的改动"),
                   "dirty leaf has no checkbox: \(dirtyLeaf.note)")

        let aheadTree = try named(ahead)
        try expect(aheadTree.status == .init(changes: 0, unmerged: 1), "one unmerged commit: \(String(describing: aheadTree.status))")
        try expect(!scanner.leaf(aheadTree).isSelectable && scanner.leaf(aheadTree).note.contains("有 1 个未合并的提交"),
                   "ahead leaf explains why it stays")

        let busyTree = try named(busy)
        try expect(busyTree.inUse && !scanner.leaf(busyTree).isSelectable, "a process working inside keeps it")

        let codexTree = try named(codex)
        try expect(codexTree.agent == "Codex" && codexTree.branch == nil && scanner.leaf(codexTree).isSelectable,
                   "a clean detached Codex worktree is optional")
        try expect(scanner.leaf(codexTree).title == "shop · 分离的 HEAD", "detached title")

        let strayTree = try named(stray)
        try expect(strayTree.status == nil && !scanner.leaf(strayTree).isSelectable, "an unknown folder is never offered")

        // Now: everything was just written, so nothing is offered.
        let today = AgentWorktreeScanner(home: home, now: Date(), git: git)
        let recent = try named(clean)
        try expect(recent.reasons(cutoff: today.cutoff).contains("最近 24 小时内有改动"), "recent change keeps it")
        // Without the process list, every worktree counts as in use.
        let blind = AgentWorktreeScanner(home: home, now: later, git: git, knowsProcesses: false)
        try expect(await blind.worktrees().allSatisfy { !blind.leaf($0).isSelectable }, "blind scan offers nothing")

        // The page's source: only the clean ones are selectable, so "select safe" and plans never reach the rest.
        guard let entry = await scanner.entry() else { throw TestFailure(message: "no worktree entry") }
        try expect(entry.kind == .worktrees && entry.selectableLeaves.count == 2, "two selectable leaves: \(entry.selectableLeaves.map(\.title))")
        try expect(entry.selectableLeaves.allSatisfy { $0.safety == .optional }, "selectable worktrees are optional, never safe")

        // After the folder goes, git forgets it.
        try FileManager.default.removeItem(at: clean)
        await scanner.prune(removed: [(clean, repository)])
        let listed = await scanner.run(["worktree", "list", "--porcelain"], in: repository) ?? ""
        try expect(!listed.contains("/clean\n") && listed.contains("/dirty\n"), "prune drops the removed worktree only")
        let remaining = await scanner.worktrees()
        try expect(remaining.count == 5, "five left after removal: \(remaining.map(\.path.lastPathComponent))")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
}
