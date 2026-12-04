import Darwin
import Foundation

struct ProcessOwnedLock: Hashable, Sendable {
    private let url: URL
    private let pid: pid_t
    private let appBundle: URL

    init?(at url: URL, appBundles: [URL]) {
        guard let pid = Self.readPID(at: url),
              let appBundle = Self.owner(of: pid, among: appBundles) else { return nil }
        self.url = url
        self.pid = pid
        self.appBundle = appBundle
    }

    var isCurrent: Bool {
        guard Self.readPID(at: url) == pid else { return false }
        if kill(pid, 0) == -1, errno == ESRCH { return true }
        return Self.owner(of: pid, among: [appBundle]) != nil
    }

    private static func readPID(at url: URL) -> pid_t? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else { return nil }
        var data = [UInt8](repeating: 0, count: 32)
        let bytesRead = read(descriptor, &data, data.count)
        guard bytesRead > 0, bytesRead < data.count else { return nil }
        let text = String(decoding: data.prefix(bytesRead), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.allSatisfy({ (48...57).contains($0) }), let pid = pid_t(text), pid > 1 else { return nil }
        return pid
    }

    private static func owner(of process: pid_t, among appBundles: [URL]) -> URL? {
        let prefixes = appBundles.map { ($0, $0.resolvingSymlinksInPath().path + "/Contents/") }
        // sys/proc_info.h defines PROC_PIDPATHINFO_MAXSIZE as 4 * MAXPATHLEN.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var pid = process
        for _ in 0..<32 {
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return nil }
            let executable = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
            if let app = prefixes.first(where: { executable.hasPrefix($0.1) })?.0 { return app }

            var info = proc_bsdinfo()
            let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected) == expected,
                  info.pbi_ppid > 1, let parent = pid_t(exactly: info.pbi_ppid), parent != pid else { return nil }
            pid = parent
        }
        return nil
    }
}
