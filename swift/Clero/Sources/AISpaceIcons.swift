import AppKit
import SwiftUI

/// The icon a source shows: the app's own icon when the app that keeps the data is installed, otherwise a
/// glyph drawn for its kind of tool (command-line tools such as npm or Cargo have no icon of their own).
enum AISpaceIcons {
    /// Bundle ids and app names that stand for a source. An app found by bundle id must also carry one of the
    /// names: a bundle id can be shared (Codex's points at ChatGPT on some Macs).
    private static let apps: [String: (ids: [String], names: [String])] = [
        "claude": (["com.anthropic.claudefordesktop"], ["Claude"]),
        // Codex's desktop app ships as ChatGPT on some Macs, under Codex's bundle id.
        "codex": (["com.openai.codex"], ["Codex", "ChatGPT"]),
        "antigravity": (["com.google.antigravity"], ["Antigravity"]),
        "opencode": (["ai.opencode.desktop"], ["OpenCode"]),
        "ollama": (["com.electron.ollama"], ["Ollama"]),
        "lmstudio": (["ai.elementlabs.lmstudio"], ["LM Studio"]),
        "dev.xcode": (["com.apple.dt.Xcode"], ["Xcode"]),
        "dev.simulator": (["com.apple.iphonesimulator"], ["Simulator"]),
        "dev.swiftpm": (["com.apple.dt.Xcode"], ["Xcode"]),
        "cursor": (["com.todesktop.230313mzl4w4u92"], ["Cursor"]),
        "windsurf": (["com.exafunction.windsurf"], ["Windsurf"]),
        // Found by name only: TRAE's bundle ids differ between its international and China builds.
        "trae": ([], ["Trae"]),
        "traeCN": ([], ["Trae CN"]),
        "dev.vscode": (["com.microsoft.VSCode"], ["Visual Studio Code"]),
        "dev.xcodePreviews": (["com.apple.dt.Xcode"], ["Xcode"]),
        "dev.xcodeDeviceSupport": (["com.apple.dt.Xcode"], ["Xcode"]),
        "dev.xcodeArchives": (["com.apple.dt.Xcode"], ["Xcode"]),
        "dev.simulatorDevices": (["com.apple.iphonesimulator"], ["Simulator"]),
        "dev.androidCache": (["com.google.android.studio"], ["Android Studio"]),
        "dev.androidSystemImages": (["com.google.android.studio"], ["Android Studio"]),
        "dev.androidAVD": (["com.google.android.studio"], ["Android Studio"]),
        "dev.docker": (["com.docker.docker"], ["Docker"]),
        "dev.orbstack": (["dev.kdrag0n.MacVirt"], ["OrbStack"]),
    ]

    /// A drawn glyph for sources without an app, by the kind of tool: package managers, build caches, runtimes…
    struct Glyph {
        let symbol: String
        let tint: (light: Int, dark: Int)
    }

    private static let javaScript = Glyph(symbol: "shippingbox.fill", tint: (0xC24A42, 0xF08C82))
    private static let python = Glyph(symbol: "cube.box.fill", tint: (0x2F6DB0, 0x84B4E8))
    private static let compiled = Glyph(symbol: "gearshape.2.fill", tint: (0xC0621F, 0xF0A462))
    private static let apple = Glyph(symbol: "hammer.fill", tint: (0x5662CF, 0xA1AAF6))
    private static let jvm = Glyph(symbol: "cup.and.saucer.fill", tint: (0x8A5A2E, 0xD6AB7E))
    private static let system = Glyph(symbol: "mug.fill", tint: (0xA8701A, 0xE7BA68))
    private static let runtime = Glyph(symbol: "globe", tint: (0x23879D, 0x7FD0E0))
    private static let agent = Glyph(symbol: "sparkles", tint: (0x6A52C7, 0xB7A6F6))
    private static let model = Glyph(symbol: "cube.transparent.fill", tint: (0x3E7F6A, 0x8ED0B5))
    private static let editor = Glyph(symbol: "chevron.left.forwardslash.chevron.right", tint: (0x2F6DB0, 0x84B4E8))
    private static let device = Glyph(symbol: "iphone", tint: (0x5662CF, 0xA1AAF6))
    private static let android = Glyph(symbol: "iphone", tint: (0x3E7F6A, 0x8ED0B5))
    private static let disk = Glyph(symbol: "externaldrive.fill", tint: (0x23879D, 0x7FD0E0))

