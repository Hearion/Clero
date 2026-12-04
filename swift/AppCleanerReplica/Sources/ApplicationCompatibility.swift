import Darwin
import Foundation

struct ApplicationCompatibility: OptionSet, Hashable {
    let rawValue: UInt8

    static let legacy32Bit = Self(rawValue: 1 << 0)
    static let launchServicesFlag = Self(rawValue: 1 << 1)

    static func inspectExecutable(at url: URL) -> Self {
        let architectures = Set(Bundle(url: url)?.executableArchitectures?.map(\.int32Value) ?? [])
        let legacy: Set<Int32> = [CPU_TYPE_I386, CPU_TYPE_POWERPC]
        let modern: Set<Int32> = [CPU_TYPE_X86_64, CPU_TYPE_POWERPC64]
        return !architectures.isDisjoint(with: legacy) && architectures.isDisjoint(with: modern) ? .legacy32Bit : []
    }

    static func registeredIncompatibilities() -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
        process.arguments = ["-dump"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return [] }
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return parseRegistry(String(decoding: data, as: UTF8.self))
    }

    static func parseRegistry(_ output: String) -> Set<String> {
        // The bundle flag is separate from the similarly named item flags in the dump.
        let incompatibleBundleFlag: UInt64 = 1 << 14
        var path: String?
        var registered: [String: Bool] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("path:") {
                let value = line.dropFirst("path:".count).trimmingCharacters(in: .whitespaces)
                if let opening = value.lastIndex(of: "("), terminalHex(in: value) != nil {
                    path = String(value[..<opening]).trimmingCharacters(in: .whitespaces)
                } else {
                    path = value
                }
            } else if line.hasPrefix("bundle flags:"), let value = path {
                path = nil
                guard value.hasPrefix("/"), let flags = terminalHex(in: String(line)) else { continue }
                let canonical = URL(fileURLWithPath: value).standardizedFileURL.resolvingSymlinksInPath().path
                let flagged = (flags & incompatibleBundleFlag) != 0
                registered[canonical] = (registered[canonical] ?? true) && flagged
            }
        }
        return Set(registered.compactMap { path, incompatible in incompatible ? path : nil })
    }

    private static func terminalHex(in value: String) -> UInt64? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.last == ")", let opening = trimmed.lastIndex(of: "(") else { return nil }
        let digits = trimmed[trimmed.index(after: opening)..<trimmed.index(before: trimmed.endIndex)]
        let hex = digits.hasPrefix("0x") ? digits.dropFirst(2) : digits
        return UInt64(hex, radix: 16)
    }
}
