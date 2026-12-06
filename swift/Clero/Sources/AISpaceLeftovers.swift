import Darwin
import Foundation

// What AI coding agents leave running: development servers that still listen on a local port after the terminal
// or agent that started them is gone. Everything here reads `lsof`, `ps` and `launchctl` output; the parsing and
// the decision are pure functions, so the tests feed them text.

/// A development server nothing holds any more.
struct AgentLeftoverProcess: Identifiable, Hashable, Sendable {
    let pid: Int32
    /// What runs, from the command line: "vite", "next", "python http.server".
    let name: String
    let ports: [Int]
    /// The folder the process works in.
    var directory: String?
    /// Seconds since it started.
    let elapsed: TimeInterval
    /// Resident memory in bytes.
    let memory: Int64
    let command: String

    var id: Int32 { pid }

    var title: String {
        ports.isEmpty ? name : "\(name) · 端口 \(ports.map(String.init).joined(separator: "、"))"
    }
}

/// What the page knows about leftover processes; kept by `AISpaceStore`.
struct AgentLeftoverState: Sendable {
    static let entryID = "leftovers.processes"

    var processes: [AgentLeftoverProcess] = []
    var selection = Set<Int32>()
    /// True while the selected processes were asked to end and Clero waits for them.
    var ending = false
    /// Processes that ignored the request to end; the page asks whether to force them.
    var stubborn: [AgentLeftoverProcess] = []
    var message: String?

    var selected: [AgentLeftoverProcess] { processes.filter { selection.contains($0.pid) } }

    /// The row the source list shows for the processes; nothing when there are none.
    func entries(home: URL) -> [AISpaceEntry] {
        guard !processes.isEmpty else { return [] }
        return [AISpaceEntry(id: Self.entryID, kind: .processes, name: "遗留进程", symbol: "bolt.horizontal", path: home,
                             running: false, size: 0, leaves: [])]
    }
}

enum AgentLeftovers {
    /// A server younger than this may still be in use by whoever started it.
    static let minimumAge: TimeInterval = 60 * 60

    struct ProcessRow: Hashable, Sendable {
        let pid: Int32
        let parent: Int32
        let user: UInt32
        /// The controlling terminal; nil when the process has none.
        let terminal: String?
        let elapsed: TimeInterval
        /// Resident memory in bytes.
        let memory: Int64
        let command: String
    }

    // MARK: Parsing

    /// Listening TCP ports by process, from `lsof -nP -iTCP -sTCP:LISTEN -F pn`: a `p<pid>` line starts a
    /// process, each `n<address>:<port>` line is one socket.
    static func parseListeners(_ output: String) -> [Int32: [Int]] {
        var ports: [Int32: Set<Int>] = [:]
        var current: Int32?
        for line in output.split(separator: "\n") {
            guard let field = line.first else { continue }
            let value = line.dropFirst()
            if field == "p" {
                current = Int32(value)
            } else if field == "n", let pid = current, let colon = value.lastIndex(of: ":"),
                      let port = Int(value[value.index(after: colon)...]), (1...65_535).contains(port) {
                ports[pid, default: []].insert(port)
            }
        }
        return ports.mapValues { $0.sorted() }
    }

