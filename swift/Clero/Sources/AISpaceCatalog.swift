import Foundation

// The AI & development page lists what AI coding tools, local model runtimes and developer tools keep in the
// home folder. Everything here is a table: where each tool keeps which part, and how safe that part is to clean.
// A part the table does not know is listed with its size as "未识别" and is never offered for removal.

/// How safe a part is to clean, in the order the page lists them.
enum AISafety: Int, Comparable, CaseIterable, Sendable {
    /// Logs, caches and leftovers the tool rebuilds on its own.
    case safe
    /// Regrows or loses little (prompt history, file snapshots, generated images, model weights).
    case optional
    /// Conversation history: offered per project or month, never the last 24 hours.
    case sensitive
    /// Found in the tool's folder but not in the table: shown, never offered.
    case unknown
    /// Settings, sign-in, skills, plugins, memory: shown, never offered.
    case protected

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .safe: return "可放心清理"
        case .optional: return "可选清理"
        case .sensitive: return "会话记录"
        case .unknown: return "未识别"
        case .protected: return "受保护"
        }
    }

    var isRemovable: Bool { self == .safe || self == .optional || self == .sensitive }

    /// Anything that is not a rebuildable cache goes to the Trash, whatever the removal setting says.
    var forcesTrash: Bool { self != .safe }
}

/// How a session folder splits into groups the user picks from.
enum AISessionLayout: Sendable {
    case none
    /// `projects/<project>/<session>.jsonl` plus a `<session>/` folder of subagent logs.
    case claudeProjects
    /// `sessions/yyyy/mm/dd/*.jsonl`, grouped by month.
    case codexMonths
    /// `conversations/<id>.db*` with `brain/<id>/`, grouped by month.
    case antigravityConversations
}

struct AIPartRule: Sendable {
    let id: String
    let title: String
    /// Relative to the user's home folder. A trailing "/" means a folder; a "*" in the last component a glob.
    let path: String
    let safety: AISafety
    var note = ""
    var sessions = AISessionLayout.none
    /// Keep the release a `current` link next to the folder points to; offer the other releases.
    var releases = false
    /// May be cleaned while the tool runs: it does not use old sessions, old releases or leftovers.
    var runSafe = false
    /// False for a folder another part accounts for (Antigravity's `brain/` goes with its conversations): it
    /// counts as known but has no row of its own.
    var listed = true

    var isGlob: Bool { path.contains("*") }
    var isFolder: Bool { path.hasSuffix("/") }
}

struct AIToolRule: Sendable {
    let id: String
    let name: String
    let symbol: String
    /// The tool's own folder, relative to the home folder. Entries in it the parts do not cover are "未识别".
    let home: String
    /// Command-line fragments that mean the tool is running.
    let processes: [String]
    let parts: [AIPartRule]
}

struct AIModelRuntime: Sendable {
    enum Layout: Sendable {
        /// `manifests/<registry>/<namespace>/<model>/<tag>` naming blobs in `blobs/`.
        case ollama
        /// One `models--org--name` folder per repository.
        case huggingFace
        /// `<publisher>/<model>` folders.
        case publisherModel
        /// Every file or folder in the root is a model (`~/.cache/whisper/large-v3.pt`).
        case flat
    }

    let id: String
    let name: String
    /// Candidate roots relative to the home folder; the first that exists is used.
    let roots: [String]
    let layout: Layout
}

struct DevCacheRule: Sendable {
    let id: String
    let name: String
    let symbol: String
    /// Folders relative to the home folder whose contents are removed; the folders themselves stay.
    let folders: [String]
    /// `.protected` lists the folders with their size and offers nothing: a virtual machine's disk is not a
    /// cache, and only the tool that owns it can give space back without losing what is in it.
    let safety: AISafety
    let note: String
    var processes: [String] = []
}

