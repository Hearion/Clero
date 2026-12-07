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

    private static let outputLimit = 4 * 1_024 * 1_024
    private static let errorTail = 6_144

    /// Output is read from pipes in memory: commands run on every scan (ps, lsof, git), and spooling them
    /// through files meant a folder, two files and a delete on the disk for each one.
    private static func execute(_ executable: URL, arguments: [String], environment: [String: String],
                                timeout: TimeInterval?, validateBeforeLaunching: (() throws -> Void)?) throws -> CommandResult {
        let output = try PipeReader(limit: outputLimit, keepsTail: false)
        let errors = try PipeReader(limit: errorTail, keepsTail: true)
        defer {
            output.closeWriter()
            errors.closeWriter()
        }

        let command = Process()
        command.executableURL = executable
        command.arguments = arguments
        command.environment = ProcessInfo.processInfo.environment.merging(environment) { _, override in override }
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = output.writer
        command.standardError = errors.writer
        let completed = DispatchSemaphore(value: 0)
        command.terminationHandler = { _ in completed.signal() }
        do {
            try validateBeforeLaunching?()
            try command.run()
        } catch {
            output.discard()
            errors.discard()
            throw error
        }
        // The child has its own copies now; without closing ours the reads would never see the end.
        output.closeWriter()
        errors.closeWriter()
        output.start()
        errors.start()
        if let timeout, completed.wait(timeout: .now() + timeout) == .timedOut {
            if command.isRunning { command.terminate() }
            if completed.wait(timeout: .now() + 2) == .timedOut, command.isRunning {
                kill(command.processIdentifier, SIGKILL)
            }
            command.waitUntilExit()
            throw CommandFailure("命令执行超时。")
        }
        command.waitUntilExit()
        // A process the command left behind may hold the pipes open; don't wait for it for long.
        let (data, overflowed) = output.finish(waiting: 2)
        guard !overflowed || timeout == nil else {
            throw CommandFailure("命令输出超出 4 MB。")
        }
        let error = String(decoding: errors.finish(waiting: 1).data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
        return CommandResult(status: command.terminationStatus, data: overflowed ? Data() : data, error: error)
    }
}

/// Drains one end of a pipe on its own thread, so a chatty command never blocks on a full pipe.
private final class PipeReader: @unchecked Sendable {
    let writer: FileHandle
    private let readDescriptor: Int32
    private var writeDescriptor: Int32
    private let limit: Int
    private let keepsTail: Bool
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var overflowed = false

    init(limit: Int, keepsTail: Bool) throws {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw CommandFailure("无法启动命令。") }
        // Close-on-exec keeps other commands started at the same time from inheriting either end.
        for descriptor in descriptors { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        readDescriptor = descriptors[0]
        writeDescriptor = descriptors[1]
        writer = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: false)
        self.limit = limit
        self.keepsTail = keepsTail
    }

    func closeWriter() {
        lock.lock()
        defer { lock.unlock() }
        if writeDescriptor >= 0 {
            close(writeDescriptor)
            writeDescriptor = -1
        }
    }

    /// For a command that never started: nothing will be read.
    func discard() {
        closeWriter()
        close(readDescriptor)
    }

    func start() {
        let thread = Thread { [self] in
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = chunk.withUnsafeMutableBytes { read(readDescriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                lock.lock()
                if keepsTail {
                    buffer.append(contentsOf: chunk[0..<count])
                    if buffer.count > limit { buffer.removeFirst(buffer.count - limit) }
                } else if !overflowed {
                    if buffer.count + count > limit {
                        overflowed = true
                        buffer = Data()
                    } else {
                        buffer.append(contentsOf: chunk[0..<count])
                    }
                }
                lock.unlock()
            }
            close(readDescriptor)
            done.signal()
        }
        thread.stackSize = 256 * 1_024
        thread.start()
    }

    /// What was read so far, once the writer side closed or `seconds` passed.
    func finish(waiting seconds: TimeInterval) -> (data: Data, overflowed: Bool) {
        _ = done.wait(timeout: .now() + seconds)
        lock.lock()
        defer { lock.unlock() }
        return (buffer, overflowed)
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
