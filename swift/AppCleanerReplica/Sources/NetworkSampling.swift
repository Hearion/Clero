import Darwin
import Foundation

struct NetworkBytes: Codable, Equatable {
    var received: Int64 = 0
    var sent: Int64 = 0

    var total: Int64 { Self.sum(received, sent) }

    static func += (left: inout Self, right: Self) {
        left.received = sum(left.received, right.received)
        left.sent = sum(left.sent, right.sent)
    }

    func perSecond(_ interval: TimeInterval) -> Self {
        func rate(_ bytes: Int64) -> Int64 {
            let value = (Double(bytes) / max(0.1, interval)).rounded()
            return value >= Double(Int64.max) ? .max : Int64(value)
        }
        return Self(received: rate(received), sent: rate(sent))
    }

    private static func sum(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : value
    }
}

struct NetworkProcess {
    let parent: Int32
    let executable: String
}

struct NetworkSample {
    let date: Date
    let interval: TimeInterval?
    let bytes: [Int32: NetworkBytes]
    let processes: [Int32: NetworkProcess]
    let applications: [String: NetworkApplication]
}

enum NetworkSampling {
    final class Session: @unchecked Sendable {
        fileprivate let process: Process
        fileprivate let readerFinished = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var samples: [NetworkSample] = []

        fileprivate init(process: Process) {
            self.process = process
        }

        fileprivate func enqueue(_ sample: NetworkSample) {
            lock.lock()
            defer { lock.unlock() }
            samples.append(sample)
        }

        func takeSamples() -> [NetworkSample] {
            lock.lock()
            defer { lock.unlock() }
            let pending = samples
            samples.removeAll()
            return pending
        }

        func stopAndTakeSamples() -> [NetworkSample] {
            NetworkSampling.stop(process)
            _ = readerFinished.wait(timeout: .now() + .milliseconds(1500))
            return takeSamples()
        }
    }