enum AISpaceCatalog {
    /// An editor built on VS Code keeps the same folders under `Library/Application Support/<folder>`: Chromium's
    /// caches, which it rebuilds, next to the settings, chats and sign-in in `User/` and the web storage.
    private static func editor(id: String, name: String, folder: String, processes: [String]) -> AIToolRule {
        let home = "Library/Application Support/\(folder)"
        func part(_ key: String, _ title: String, _ path: String, _ safety: AISafety, _ note: String = "") -> AIPartRule {
            AIPartRule(id: "\(id).\(key)", title: title, path: "\(home)/\(path)", safety: safety, note: note)
        }
        return AIToolRule(id: id, name: name, symbol: "sparkles", home: home, processes: processes, parts: [
            part("webCache", "网页缓存", "Cache/", .safe, "界面的网页缓存，会重新生成。"),
            part("codeCache", "脚本缓存", "Code Cache/", .safe, "编译过的脚本，会重新生成。"),
            part("cachedData", "代码缓存", "CachedData/", .safe, "编辑器自身代码的编译缓存，下次启动会慢一次。"),
            part("gpuCache", "GPU 缓存", "GPUCache/", .safe, "图形缓存，会重新生成。"),
            part("graphiteCache", "Graphite 缓存", "GraphiteDawnCache/", .safe, "图形缓存，会重新生成。"),
            part("dawnCache", "Dawn 缓存", "DawnGraphiteCache/", .safe, "图形缓存，会重新生成。"),
            part("webGPUCache", "WebGPU 缓存", "DawnWebGPUCache/", .safe, "图形缓存，会重新生成。"),
            part("logs", "日志", "logs/", .safe, "日志，会重新生成。"),
            part("user", "设置、会话与扩展数据", "User/", .protected),
            part("backups", "未保存的文件", "Backups/", .protected),
            part("cookies", "登录状态", "Cookies*", .protected),
            part("localStorage", "本地存储", "Local Storage/", .protected),
            part("sessionStorage", "会话存储", "Session Storage/", .protected),
            part("preferences", "偏好设置", "Preferences", .protected),
            part("localState", "应用状态", "Local State", .protected),
            part("machineID", "设备标识", "machineid", .protected),
        ])
    }

