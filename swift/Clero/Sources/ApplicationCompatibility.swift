import Darwin
import Foundation

struct ApplicationCompatibility: OptionSet, Hashable {
    let rawValue: UInt8

    static let legacy32Bit = Self(rawValue: 1 << 0)
    static let launchServicesFlag = Self(rawValue: 1 << 1)

    static func inspectExecutable(at url: URL, info: [String: Any]? = nil) -> Self {
        // Asked of the executable file, not of a cached `Bundle`, so an app updated in place is read again.
        let executable = BundleInfo.executableURL(at: url, info: info)
        let numbers = executable.flatMap { CFBundleCopyExecutableArchitecturesForURL($0 as CFURL) }
        let architectures = Set((numbers as? [NSNumber] ?? []).map(\.int32Value))
        let legacy: Set<Int32> = [CPU_TYPE_I386, CPU_TYPE_POWERPC]
        let modern: Set<Int32> = [CPU_TYPE_X86_64, CPU_TYPE_POWERPC64]
        return !architectures.isDisjoint(with: legacy) && architectures.isDisjoint(with: modern) ? .legacy32Bit : []
    }

    /// Paths Launch Services has flagged as incompatible. The dump runs to tens of megabytes, so it is parsed
    /// as it arrives and the result is kept for a few minutes. A dump that fails or times out keeps the
    /// previous answer, so the flags do not come and go between scans.
    static func registeredIncompatibilities() -> Set<String> {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let read = registryRead, Date().timeIntervalSince(read) < registryLifetime { return registry }
        if let fresh = dumpRegistry() {
            registry = fresh
            registryRead = Date()
        }
        return registry
    }

    private static let registryLock = NSLock()
    private static let registryLifetime: TimeInterval = 300
    nonisolated(unsafe) private static var registry: Set<String> = []
    nonisolated(unsafe) private static var registryRead: Date?

    private static func dumpRegistry() -> Set<String>? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        process.arguments = ["-dump"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: timeout)
        defer { timeout.cancel() }
        let handle = pipe.fileHandleForReading
        var parser = RegistryParser()
        var pending = Data()
        while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                parser.read(pending[start..<newline])
                start = pending.index(after: newline)
            }
            pending.removeSubrange(..<start)
        }
        parser.read(pending)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return parser.incompatible
    }

    /// Reads the dump one line at a time and keeps only each bundle's path and flags.
    private struct RegistryParser {
        private static let pathKey = Data("path:".utf8)
        private static let flagsKey = Data("bundle flags:".utf8)
        // The bundle flag is separate from the similarly named item flags in the dump.
        private static let incompatibleBundleFlag: UInt64 = 1 << 14
        private var path: String?
        private var registered: [String: Bool] = [:]

        var incompatible: Set<String> {
            Set(registered.compactMap { path, incompatible in incompatible ? path : nil })
        }

        mutating func read(_ line: Data) {
            if line.starts(with: Self.pathKey) {
                let value = String(decoding: line.dropFirst(Self.pathKey.count), as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
                if let opening = value.lastIndex(of: "("), ApplicationCompatibility.terminalHex(in: value) != nil {
                    path = String(value[..<opening]).trimmingCharacters(in: .whitespaces)
                } else {
                    path = value
                }
            } else if line.starts(with: Self.flagsKey), let value = path {
                path = nil
                guard value.hasPrefix("/"),
                      let flags = ApplicationCompatibility.terminalHex(in: String(decoding: line, as: UTF8.self)) else { return }
                let canonical = URL(fileURLWithPath: value).standardizedFileURL.resolvingSymlinksInPath().path
                let flagged = (flags & Self.incompatibleBundleFlag) != 0
                registered[canonical] = (registered[canonical] ?? true) && flagged
            }
        }
    }

    private static func terminalHex(in value: String) -> UInt64? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.last == ")", let opening = trimmed.lastIndex(of: "(") else { return nil }
        let digits = trimmed[trimmed.index(after: opening)..<trimmed.index(before: trimmed.endIndex)]
        let hex = digits.hasPrefix("0x") ? digits.dropFirst(2) : digits
        return UInt64(hex, radix: 16)
    }
}

/// Bundle metadata read from disk on every call. `Bundle(url:)` instances are cached per path and keep the
/// Info.plist they first loaded, so an app updated in place while Clero stays open would report old values.
enum BundleInfo {
    static func read(at bundle: URL) -> [String: Any]? {
        if let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any] {
            return info
        }
        // Flat and versioned bundles keep their Info.plist elsewhere. This also reads the files directly.
        return CFBundleCopyInfoDictionaryInDirectory(bundle as CFURL) as? [String: Any]
    }

    static func identifier(at bundle: URL) -> String? {
        read(at: bundle)?["CFBundleIdentifier"] as? String
    }

    /// The main executable, when it exists. `info` saves a second read for callers that already have it.
    static func executableURL(at bundle: URL, info: [String: Any]? = nil) -> URL? {
        let declared = (info ?? read(at: bundle))?["CFBundleExecutable"] as? String
        let name = declared.flatMap { $0.isEmpty ? nil : $0 } ?? bundle.deletingPathExtension().lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        let candidates = [bundle.appendingPathComponent("Contents/MacOS"), bundle].map { $0.appendingPathComponent(name) }
        return candidates.first {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
    }
}