    /// Rows of `ps -axww -o pid=,ppid=,uid=,tty=,etime=,rss=,command=`.
    static func parseProcesses(_ output: String) -> [ProcessRow] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
            guard fields.count == 7, let pid = Int32(fields[0]), let parent = Int32(fields[1]), let user = UInt32(fields[2]),
                  let elapsed = parseElapsed(String(fields[4])), let kilobytes = Int64(fields[5]) else { return nil }
            let terminal = String(fields[3])
            return ProcessRow(pid: pid, parent: parent, user: user, terminal: terminal.hasPrefix("?") ? nil : terminal,
                              elapsed: elapsed, memory: kilobytes * 1_024,
                              command: fields[6].trimmingCharacters(in: .whitespaces))
        }
    }

    /// `ps` elapsed time, `[[dd-]hh:]mm:ss`, in seconds.
    static func parseElapsed(_ text: String) -> TimeInterval? {
        var days = 0
        var clock = Substring(text)
        if let dash = text.firstIndex(of: "-") {
            guard let value = Int(text[..<dash]) else { return nil }
            days = value
            clock = text[text.index(after: dash)...]
        }
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        let seconds = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return TimeInterval(days * 86_400 + seconds)
    }

    /// Working folders by process, from `lsof -a -d cwd -F pn`.
    static func parseWorkingDirectories(_ output: String) -> [Int32: String] {
        var folders: [Int32: String] = [:]
        var current: Int32?
        for line in output.split(separator: "\n") {
            guard let field = line.first else { continue }
            if field == "p" { current = Int32(line.dropFirst()) }
            else if field == "n", let pid = current, line.dropFirst().hasPrefix("/") { folders[pid] = String(line.dropFirst()) }
        }
        return folders
    }

    /// Process ids `launchctl list` names: what launchd started as a job, apps opened from the Dock or Finder
    /// included. A process launchd merely adopted after its parent died is not among them.
    static func parseJobs(_ output: String) -> Set<Int32> {
        Set(output.split(separator: "\n").compactMap { line in
            line.split(separator: "\t", omittingEmptySubsequences: false).first.flatMap { Int32($0) }
        })
    }

    // MARK: Decision

    private static let interpreters: Set<String> = ["node", "nodejs", "bun", "deno", "tsx", "ts-node", "ruby", "php"]
    private static let servers: Set<String> = [
        "vite", "next", "next-server", "nuxt", "astro", "remix", "webpack", "webpack-dev-server", "parcel", "esbuild",
        "nodemon", "http-server", "live-server", "serve", "vue-cli-service", "react-scripts", "ng", "storybook",
        "uvicorn", "gunicorn", "hypercorn", "flask", "streamlit", "rails", "puma", "unicorn", "rackup", "jekyll", "hugo", "air",
    ]
    /// Script names that say nothing about what runs; the row shows the runtime with the file instead.
    private static let genericScripts: Set<String> = ["index", "main", "server", "app", "cli", "start", "dev", "run", "www", "manage"]
    private static let scriptExtensions: Set<String> = ["js", "mjs", "cjs", "ts", "mts", "py", "rb", "php"]
    /// Helpers of editors and agents (language servers, MCP servers) and servers something else supervises.
    private static let excludedFragments = ["mcp", "language-server", "languageserver", "language_server", "tsserver",
                                            "-lsp", "lsp-", "copilot", "pm2", "docker"]
    /// Folders in the home folder where agents and editors keep their own helpers.
    private static let toolFolders = [".claude", ".codex", ".gemini", ".cursor", ".vscode", ".antigravity", ".config/opencode"]
    /// Programs that keep servers running on purpose; a server below one of them is not left over.
    private static let supervisors = ["pm2", "supervisord", "forever", "tmux", "screen", "zellij", "sshd", "mosh-server", "overmind"]

    /// The name of the development server a command line runs; nil when it is not one, or when that is unclear.
    static func serverName(for command: String, home: String) -> String? {
        guard !command.contains(".app/Contents/"),
              !["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/"].contains(where: command.hasPrefix) else { return nil }
        let lowered = command.lowercased()
        guard !excludedFragments.contains(where: lowered.contains),
              !toolFolders.contains(where: { command.contains("\(home)/\($0)/") && !command.contains("/worktrees/") }) else { return nil }
        let tokens = command.split(separator: " ").map(String.init)
        guard let first = tokens.first else { return nil }
        let program = (first as NSString).lastPathComponent
        let runtime = program.lowercased()
        // `go run` builds into a temporary folder and runs the result from there.
        if first.contains("/go-build") { return "go run \(program)" }
        if servers.contains(runtime) { return runtime }
        let isPython = runtime.hasPrefix("python")
        guard interpreters.contains(runtime) || isPython else { return nil }

        var arguments = Array(tokens.dropFirst())
        if isPython, let module = arguments.firstIndex(of: "-m"), module + 1 < arguments.count {
            let name = arguments[module + 1]
            return servers.contains(name) ? name : "\(runtime) \(name)"
        }
        if runtime == "php", arguments.contains("-S") { return "php -S" }
        // `deno run`, `bun run`, `bun x`: the script follows the subcommand.
        if ["deno", "bun"].contains(runtime), let verb = arguments.first, ["run", "x", "task", "serve"].contains(verb) {
            arguments.removeFirst()
        }
        guard let script = arguments.first(where: { !$0.hasPrefix("-") }) else { return runtime }
        var name = (script as NSString).lastPathComponent
        if scriptExtensions.contains((name as NSString).pathExtension.lowercased()) { name = (name as NSString).deletingPathExtension }
        if name == "artisan" { return "php artisan" }
        return genericScripts.contains(name.lowercased()) ? "\(runtime) \((script as NSString).lastPathComponent)" : name
    }

    /// The listening processes that are left over. A process counts when all of this holds:
    /// - it belongs to the user and runs a development runtime or server (`serverName`);
    /// - it has run for at least `minimumAge`;
    /// - it has no controlling terminal, so no terminal tab or multiplexer pane shows it;
    /// - walking up its parents reaches launchd without meeting a launchd job (an app, a login item), an app
    ///   bundle's process, a supervisor, another user's process or a parent `ps` did not list.
    /// Anything unclear is left out.
    static func leftovers(listeners: [Int32: [Int]], processes: [ProcessRow], jobs: Set<Int32>,
                          directories: [Int32: String] = [:], user: UInt32, own: Int32, home: String,
                          minimumAge: TimeInterval = minimumAge) -> [AgentLeftoverProcess] {
        let rows = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return listeners.keys.sorted().compactMap { pid -> AgentLeftoverProcess? in
            guard pid != own, let row = rows[pid], row.user == user, row.terminal == nil, row.elapsed >= minimumAge,
                  let name = serverName(for: row.command, home: home),
                  isOrphaned(row, rows: rows, jobs: jobs, user: user) else { return nil }
            return AgentLeftoverProcess(pid: pid, name: name, ports: listeners[pid] ?? [], directory: directories[pid],
                                        elapsed: row.elapsed, memory: row.memory, command: row.command)
        }
    }

    private static func isOrphaned(_ row: ProcessRow, rows: [Int32: ProcessRow], jobs: Set<Int32>, user: UInt32) -> Bool {
        var current = row
        for _ in 0..<32 {
            guard current.user == user, !jobs.contains(current.pid) else { return false }
            if current.pid != row.pid {
                let lowered = current.command.lowercased()
                guard !current.command.contains(".app/Contents/"), !supervisors.contains(where: lowered.contains) else { return false }
            }
            if current.parent == 1 { return true }
            guard let parent = rows[current.parent] else { return false }
            current = parent
        }
        return false
    }

    /// The targets that are still the same leftover processes in a later scan: a process id that now belongs
    /// to something else, or to a process someone picked up again, is dropped.
    static func stillLeftover(_ targets: [AgentLeftoverProcess], in current: [AgentLeftoverProcess]) -> [AgentLeftoverProcess] {
        targets.filter { target in current.contains { $0.pid == target.pid && $0.command == target.command } }
    }

    /// "3 天", "5 小时", "12 分钟": how long ago or for how long.
    static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds) / 60)
        if minutes >= 2 * 24 * 60 { return "\(minutes / (24 * 60)) 天" }
        if minutes >= 60 { return "\(minutes / 60) 小时" }
        return minutes > 0 ? "\(minutes) 分钟" : "不到 1 分钟"
    }

    // MARK: Live system

    private static func output(_ tool: String, _ arguments: [String], anyStatus: Bool = false) async -> String? {
        guard let result = try? await ProcessCommand.run(URL(fileURLWithPath: tool), arguments: arguments, timeout: 10),
              anyStatus || result.status == 0 else { return nil }
        return String(decoding: result.data, as: UTF8.self)
    }

    /// Working folders of the given processes, or of every process the user can see.
    static func workingDirectories(of pids: [Int32]? = nil) async -> [Int32: String] {
        var arguments = ["-a", "-d", "cwd", "-F", "pn"]
        if let pids {
            guard !pids.isEmpty else { return [:] }
            arguments += ["-p", pids.map(String.init).joined(separator: ",")]
        }
        // lsof exits with 1 when one of the processes is gone; what it printed still holds.
        return parseWorkingDirectories(await output("/usr/sbin/lsof", arguments, anyStatus: true) ?? "")
    }

    /// The leftover processes right now. When one of the three listings fails nothing is reported.
    static func scan() async -> [AgentLeftoverProcess] {
        // lsof exits with 1 when nothing listens.
        guard let sockets = await output("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pn"], anyStatus: true),
              let table = await output("/bin/ps", ["-axww", "-o", "pid=,ppid=,uid=,tty=,etime=,rss=,command="]),
              let jobs = await output("/bin/launchctl", ["list"]) else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var found = leftovers(listeners: parseListeners(sockets), processes: parseProcesses(table), jobs: parseJobs(jobs),
                              user: getuid(), own: getpid(), home: home)
        guard !found.isEmpty else { return [] }
        let folders = await workingDirectories(of: found.map(\.pid))
        for index in found.indices { found[index].directory = folders[found[index].pid] }
        return found
    }

    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Signals the targets that a fresh scan still reports as leftover (SIGTERM, or SIGKILL when `force`), waits
    /// up to `wait` seconds and returns the ones still running.
    static func end(_ targets: [AgentLeftoverProcess], force: Bool, wait: TimeInterval = 5) async -> [AgentLeftoverProcess] {
        let confirmed = stillLeftover(targets, in: await scan())
        for target in confirmed { kill(target.pid, force ? SIGKILL : SIGTERM) }
        let deadline = Date().addingTimeInterval(wait)
        var running = confirmed
        while !running.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 300_000_000)
            running = running.filter { isAlive($0.pid) }
        }
        return running
    }
}