    static let tools: [AIToolRule] = [
        AIToolRule(
            id: "claude", name: "Claude Code", symbol: "sparkle", home: ".claude",
            processes: ["/claude ", "/claude\n", "claude-code"],
            parts: [
                .init(id: "claude.sessions", title: "会话记录", path: ".claude/projects/", safety: .sensitive,
                      note: "删除后无法再恢复或继续这些会话。项目的 memory 文件和最近 24 小时内的会话会保留。",
                      sessions: .claudeProjects, runSafe: true),
                .init(id: "claude.fileHistory", title: "文件修改快照", path: ".claude/file-history/", safety: .optional,
                      note: "删除后无法用 /rewind 回退以前的文件修改。"),
                .init(id: "claude.promptHistory", title: "输入历史", path: ".claude/history.jsonl", safety: .optional,
                      note: "删除后按上方向键找不回以前输入过的内容。"),
                .init(id: "claude.debug", title: "调试日志", path: ".claude/debug/", safety: .safe, note: "调试日志，会重新生成。"),
                .init(id: "claude.telemetry", title: "遥测缓存", path: ".claude/telemetry/", safety: .safe, note: "待上传的遥测数据。"),
                .init(id: "claude.pasteCache", title: "粘贴缓存", path: ".claude/paste-cache/", safety: .safe, note: "粘贴内容的缓存。"),
                .init(id: "claude.shellSnapshots", title: "Shell 快照", path: ".claude/shell-snapshots/", safety: .safe,
                      note: "Shell 环境快照，下次启动时重新生成。"),
                .init(id: "claude.cache", title: "缓存", path: ".claude/cache/", safety: .safe, note: "缓存，会重新生成。"),
                .init(id: "claude.statsig", title: "功能开关缓存", path: ".claude/statsig/", safety: .safe, note: "会重新下载。"),
                .init(id: "claude.plugins", title: "插件", path: ".claude/plugins/", safety: .protected),
                .init(id: "claude.skills", title: "技能", path: ".claude/skills/", safety: .protected),
                .init(id: "claude.backups", title: "配置备份", path: ".claude/backups/", safety: .protected),
                .init(id: "claude.todos", title: "待办", path: ".claude/todos/", safety: .protected),
                .init(id: "claude.settings", title: "设置", path: ".claude/settings.json", safety: .protected),
                .init(id: "claude.settingsLocal", title: "本地设置", path: ".claude/settings.local.json", safety: .protected),
                .init(id: "claude.memory", title: "全局记忆", path: ".claude/CLAUDE.md", safety: .protected),
                .init(id: "claude.credentials", title: "登录凭证", path: ".claude/.credentials.json", safety: .protected),
                .init(id: "claude.config", title: "配置", path: ".claude/.claude.json", safety: .protected),
            ]),
        AIToolRule(
            id: "codex", name: "Codex", symbol: "terminal", home: ".codex",
            processes: ["/codex ", "/codex\n", "codex app-server", "app-server-daemon", "Codex.app/"],
            parts: [
                .init(id: "codex.sessions", title: "会话记录", path: ".codex/sessions/", safety: .sensitive,
                      note: "删除后无法再恢复这些会话。最近 24 小时内的会话会保留。",
                      sessions: .codexMonths, runSafe: true),
                .init(id: "codex.oldReleases", title: "旧版本运行时", path: ".codex/packages/app-server-daemon/releases/",
                      safety: .safe, note: "正在使用的版本会保留。", releases: true, runSafe: true),
                .init(id: "codex.pluginCache", title: "插件缓存", path: ".codex/plugins/cache/", safety: .safe, note: "会重新下载。"),
                .init(id: "codex.logs", title: "日志数据库", path: ".codex/logs_*.sqlite*", safety: .safe, note: "日志，重启后重新生成。"),
                .init(id: "codex.log", title: "日志", path: ".codex/log/", safety: .safe, note: "日志，会重新生成。"),
                .init(id: "codex.cache", title: "缓存", path: ".codex/cache/", safety: .safe, note: "缓存，会重新生成。"),
                .init(id: "codex.shellSnapshots", title: "Shell 快照", path: ".codex/shell_snapshots/", safety: .safe,
                      note: "Shell 环境快照，会重新生成。"),
                .init(id: "codex.tmp", title: "写入残留", path: ".codex/..codex-*.tmp-*", safety: .safe,
                      note: "中断写入留下的临时文件。", runSafe: true),
                .init(id: "codex.tmpDir", title: "临时文件", path: ".codex/.tmp/", safety: .optional),
                .init(id: "codex.images", title: "生成的图片", path: ".codex/generated_images/", safety: .optional,
                      note: "删除后会话里引用的图片会失效。"),
                .init(id: "codex.computerUse", title: "屏幕操作记录", path: ".codex/computer-use/", safety: .optional),
                .init(id: "codex.threads", title: "会话索引", path: ".codex/thread_history_*.sqlite*", safety: .protected),
                .init(id: "codex.state", title: "状态数据库", path: ".codex/state_*.sqlite*", safety: .protected),
                .init(id: "codex.archived", title: "已归档会话", path: ".codex/archived_sessions/", safety: .protected),
                .init(id: "codex.plugins", title: "插件", path: ".codex/plugins/", safety: .protected),
                .init(id: "codex.packages", title: "运行时", path: ".codex/packages/", safety: .protected),
                .init(id: "codex.skills", title: "技能", path: ".codex/skills/", safety: .protected),
                .init(id: "codex.memories", title: "记忆", path: ".codex/memories/", safety: .protected),
                .init(id: "codex.config", title: "配置", path: ".codex/config.toml", safety: .protected),
                .init(id: "codex.auth", title: "登录凭证", path: ".codex/auth.json", safety: .protected),
                .init(id: "codex.agents", title: "全局指令", path: ".codex/AGENTS.md", safety: .protected),
                .init(id: "codex.worktrees", title: "工作树", path: ".codex/worktrees/", safety: .protected),
            ]),
        AIToolRule(
            id: "gemini", name: "Gemini CLI", symbol: "diamond", home: ".gemini",
            processes: ["/gemini ", "/gemini\n", "@google/gemini-cli"],
            parts: [
                .init(id: "gemini.tmp", title: "会话与检查点", path: ".gemini/tmp/", safety: .optional,
                      note: "按项目保存的会话日志和检查点，删除后无法恢复。"),
                .init(id: "gemini.settings", title: "设置", path: ".gemini/settings.json", safety: .protected),
                .init(id: "gemini.memory", title: "全局记忆", path: ".gemini/GEMINI.md", safety: .protected),
                .init(id: "gemini.oauth", title: "登录凭证", path: ".gemini/oauth_creds.json", safety: .protected),
                .init(id: "gemini.accounts", title: "账户", path: ".gemini/google_accounts.json", safety: .protected),
                .init(id: "gemini.extensions", title: "扩展", path: ".gemini/extensions/", safety: .protected),
                .init(id: "gemini.commands", title: "命令", path: ".gemini/commands/", safety: .protected),
                // Antigravity's own folder, listed under Antigravity.
                .init(id: "gemini.antigravity", title: "Antigravity", path: ".gemini/antigravity/", safety: .protected,
                      listed: false),
            ]),
        AIToolRule(
            id: "antigravity", name: "Antigravity", symbol: "sparkles", home: ".gemini/antigravity",
            processes: ["Antigravity.app/", "/agy ", "/agy\n", "antigravity-cli"],
            parts: [
                .init(id: "antigravity.conversations", title: "会话记录", path: ".gemini/antigravity/conversations/",
                      safety: .sensitive,
                      note: "删除后无法在 Antigravity 里继续这些会话，会话产生的文件一并删除。最近 24 小时内的会话会保留。",
                      sessions: .antigravityConversations, runSafe: true),
                .init(id: "antigravity.brain", title: "会话产物", path: ".gemini/antigravity/brain/", safety: .sensitive,
                      listed: false),
                .init(id: "antigravity.cache", title: "缓存", path: ".gemini/antigravity/cache/", safety: .safe,
                      note: "插件市场等缓存，会重新下载。"),
                .init(id: "antigravity.crashes", title: "崩溃日志", path: ".gemini/antigravity/crashes/", safety: .safe,
                      note: "崩溃日志。"),
                .init(id: "antigravity.webCache", title: "网页缓存", path: "Library/Application Support/Antigravity/Cache/",
                      safety: .safe, note: "界面的网页缓存，会重新生成。"),
                .init(id: "antigravity.codeCache", title: "脚本缓存", path: "Library/Application Support/Antigravity/Code Cache/",
                      safety: .safe, note: "编译过的脚本，会重新生成。"),
                .init(id: "antigravity.gpuCache", title: "GPU 缓存", path: "Library/Application Support/Antigravity/GPUCache/",
                      safety: .safe, note: "图形缓存，会重新生成。"),
                .init(id: "antigravity.graphiteCache", title: "Graphite 缓存",
                      path: "Library/Application Support/Antigravity/GraphiteDawnCache/", safety: .safe, note: "图形缓存，会重新生成。"),
                .init(id: "antigravity.dawnCache", title: "Dawn 缓存",
                      path: "Library/Application Support/Antigravity/DawnGraphiteCache/", safety: .safe, note: "图形缓存，会重新生成。"),
                .init(id: "antigravity.webGPUCache", title: "WebGPU 缓存",
                      path: "Library/Application Support/Antigravity/DawnWebGPUCache/", safety: .safe, note: "图形缓存，会重新生成。"),
                .init(id: "antigravity.scratch", title: "草稿", path: ".gemini/antigravity/scratch/", safety: .optional,
                      note: "智能体的草稿文件。"),
                .init(id: "antigravity.summaries", title: "会话摘要", path: ".gemini/antigravity/conversation_summaries.db*",
                      safety: .protected),
                .init(id: "antigravity.state", title: "状态", path: ".gemini/antigravity/antigravity_state.pbtxt", safety: .protected),
                .init(id: "antigravity.builtin", title: "内置组件", path: ".gemini/antigravity/builtin/", safety: .protected),
                .init(id: "antigravity.mcp", title: "MCP 配置", path: ".gemini/antigravity/mcp/", safety: .protected),
                .init(id: "antigravity.lib", title: "依赖", path: ".gemini/antigravity/lib/", safety: .protected),
                .init(id: "antigravity.bin", title: "命令", path: ".gemini/antigravity/bin/", safety: .protected),
                .init(id: "antigravity.installation", title: "安装标识", path: ".gemini/antigravity/installation_id",
                      safety: .protected),
            ]),
        AIToolRule(
            id: "opencode", name: "OpenCode", symbol: "chevron.left.forwardslash.chevron.right",
            home: ".local/share/opencode",
            processes: ["/opencode ", "/opencode\n", "opencode-cli", "OpenCode.app/"],
            parts: [
                .init(id: "opencode.logs", title: "日志", path: ".local/share/opencode/log/", safety: .safe,
                      note: "日志，会重新生成。", runSafe: true),
                .init(id: "opencode.toolOutput", title: "工具输出", path: ".local/share/opencode/tool-output/", safety: .safe,
                      note: "命令输出的缓存。", runSafe: true),
                .init(id: "opencode.snapshots", title: "文件快照", path: ".local/share/opencode/snapshot/", safety: .optional,
                      note: "删除后无法回退以前的文件修改。"),
                .init(id: "opencode.database", title: "数据库", path: ".local/share/opencode/opencode*.db*", safety: .protected),
                .init(id: "opencode.auth", title: "登录凭证", path: ".local/share/opencode/auth.json", safety: .protected),
                .init(id: "opencode.mcpAuth", title: "MCP 凭证", path: ".local/share/opencode/mcp-auth.json", safety: .protected),
                .init(id: "opencode.storage", title: "会话存储", path: ".local/share/opencode/storage/", safety: .protected),
                .init(id: "opencode.project", title: "项目", path: ".local/share/opencode/project/", safety: .protected),
                .init(id: "opencode.repos", title: "仓库", path: ".local/share/opencode/repos/", safety: .protected),
            ]),
        editor(id: "cursor", name: "Cursor", folder: "Cursor", processes: ["Cursor.app/"]),
        editor(id: "windsurf", name: "Windsurf", folder: "Windsurf", processes: ["Windsurf.app/"]),
        editor(id: "trae", name: "TRAE", folder: "Trae", processes: ["Trae.app/"]),
        editor(id: "traeCN", name: "TRAE CN", folder: "Trae CN", processes: ["Trae CN.app/"]),
    ]

