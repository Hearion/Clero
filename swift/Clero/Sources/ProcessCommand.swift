import Darwin
import Foundation

struct CommandResult {
    let status: Int32
    let data: Data
    let error: String
}

enum ProcessCommand {
    static func run(_ executable: URL, arguments: [String], environment: [String: String] = [:],
                    timeout: TimeInterval? = nil,
                    validateBeforeLaunching: (@Sendable () throws -> Void)? = nil) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try execute(executable, arguments: arguments, environment: environment, timeout: timeout,
                                validateBeforeLaunching: validateBeforeLaunching)
                })
            }
        }
    }

    private static func execute(_ executable: URL, arguments: [String], environment: [String: String],
                                timeout: TimeInterval?, validateBeforeLaunching: (() throws -> Void)?) throws -> CommandResult {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("clero-command-\(UUID().uuidString)")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let outputFile = scratch.appendingPathComponent("output")
        let errorFile = scratch.appendingPathComponent("error")
        try Data().write(to: outputFile)
        try Data().write(to: errorFile)
        let output = try FileHandle(forWritingTo: outputFile)
        let errors = try FileHandle(forWritingTo: errorFile)
        defer {
            try? output.close()
            try? errors.close()
        }

        let command = Process()
        command.executableURL = executable
        command.arguments = arguments
        command.environment = ProcessInfo.processInfo.environment.merging(environment) { _, override in override }
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = output
        command.standardError = errors
        let completed = DispatchSemaphore(value: 0)
        command.terminationHandler = { _ in completed.signal() }
        try validateBeforeLaunching?()
        try command.run()
        if let timeout, completed.wait(timeout: .now() + timeout) == .timedOut {
            if command.isRunning { command.terminate() }
            if completed.wait(timeout: .now() + 2) == .timedOut, command.isRunning {
                kill(command.processIdentifier, SIGKILL)
            }
            command.waitUntilExit()
            throw CommandFailure("命令执行超时。")
        }
        command.waitUntilExit()
        let size = try outputFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 4 * 1_024 * 1_024 || timeout == nil else {
            throw CommandFailure("命令输出超出 4 MB。")
        }
        let stderr = try FileHandle(forReadingFrom: errorFile)
        defer { try? stderr.close() }
        let length = try errorFile.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if length > 6_144 { try stderr.seek(toOffset: UInt64(length - 6_144)) }
        let tail = try stderr.read(upToCount: 6_144) ?? Data()
        let error = String(decoding: tail, as: UTF8.self)
            .split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
        let data = size <= 4 * 1_024 * 1_024 ? try Data(contentsOf: outputFile) : Data()
        return CommandResult(status: command.terminationStatus, data: data, error: error)
    }
}


struct BundleVersion: Comparable {
    private let components: [String]
    private let suffix: String

    init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") { value.removeFirst() }
        if let metadata = value.firstIndex(of: "+") { value = String(value[..<metadata]) }
        let core = value.prefix { character in
            character == "." || character.asciiValue.map { (48...57).contains($0) } == true
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !core.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var normalized = parts.map { String($0.drop(while: { $0 == "0" })) }
        while normalized.last == "" { normalized.removeLast() }
        components = normalized
        suffix = value.dropFirst(core.count).trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
    }

    static func < (left: Self, right: Self) -> Bool {
        for index in 0..<max(left.components.count, right.components.count) {
            let a = index < left.components.count ? left.components[index] : ""
            let b = index < right.components.count ? right.components[index] : ""
            if a.count != b.count { return a.count < b.count }
            if a != b { return a < b }
        }
        if left.suffix.isEmpty != right.suffix.isEmpty { return !left.suffix.isEmpty }
        let phases = ["dev", "alpha", "a", "beta", "b", "pre", "preview", "rc"]
        func order(_ suffix: String) -> Int? {
            phases.firstIndex(of: String(suffix.prefix { $0.isLetter }))
        }
        if let a = order(left.suffix), let b = order(right.suffix), a != b { return a < b }
        return left.suffix.compare(right.suffix, options: .numeric, locale: Locale(identifier: "en_US_POSIX")) == .orderedAscending
    }
}

struct CommandFailure: LocalizedError {
    let errorDescription: String?
    let requiresInventoryRefresh: Bool

    init(_ title: String, requiresInventoryRefresh: Bool = false) {
        errorDescription = title
        self.requiresInventoryRefresh = requiresInventoryRefresh
    }
}