    static func start(onSamples: @escaping () -> Void, onStop: @escaping () -> Void) throws -> Session {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        child.arguments = ["-P", "-n", "-x", "-d", "-J", "bytes_in,bytes_out", "-L", "0", "-s", "1"]
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice

        // nettop block-buffers CSV written to a pipe. A raw terminal keeps the sample cadence.
        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { throw posixError() }
        let source = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? terminal.close() }
        guard fcntl(master, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(slave, F_SETFD, FD_CLOEXEC) != -1 else { throw posixError() }
        var attributes = termios()
        guard tcgetattr(slave, &attributes) == 0 else { throw posixError() }
        cfmakeraw(&attributes)
        guard tcsetattr(slave, TCSANOW, &attributes) == 0 else { throw posixError() }
        child.standardOutput = terminal
        try child.run()

        let session = Session(process: child)
        DispatchQueue.global(qos: .utility).async {
            var parser = Parser()
            defer {
                if let sample = parser.finish() { session.enqueue(sample) }
                try? source.close()
                session.readerFinished.signal()
                onStop()
            }
            var pending = Data()
            var chunk = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = chunk.withUnsafeMutableBytes { bytes in
                    Darwin.read(source.fileDescriptor, bytes.baseAddress, bytes.count)
                }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                pending.append(contentsOf: chunk.prefix(count))
                var consumed = pending.startIndex
                for end in pending.indices where pending[end] == 10 {
                    let line = String(decoding: pending[consumed..<end], as: UTF8.self)
                    if let sample = parser.consume(line) {
                        session.enqueue(sample)
                        onSamples()
                    }
                    consumed = pending.index(after: end)
                }
                pending.removeSubrange(pending.startIndex..<consumed)
                if pending.count > 65_536 { pending.removeAll(keepingCapacity: true) }
            }
        }
        return session
    }

    private static func stop(_ child: Process) {
        guard child.isRunning else { return }
        let pid = child.processIdentifier
        let start = childStartTime(pid)
        child.terminate()
        guard let start else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            // Escalate only if the original child still belongs to this process.
            guard child.isRunning, let current = childStartTime(pid), current == start else { return }
            _ = kill(pid, SIGKILL)
        }
    }

    private static func childStartTime(_ pid: pid_t) -> (UInt64, UInt64)? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_ppid == UInt32(getpid()) else { return nil }
        return (info.pbi_start_tvsec, info.pbi_start_tvusec)
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    private struct Parser {
        private struct Frame {
            let date: Date
            let uptime: TimeInterval
            let interval: TimeInterval?
            let receivedFirst: Bool
            let processes: [Int32: NetworkProcess]
            let applications: [String: NetworkApplication]
            var counts: [Int32: NetworkBytes] = [:]

            var sample: NetworkSample {
                NetworkSample(date: date, interval: interval, bytes: counts, processes: processes, applications: applications)
            }
        }

        private var frame: Frame?

        mutating func consume(_ line: String) -> NetworkSample? {
            let row = line.hasSuffix(",") ? line.dropLast() : line[...]
            if row == "time,,bytes_in,bytes_out" || row == "time,,bytes_out,bytes_in" {
                return beginFrame(at: Date(), uptime: ProcessInfo.processInfo.systemUptime,
                                  receivedFirst: row == "time,,bytes_in,bytes_out", snapshot: Self.processList)
            }

            guard let receivedFirst = frame?.receivedFirst, frame?.interval != nil,
                  let lastSeparator = row.lastIndex(of: ","),
                  let second = Int64(row[row.index(after: lastSeparator)...]), second >= 0,
                  let middle = row[..<lastSeparator].lastIndex(of: ","),
                  let first = Int64(row[row.index(after: middle)..<lastSeparator]), first >= 0,
                  first != 0 || second != 0,
                  let pidSeparator = row[..<middle].lastIndex(of: "."),
                  let pid = Int32(row[row.index(after: pidSeparator)..<middle].trimmingCharacters(in: CharacterSet(charactersIn: "\""))),
                  pid > 0 else { return nil }
            frame?.counts[pid, default: .init()] += receivedFirst ? .init(received: first, sent: second)
                                                                : .init(received: second, sent: first)
            return nil
        }

        mutating func finish() -> NetworkSample? {
            defer { frame = nil }
            guard let frame, frame.interval != nil, !frame.counts.isEmpty else { return nil }
            return frame.sample
        }

        private mutating func beginFrame(at date: Date, uptime: TimeInterval, receivedFirst: Bool,
                                         snapshot: () -> [Int32: NetworkProcess]) -> NetworkSample? {
            let previous = frame
            // nettop emits cumulative counters first. Subsequent deltas end at this header.
            let interval = previous.map { previous in
                let elapsed = uptime - previous.uptime
                return elapsed < 0.5 ? 1 : elapsed
            }
            let processes = interval == nil ? [:] : snapshot()
            let paths = Set(processes.values.compactMap { NetworkApplication.enclosingBundle($0.executable) })
            let applications = Dictionary(uniqueKeysWithValues: paths.map { ($0, NetworkApplication.observe(at: $0)) })
            frame = Frame(date: date, uptime: uptime, interval: interval, receivedFirst: receivedFirst,
                          processes: processes, applications: applications)
            return previous?.sample
        }

        private static func processList() -> [Int32: NetworkProcess] {
            let command = Process()
            command.executableURL = URL(fileURLWithPath: "/bin/ps")
            command.arguments = ["-axww", "-o", "pid=,ppid=,comm="]
            let pipe = Pipe()
            command.standardOutput = pipe
            command.standardError = FileHandle.nullDevice
            guard (try? command.run()) != nil else { return [:] }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            guard command.terminationStatus == 0 else { return [:] }
            return String(decoding: output, as: UTF8.self).split(separator: "\n").reduce(into: [:]) { result, line in
                let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
                guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { return }
                result[pid] = NetworkProcess(parent: parent, executable: fields[2].trimmingCharacters(in: .whitespaces))
            }
        }
    }
}