    private static let glyphs: [String: Glyph] = [
        "claude": agent, "codex": agent, "gemini": agent, "opencode": agent, "antigravity": agent,
        "ollama": model, "huggingface": Glyph(symbol: "face.smiling.inverse", tint: (0xB97A10, 0xF2C352)), "lmstudio": model,
        "dev.npm": javaScript, "dev.pnpm": javaScript, "dev.yarn": javaScript, "dev.bun": javaScript,
        "dev.pip": python, "dev.uv": python,
        "dev.cargo": compiled, "dev.goBuild": compiled,
        "dev.xcode": apple, "dev.swiftpm": apple, "dev.cocoapods": apple,
        "dev.simulator": device, "dev.simulatorDevices": device, "dev.xcodeDeviceSupport": device,
        "dev.xcodePreviews": apple, "dev.carthage": apple,
        "dev.xcodeArchives": Glyph(symbol: "archivebox.fill", tint: (0x5662CF, 0xA1AAF6)),
        "cursor": agent, "windsurf": agent, "trae": agent, "traeCN": agent,
        "llamacpp": model, "whisper": model, "torchhub": model,
        "dev.hfXet": Glyph(symbol: "face.smiling.inverse", tint: (0xB97A10, 0xF2C352)),
        "dev.deno": javaScript, "dev.nodeGyp": javaScript, "dev.preCommit": python,
        "dev.composer": Glyph(symbol: "shippingbox.fill", tint: (0x6A52C7, 0xB7A6F6)),
        "dev.pub": Glyph(symbol: "shippingbox.fill", tint: (0x23879D, 0x7FD0E0)),
        "dev.maven": jvm, "dev.jetbrains": Glyph(symbol: "hammer.fill", tint: (0x8A5A2E, 0xD6AB7E)),
        "dev.vscode": editor,
        "dev.puppeteer": runtime, "dev.cypress": runtime,
        "dev.androidCache": android, "dev.androidSystemImages": android, "dev.androidAVD": android,
        "dev.docker": disk, "dev.orbstack": disk, "dev.colima": disk,
        "dev.gradle": jvm, "dev.homebrew": system,
        "dev.electron": Glyph(symbol: "atom", tint: (0x23879D, 0x7FD0E0)), "dev.playwright": runtime,
    ]

    static func glyph(for entry: AISpaceEntry) -> Glyph {
        if entry.kind == .worktrees { return Glyph(symbol: "arrow.triangle.branch", tint: (0x3E7F6A, 0x8ED0B5)) }
        if entry.kind == .processes { return Glyph(symbol: "bolt.horizontal.fill", tint: (0xC0621F, 0xF0A462)) }
        return glyphs[entry.id] ?? (entry.kind == .models ? model : entry.kind == .tool ? agent : Glyph(symbol: "folder.fill", tint: (0x5B6B86, 0xA3B0C6)))
    }

    @MainActor private static var cache: [String: NSImage?] = [:]

    @MainActor static func appIcon(for id: String) -> NSImage? {
        if let cached = cache[id] { return cached }
        let icon = apps[id].flatMap(resolve)
        cache[id] = icon
        return icon
    }

    @MainActor private static func resolve(_ app: (ids: [String], names: [String])) -> NSImage? {
        let workspace = NSWorkspace.shared
        for id in app.ids {
            if let url = workspace.urlForApplication(withBundleIdentifier: id),
               app.names.contains(url.deletingPathExtension().lastPathComponent) {
                return workspace.icon(forFile: url.path)
            }
        }
        let folders = [URL(fileURLWithPath: "/Applications"),
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for name in app.names {
            for folder in folders {
                let url = folder.appendingPathComponent(name + ".app")
                if FileManager.default.fileExists(atPath: url.path) { return workspace.icon(forFile: url.path) }
            }
        }
        return nil
    }

    /// An SF Symbol for a row, from what the part holds.
    static func symbol(for leaf: AISpaceLeaf) -> String {
        if leaf.id.hasPrefix("model:") { return "cube" }
        if leaf.id.hasPrefix("dev.") { return leaf.safety == .protected ? "externaldrive" : "folder" }
        if leaf.safety == .unknown { return "questionmark.folder" }
        let part = leaf.id.split(separator: ":").first.map { $0.split(separator: ".").last.map(String.init) ?? "" } ?? ""
        if leaf.id.contains(".sessions") || leaf.id == "gemini.tmp" { return "bubble.left.and.bubble.right" }
        switch part.lowercased() {
        case "filehistory", "snapshots": return "clock.arrow.circlepath"
        case "prompthistory", "history": return "keyboard"
        case "debug", "log", "logs", "tooloutput": return "doc.text"
        case "webcache", "codecache", "cacheddata", "gpucache", "graphitecache", "dawncache", "webgpucache": return "archivebox"
        case "user", "preferences", "localstate": return "gearshape"
        case "cookies", "localstorage", "sessionstorage", "machineid": return "key"
        case "telemetry": return "antenna.radiowaves.left.and.right"
        case "cache", "plugincache", "pastecache", "statsig": return "archivebox"
        case "shellsnapshots": return "terminal"
        case "tmp", "tmpdir": return "hourglass"
        case "images": return "photo"
        case "computeruse": return "cursorarrow.rays"
        case "oldreleases", "packages": return "shippingbox"
        case "plugins", "extensions", "commands": return "puzzlepiece.extension"
        case "skills": return "wand.and.stars"
        case "backups": return "externaldrive"
        case "todos": return "checklist"
        case "settings", "settingslocal", "config": return "gearshape"
        case "memory", "memories", "agents": return "brain"
        case "credentials", "auth", "mcpauth", "oauth", "accounts": return "key"
        case "threads", "state", "database", "storage": return "cylinder"
        case "archived": return "archivebox.fill"
        case "worktrees", "repos", "project": return "arrow.triangle.branch"
        default: return "doc"
        }
    }
}

/// A source's icon at a given size.
struct AISpaceIcon: View {
    let entry: AISpaceEntry
    var side: CGFloat = 30

    var body: some View {
        if let icon = AISpaceIcons.appIcon(for: entry.id) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            let glyph = AISpaceIcons.glyph(for: entry)
            let tint = Theme.glyphTint(glyph.tint)
            Image(systemName: glyph.symbol)
                .font(.system(size: side * 0.44, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: side * 0.26, style: .continuous).fill(tint.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: side * 0.26, style: .continuous).strokeBorder(tint.opacity(0.18)))
                .accessibilityHidden(true)
        }
    }
}
