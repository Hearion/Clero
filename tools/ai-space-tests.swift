import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct AISpaceTests {
    static func main() {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let now = Date()
            try makeFixture(in: root, now: now)
            try testClaude(in: root, now: now)
            try testCodex(in: root, now: now)
            try testOllama(in: root, now: now)
            try testCaches(in: root, now: now)
            try testProcessMatcher()
            try testDiscovery(in: root, now: now)
            try testAntigravity(in: root, now: now)
            try testPrograms()
            print("ai-space tests passed")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    // MARK: Fixture

    private static func makeFixture(in home: URL, now: Date) throws {
        let old = now.addingTimeInterval(-3 * 24 * 60 * 60)
        // Claude Code
        try write(home, ".claude/debug/a.log", bytes: 8192, date: old)
        try write(home, ".claude/debug/b.log", bytes: 8192, date: old)
        try FileManager.default.linkItem(at: home.appendingPathComponent(".claude/debug/b.log"),
                                         to: home.appendingPathComponent(".claude/debug/c.log"))
        try write(home, ".claude/settings.json", bytes: 100, date: old)
        try write(home, ".claude/plugins/p/plugin.json", bytes: 100, date: old)
        try write(home, ".claude/mystery/thing.bin", bytes: 4096, date: old)
        let project = ".claude/projects/-tmp-gone-project"
        try write(home, "\(project)/old.jsonl", contents: "{\"type\":\"summary\"}\n{\"cwd\":\"/tmp/clero-gone-project-\(UUID().uuidString)\"}\n", date: old)
        try write(home, "\(project)/old/subagents/a.jsonl", bytes: 4096, date: old)
        try write(home, "\(project)/new.jsonl", bytes: 4096, date: now)
        try write(home, "\(project)/memory/MEMORY.md", bytes: 100, date: old)
        // Codex
        try write(home, ".codex/sessions/2026/10/01/rollout-a.jsonl", bytes: 4096, date: old)
        try write(home, ".codex/sessions/2026/12/06/rollout-b.jsonl", bytes: 4096, date: now)
        try write(home, ".codex/sessions/2026/10/02/rollout-c.jsonl.zst", bytes: 4096, date: old)
        // Antigravity in ~/.gemini, none of Gemini CLI's own.
        try write(home, ".gemini/antigravity/conversations/old-chat.db", bytes: 4096, date: old)
        try write(home, ".gemini/antigravity/conversations/old-chat.db-wal", bytes: 4096, date: old)
        try write(home, ".gemini/antigravity/brain/old-chat/plan.md", bytes: 4096, date: old)
        try write(home, ".gemini/antigravity/conversations/new-chat.db", bytes: 4096, date: now)
        try write(home, ".gemini/antigravity/cache/marketplaces/index.json", bytes: 4096, date: old)
        try write(home, ".gemini/antigravity/mystery.bin", bytes: 4096, date: old)
        try write(home, ".codex/plugins/cache/x/data", bytes: 8192, date: old)
        try write(home, ".codex/plugins/p/plugin.json", bytes: 100, date: old)
        try write(home, ".codex/logs_2.sqlite", bytes: 4096, date: old)
        try write(home, ".codex/logs_2.sqlite-wal", bytes: 4096, date: old)
        try write(home, ".codex/auth.json", bytes: 100, date: old)
        try write(home, ".codex/packages/app-server-daemon/releases/v1/bin", bytes: 16384, date: old)
        try write(home, ".codex/packages/app-server-daemon/releases/v2/bin", bytes: 16384, date: old)
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".codex/packages/app-server-daemon/current").path,
                                                   withDestinationPath: "releases/v2")
        // Ollama: llama and qwen share blob B.
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
        try write(home, ".ollama/models/manifests/registry.ollama.ai/library/llama/latest",
                  contents: manifest(config: a, layers: [b]), date: old)
        try write(home, ".ollama/models/manifests/registry.ollama.ai/library/qwen/7b",
                  contents: manifest(config: c, layers: [b]), date: old)
        for blob in [a, b, c] { try write(home, ".ollama/models/blobs/sha256-\(blob)", bytes: 16384, date: old) }
        // A developer cache.
        try write(home, "Library/Caches/pip/http/one", bytes: 8192, date: old)
        try write(home, "Library/Caches/pip/http/two", bytes: 8192, date: old)
        try write(home, "Library/Caches/pip/selfcheck.json", bytes: 100, date: old)
    }

    private static func manifest(config: String, layers: [String]) -> String {
        let layerJSON = layers.map { "{\"digest\":\"sha256:\($0)\"}" }.joined(separator: ",")
        return "{\"config\":{\"digest\":\"sha256:\(config)\"},\"layers\":[\(layerJSON)]}"
    }

    private static func write(_ home: URL, _ path: String, bytes: Int = 0, contents: String? = nil, date: Date) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = contents.map { Data($0.utf8) } ?? Data(repeating: 0x41, count: bytes)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: Tests

    private static func testClaude(in home: URL, now: Date) throws {
        let claude = try require(AISpaceScanner(home: home, now: now).scan().tools.first { $0.id == "claude" }, "Claude Code is found")
        let leaves = Dictionary(uniqueKeysWithValues: claude.leaves.map { ($0.id, $0) })

        let debug = try require(leaves["claude.debug"], "debug logs are listed")
        try expect(debug.safety == .safe && debug.isSelectable, "debug logs are safe and selectable")
        try expect(debug.size == 16384, "a hard-linked log counts once (got \(debug.size))")
        try expect(debug.units.count == 3, "a folder part is removed entry by entry")

        try expect(leaves["claude.settings"]?.safety == .protected, "settings are protected")
        try expect(leaves["claude.settings"]?.isSelectable == false, "protected parts are never selectable")
        let unknown = try require(leaves["unknown:claude:mystery"], "an unlisted folder shows as unknown")
        try expect(!unknown.isSelectable, "unknown parts are never selectable")
        try expect(leaves["unknown:claude:projects"] == nil, "known folders are not unknown")

        let sessions = try require(leaves["claude.sessions"], "sessions are listed")
        let group = try require(sessions.children.first, "sessions are grouped by project")
        let removed = Set(group.units.map(\.url.lastPathComponent))
        try expect(removed == ["old.jsonl", "old"], "an old session and its subagent folder are offered (got \(removed))")
        try expect(group.units.allSatisfy(\.guardsRecent), "session units are checked again before removal")
        try expect(group.detail?.contains("1 个最近 24 小时内的会保留") == true, "the recent session is kept")
        try expect(group.detail?.contains("项目文件夹已不存在") == true, "a gone project is marked")
        try expect(group.title.hasPrefix("/tmp/clero-gone-project-"), "the group is named after the session's cwd")

        let running = try require(AISpaceScanner(home: home, now: now, running: ["claude"]).scan().tools.first { $0.id == "claude" },
                                  "Claude Code is found while running")
        let runningLeaves = Dictionary(uniqueKeysWithValues: running.leaves.map { ($0.id, $0) })
        try expect(running.running, "the tool is marked as running")
        try expect(runningLeaves["claude.debug"]?.isSelectable == true, "a running tool's logs stay selectable")
        try expect(runningLeaves["claude.debug"]?.quitsProgram == "Claude Code", "and say the tool will be quit first")
        try expect(runningLeaves["claude.sessions"]?.children.first?.quitsProgram == nil, "old sessions need no quit")
        try expect(runningLeaves["claude.sessions"]?.children.first?.isSelectable == true, "old sessions stay selectable while it runs")
    }

    private static func testCodex(in home: URL, now: Date) throws {
        let codex = try require(AISpaceScanner(home: home, now: now).scan().tools.first { $0.id == "codex" }, "Codex is found")
        let leaves = Dictionary(uniqueKeysWithValues: codex.leaves.map { ($0.id, $0) })

        let sessions = try require(leaves["codex.sessions"], "sessions are listed")
        let october = try require(sessions.children.first { $0.id == "codex.sessions:2026-10" }, "October is a group")
        try expect(october.units.count == 2 && october.isSelectable, "an old month is offered")
        try expect(october.detail?.hasPrefix("2 个会话") == true, "compressed session logs count as sessions (got \(october.detail ?? ""))")
        let december = try require(sessions.children.first { $0.id == "codex.sessions:2026-12" }, "December is a group")
        try expect(december.units.isEmpty && !december.isSelectable, "a session from the last 24 hours is never offered")

        let cache = try require(leaves["codex.pluginCache"], "the plugin cache is listed")
        try expect(cache.size == 8192, "the nested plugin cache is measured on its own")
        try expect(leaves["codex.plugins"]?.size == 4096, "the parent plugins folder leaves out its nested cache")

        let logs = try require(leaves["codex.logs"], "log databases match their glob")
        try expect(logs.units.count == 2, "both log files are offered")

        let releases = try require(leaves["codex.oldReleases"], "old releases are listed")
        try expect(releases.units.map(\.url.lastPathComponent) == ["v1"], "the current release is kept")
        try expect(leaves["unknown:codex:packages"] == nil, "the release link is not unknown")
    }

    private static func testOllama(in home: URL, now: Date) throws {
        let ollama = try require(AISpaceScanner(home: home, now: now).scan().models.first { $0.id == "ollama" }, "Ollama is found")
        let llama = try require(ollama.leaves.first { $0.title == "llama:latest" }, "models are named like ollama list")
        let names = Set(llama.units.map(\.url.lastPathComponent))
        try expect(names.contains("latest"), "the manifest is removed")
        try expect(names.contains("sha256-" + String(repeating: "a", count: 64)), "a blob only this model uses is removed")
        try expect(!names.contains("sha256-" + String(repeating: "b", count: 64)), "a shared blob stays")
        try expect(llama.detail?.contains("共用") == true, "the shared size is reported")
        try expect(llama.safety == .optional && llama.safety.forcesTrash, "models go to the Trash")
    }

    private static func testCaches(in home: URL, now: Date) throws {
        let pip = try require(AISpaceScanner(home: home, now: now).scan().caches.first { $0.id == "dev.pip" }, "pip's cache is found")
        let leaf = try require(pip.leaves.first, "the cache folder is listed")
        try expect(Set(leaf.units.map(\.url.lastPathComponent)) == ["http", "selfcheck.json"], "the folder's entries are offered, not the folder")
        try expect(!leaf.safety.forcesTrash, "caches follow the removal setting")
        let blocked = try require(AISpaceScanner(home: home, now: now, running: ["dev.pip"]).scan().caches.first { $0.id == "dev.pip" },
                                  "pip's cache is found while pip runs")
        try expect(blocked.leaves.first?.isSelectable == true && blocked.leaves.first?.quitsProgram == "pip",
                   "a running tool's cache is selectable and marked for a quit")
    }

    private static func testProcessMatcher() throws {
        let owners = AIProcessMatcher.allOwners
        let output = "/usr/local/bin/claude --resume\n/Applications/Xcode.app/Contents/MacOS/Xcode\n/bin/zsh\n"
        let running = AIProcessMatcher.running(owners, in: output)
        try expect(running.contains("claude") && running.contains("dev.xcode"), "listed processes are recognized (got \(running))")
        try expect(!running.contains("codex"), "other tools are not running")
        try expect(!AIProcessMatcher.running(owners, in: "/Users/me/.claude/hooks/run.sh\n").contains("claude"),
                   "a path inside ~/.claude is not the tool")
        let unknown = AIProcessMatcher.running(owners, in: nil)
        try expect(unknown.contains("claude") && unknown.contains("dev.pip") == false,
                   "when ps fails every tool with processes counts as running")
    }

    private static func testAntigravity(in home: URL, now: Date) throws {
        let tool = try require(AISpaceScanner(home: home, now: now).scan().tools.first { $0.id == "antigravity" }, "Antigravity is found")
        let leaves = Dictionary(uniqueKeysWithValues: tool.leaves.map { ($0.id, $0) })
        let sessions = try require(leaves["antigravity.conversations"], "conversations are listed")
        let units = Set(sessions.children.flatMap(\.units).map(\.url.lastPathComponent))
        try expect(units == ["old-chat.db", "old-chat.db-wal", "old-chat"], "an old conversation goes with its brain folder (got \(units))")
        try expect(sessions.size >= 4 * 4096, "the conversation size includes its brain folder")
        try expect(leaves["antigravity.brain"] == nil, "brain has no row of its own")
        try expect(leaves["unknown:antigravity:brain"] == nil, "brain is not unknown")
        try expect(leaves["unknown:antigravity:mystery.bin"] != nil, "an unlisted file is unknown")
        try expect(leaves["antigravity.cache"]?.isSelectable == true, "the cache is offered")
    }

    private static func testPrograms() throws {
        let output = """
          101 /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex app-server --x
          102 /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex exec-server
          201 /Users/me/.local/bin/claude --resume
          202 node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js
          203 /Users/me/Library/Application Support/Claude/claude-code/2.1/x/claude.app/Contents/MacOS/claude --verbose
          300 /Applications/Clero.app/Contents/MacOS/Clero /claude x
          400 /bin/zsh
        """
        let programs = AISpaceQuit.programs(for: ["codex", "claude"], in: output, own: 999, ownBundle: "/Applications/Clero.app")
        try expect(programs.count == 2, "processes group by app and by tool (got \(programs.map(\.id)))")
        let app = try require(programs.first { $0.appURL != nil }, "the app is found")
        try expect(app.name == "ChatGPT" && app.pids == [101, 102], "a tool inside an app quits with the outermost app")
        let cli = try require(programs.first { $0.appURL == nil }, "the command-line tool is found")
        try expect(cli.pids == [201, 202, 203] && cli.summary.contains("3 个进程") && cli.name == "Claude Code", "command-line processes are listed; Clero's own never")
    }

    private static func testDiscovery(in home: URL, now: Date) throws {
        let scanner = AISpaceScanner(home: home, now: now)
        let sources = scanner.discover()
        let ids = sources.map(\.id)
        try expect(ids == ["claude", "codex", "antigravity", "ollama", "dev.pip"],
                   "discovery lists what exists in catalog order, and no Gemini CLI for Antigravity's folder (got \(ids))")
        try expect(sources.allSatisfy { !$0.placeholder.isMeasured && $0.placeholder.size == 0 }, "placeholders carry no sizes")
        let measured = sources.compactMap(scanner.measure).map(\.id)
        try expect(measured == scanner.scan().entries.map(\.id), "measuring the sources one by one matches a full scan")
    }

    // MARK: Helpers

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw TestFailure(message: message) }
        return value
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw TestFailure(message: message) }
    }
}