    static let modelRuntimes: [AIModelRuntime] = [
        .init(id: "ollama", name: "Ollama", roots: [".ollama/models"], layout: .ollama),
        .init(id: "huggingface", name: "Hugging Face", roots: [".cache/huggingface/hub"], layout: .huggingFace),
        .init(id: "lmstudio", name: "LM Studio", roots: [".lmstudio/models", ".cache/lm-studio/models"],
              layout: .publisherModel),
        .init(id: "llamacpp", name: "llama.cpp", roots: ["Library/Caches/llama.cpp"], layout: .flat),
        .init(id: "whisper", name: "Whisper", roots: [".cache/whisper"], layout: .flat),
        // Only the downloaded weights: the repositories next to `checkpoints` are code, not models.
        .init(id: "torchhub", name: "PyTorch Hub", roots: [".cache/torch/hub/checkpoints"], layout: .flat),
    ]

    static let devCaches: [DevCacheRule] = [
        .init(id: "dev.npm", name: "npm", symbol: "shippingbox", folders: [".npm/_cacache", ".npm/_logs", ".npm/_npx"],
              safety: .safe, note: "下载过的包，需要时重新下载。"),
        .init(id: "dev.pnpm", name: "pnpm 缓存", symbol: "shippingbox", folders: ["Library/Caches/pnpm"],
              safety: .safe, note: "元数据缓存，需要时重新下载。"),
        .init(id: "dev.yarn", name: "Yarn", symbol: "shippingbox", folders: ["Library/Caches/Yarn", ".yarn/berry/cache"],
              safety: .safe, note: "下载过的包，需要时重新下载。"),
        .init(id: "dev.bun", name: "Bun", symbol: "shippingbox", folders: [".bun/install/cache"],
              safety: .safe, note: "下载过的包，需要时重新下载。"),
        .init(id: "dev.pip", name: "pip", symbol: "shippingbox", folders: ["Library/Caches/pip"],
              safety: .safe, note: "下载过的包，需要时重新下载。"),
        .init(id: "dev.uv", name: "uv", symbol: "shippingbox", folders: [".cache/uv"],
              safety: .safe, note: "下载过的包和构建结果，需要时重新下载。", processes: ["/uv ", "/uv\n"]),
        .init(id: "dev.cargo", name: "Cargo", symbol: "shippingbox",
              folders: [".cargo/registry/cache", ".cargo/registry/src", ".cargo/git/checkouts"],
              safety: .safe, note: "下载并解压过的 crate，需要时重新下载。", processes: ["/cargo ", "/cargo\n"]),
        .init(id: "dev.goBuild", name: "Go 构建缓存", symbol: "hammer", folders: ["Library/Caches/go-build"],
              safety: .safe, note: "编译缓存，下次构建会变慢一次。"),
        .init(id: "dev.xcode", name: "Xcode DerivedData", symbol: "hammer",
              folders: ["Library/Developer/Xcode/DerivedData", "Library/Caches/com.apple.dt.Xcode"],
              safety: .safe, note: "构建产物和索引，下次打开项目会重新构建。",
              processes: ["Xcode.app/Contents/MacOS/Xcode"]),
        .init(id: "dev.simulator", name: "模拟器缓存", symbol: "iphone", folders: ["Library/Developer/CoreSimulator/Caches"],
              safety: .safe, note: "模拟器的动态缓存，会重新生成。", processes: ["Simulator.app/"]),
        .init(id: "dev.swiftpm", name: "SwiftPM", symbol: "shippingbox", folders: ["Library/Caches/org.swift.swiftpm"],
              safety: .safe, note: "下载过的依赖，需要时重新下载。"),
        .init(id: "dev.cocoapods", name: "CocoaPods", symbol: "shippingbox", folders: ["Library/Caches/CocoaPods"],
              safety: .safe, note: "下载过的依赖，需要时重新下载。"),
        .init(id: "dev.homebrew", name: "Homebrew 下载", symbol: "mug", folders: ["Library/Caches/Homebrew/downloads"],
              safety: .safe, note: "安装包下载缓存。", processes: ["Homebrew/brew.rb", "Homebrew/brew.sh"]),
        .init(id: "dev.electron", name: "Electron", symbol: "atom", folders: ["Library/Caches/electron", "Library/Caches/electron-builder"],
              safety: .safe, note: "下载过的 Electron 运行时，需要时重新下载。"),
        .init(id: "dev.gradle", name: "Gradle", symbol: "shippingbox", folders: [".gradle/caches"],
              safety: .optional, note: "依赖和构建缓存，重新下载可能很慢。", processes: ["GradleDaemon", "gradle-launcher"]),
        .init(id: "dev.playwright", name: "Playwright 浏览器", symbol: "globe", folders: ["Library/Caches/ms-playwright"],
              safety: .optional, note: "下载的测试浏览器，删除后需要重新运行 playwright install。"),
        .init(id: "dev.puppeteer", name: "Puppeteer 浏览器", symbol: "globe", folders: [".cache/puppeteer"],
              safety: .optional, note: "下载的测试浏览器，删除后需要重新安装 puppeteer 或运行 npx puppeteer browsers install。"),
        .init(id: "dev.cypress", name: "Cypress", symbol: "globe", folders: ["Library/Caches/Cypress"],
              safety: .optional, note: "下载的 Cypress 程序，删除后需要重新运行 cypress install。"),
        .init(id: "dev.deno", name: "Deno", symbol: "shippingbox", folders: ["Library/Caches/deno"],
              safety: .safe, note: "下载过的模块和编译结果，需要时重新下载。", processes: ["/deno ", "/deno\n"]),
        .init(id: "dev.nodeGyp", name: "node-gyp", symbol: "hammer", folders: ["Library/Caches/node-gyp"],
              safety: .safe, note: "编译原生模块用的 Node 头文件，需要时重新下载。"),
        .init(id: "dev.composer", name: "Composer", symbol: "shippingbox", folders: ["Library/Caches/composer"],
              safety: .safe, note: "下载过的包，需要时重新下载。"),
        .init(id: "dev.preCommit", name: "pre-commit", symbol: "shippingbox", folders: [".cache/pre-commit"],
              safety: .safe, note: "钩子的运行环境，下次提交时重新安装。"),
        .init(id: "dev.carthage", name: "Carthage", symbol: "shippingbox", folders: ["Library/Caches/org.carthage.CarthageKit"],
              safety: .safe, note: "下载并构建过的依赖，需要时重新下载。"),
        .init(id: "dev.maven", name: "Maven", symbol: "shippingbox", folders: [".m2/repository"],
              safety: .optional, note: "下载过的依赖，重新下载可能很慢；用 mvn install 装进本地仓库的构件也会删除。"),
        // Only what pub downloaded: `bin` and `global_packages` next to them are the tools the user activated.
        .init(id: "dev.pub", name: "Dart / Flutter pub", symbol: "shippingbox", folders: [".pub-cache/hosted", ".pub-cache/git"],
              safety: .optional, note: "下载过的包，删除后各项目需要重新运行 pub get。"),
        .init(id: "dev.jetbrains", name: "JetBrains IDE 缓存", symbol: "hammer", folders: ["Library/Caches/JetBrains"],
              safety: .safe, note: "索引和缓存，下次打开项目会重新建立索引。",
              processes: ["IntelliJ IDEA.app/", "IntelliJ IDEA CE.app/", "PyCharm.app/", "PyCharm CE.app/", "WebStorm.app/", "PhpStorm.app/", "GoLand.app/",
                          "CLion.app/", "RubyMine.app/", "Rider.app/", "DataGrip.app/", "RustRover.app/"]),
        .init(id: "dev.vscode", name: "VS Code 缓存", symbol: "chevron.left.forwardslash.chevron.right",
              folders: ["Library/Application Support/Code/Cache", "Library/Application Support/Code/CachedData",
                        "Library/Application Support/Code/Code Cache", "Library/Application Support/Code/GPUCache",
                        "Library/Application Support/Code/logs"],
              safety: .safe, note: "界面缓存和日志，会重新生成。设置、扩展和工作区状态不在其中。",
              processes: ["Visual Studio Code.app/"]),
        .init(id: "dev.hfXet", name: "Hugging Face Xet 缓存", symbol: "shippingbox", folders: [".cache/huggingface/xet"],
              safety: .safe, note: "下载时的分块缓存，已下载的模型不受影响，需要时重新下载。"),
        .init(id: "dev.xcodePreviews", name: "Xcode 预览", symbol: "hammer",
              folders: ["Library/Developer/Xcode/UserData/Previews"],
              safety: .safe, note: "SwiftUI 预览用的模拟器，下次预览时重新创建。",
              processes: ["Xcode.app/Contents/MacOS/Xcode"]),
        .init(id: "dev.xcodeDeviceSupport", name: "Xcode 设备支持", symbol: "iphone",
              folders: ["Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport",
                        "Library/Developer/Xcode/tvOS DeviceSupport", "Library/Developer/Xcode/visionOS DeviceSupport",
                        "Library/Developer/Xcode/xrOS DeviceSupport"],
              safety: .optional, note: "连接过的设备的系统符号。再次连接设备时重新生成；没有对应系统版本的设备时，无法再符号化那个版本的崩溃日志。",
              processes: ["Xcode.app/Contents/MacOS/Xcode"]),
        .init(id: "dev.xcodeArchives", name: "Xcode 归档", symbol: "archivebox", folders: ["Library/Developer/Xcode/Archives"],
              safety: .optional, note: "打包发布时留下的归档，删除后无法再导出或符号化这些旧版本。",
              processes: ["Xcode.app/Contents/MacOS/Xcode"]),
        .init(id: "dev.simulatorDevices", name: "模拟器设备", symbol: "iphone", folders: ["Library/Developer/CoreSimulator/Devices"],
              safety: .protected, note: "模拟器里安装的 App 和数据。用 xcrun simctl delete unavailable 删除已不可用的设备，或在 Xcode 的设备窗口里删除。"),
        .init(id: "dev.androidCache", name: "Android 缓存", symbol: "shippingbox", folders: [".android/cache", ".android/build-cache"],
              safety: .safe, note: "SDK 管理器和构建的缓存，会重新生成。"),
        .init(id: "dev.androidSystemImages", name: "Android 系统镜像", symbol: "iphone", folders: ["Library/Android/sdk/system-images"],
              safety: .optional, note: "模拟器的系统镜像，删除后用到它的虚拟设备无法启动，需要在 SDK Manager 里重新下载。",
              processes: ["emulator/qemu/"]),
        .init(id: "dev.androidAVD", name: "Android 虚拟设备", symbol: "iphone", folders: [".android/avd"],
              safety: .optional, note: "虚拟设备和里面安装的 App、数据，删除后需要重新创建。",
              processes: ["emulator/qemu/"]),
        // Whole virtual disks: removing one loses every image, container and volume in it.
        .init(id: "dev.docker", name: "Docker Desktop 磁盘", symbol: "externaldrive",
              folders: ["Library/Containers/com.docker.docker/Data/vms"],
              safety: .protected, note: "所有镜像、容器和卷都在这块虚拟磁盘里。用 docker system prune 回收空间，或在 Docker Desktop 的设置里调整磁盘大小。"),
        .init(id: "dev.orbstack", name: "OrbStack 磁盘", symbol: "externaldrive",
              folders: ["Library/Group Containers/HUAQ24HBR6.dev.orbstack/data", ".orbstack/data"],
              safety: .protected, note: "所有镜像、容器、卷和 Linux 虚拟机都在这块虚拟磁盘里。用 docker system prune 回收空间。"),
        .init(id: "dev.colima", name: "Colima 磁盘", symbol: "externaldrive", folders: [".colima/_lima"],
              safety: .protected, note: "所有镜像、容器和卷都在这块虚拟磁盘里。用 docker system prune 回收空间，或用 colima delete 删除整个虚拟机。"),
    ]
}

/// Decides from `ps` output which tools are running.
enum AIProcessMatcher {
    /// `owners` maps an id to the fragments that mean it runs. When `output` is nil the processes could not be
    /// listed, and every owner counts as running so nothing is cleaned blind.
    static func running(_ owners: [(id: String, fragments: [String])], in output: String?) -> Set<String> {
        let withFragments = owners.filter { !$0.fragments.isEmpty }
        guard let output else { return Set(withFragments.map(\.id)) }
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true).map { String($0) + "\n" }
        return Set(withFragments.filter { owner in
            lines.contains { line in owner.fragments.contains { line.contains($0) } }
        }.map(\.id))
    }

    /// The name a tool or cache goes by, for dialogs.
    static func displayName(for id: String) -> String {
        AISpaceCatalog.tools.first { $0.id == id }?.name ?? AISpaceCatalog.devCaches.first { $0.id == id }?.name ?? id
    }

    static var allOwners: [(id: String, fragments: [String])] {
        AISpaceCatalog.tools.map { ($0.id, $0.processes) }
            + AISpaceCatalog.devCaches.map { ($0.id, $0.processes) }
    }
}
