import Darwin
import Foundation

/// Apps placed by an installer package belong to root, so the user's own account can neither move them to the
/// Trash nor delete them, whatever privacy grants Clero has. Clero's privileged helper hands the bundle to the
/// user, after which the ordinary removal works. The helper is authorized once, from the permission page or
/// the first time it is needed; builds without it ask for the administrator password each time instead.
enum AdministratorOwnership {
    /// True for an app bundle another account owns: removing it needs an administrator, not App Management.
    static func isNeeded(for target: RemovalTarget) -> Bool {
        guard target.url.pathExtension == "app", target.identity.isDirectory else { return false }
        var info = stat()
        return lstat(target.url.path, &info) == 0 && info.st_uid != getuid()
    }

    /// Hands the bundle to the current user. `recursive` also covers the folders inside it, which deleting
    /// in place needs; moving to the Trash only needs the bundle folder itself.
    /// Returns false when the user dismissed the authorization. Must not run on the main thread.
    static func take(_ target: RemovalTarget, recursive: Bool) throws -> Bool {
        guard target.isCurrent else { throw Failure("应用的位置已变化，请重新检查移除项目。") }
        switch throughHelper(target, recursive: recursive) {
        case .taken: return true
        case .cancelled: return false
        case .unavailable: break
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", authorization, "--", transaction, "clero-ownership", target.url.path,
                             "\(target.identity.device):\(target.identity.inode)", String(getuid()),
                             recursive ? "contents" : "bundle"]
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason = StartupDaemon.scriptFailure(output)
            throw Failure(reason.isEmpty ? "无法取得管理员授权。" : reason)
        }
        return output != cancelled
    }

    private enum HelperOutcome { case taken, cancelled, unavailable }

    /// Installs the helper when it is missing (one administrator prompt), then lets it do the work.
    /// Anything that goes wrong other than the user declining falls back to the password prompt.
    private static func throughHelper(_ target: RemovalTarget, recursive: Bool) -> HelperOutcome {
        let path = target.url.path, identity = target.identity
        let finished = DispatchSemaphore(value: 0)
        var outcome = HelperOutcome.unavailable
        Task { @MainActor in
            defer { finished.signal() }
            do {
                let helper = try await MaintenanceAgentClient.connect(userID: getuid()) {}
                let result = try await helper.takeOwnership(of: path, device: identity.device, inode: identity.inode,
                                                            contents: recursive)
                if result.status == 0 { outcome = .taken }
            } catch is MaintenanceAgentInstallation.Cancelled {
                outcome = .cancelled
            } catch {}
        }
        finished.wait()
        return outcome
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let cancelled = "cancelled"

    private static let authorization = """
    on run argv
        set commandLine to "/bin/sh -c"
        repeat with argumentValue in argv
            set commandLine to commandLine & " " & quoted form of (contents of argumentValue)
        end repeat
        try
            do shell script commandLine with prompt "Clero 需要管理员授权，才能移除由安装器安装的应用。" with administrator privileges
        on error errorText number errorNumber
            if errorNumber is -128 then return "\(cancelled)"
            error errorText number errorNumber
        end try
    end run
    """

    // Runs as root, so it checks again that the path is still the very bundle the user reviewed, and never
    // follows a symbolic link, neither at the bundle nor inside it.
    private static let transaction = #"""
    export LC_ALL=C
    path=$1 identity=$2 owner=$3 scope=$4
    fail() { printf '%s\n' "$*" >&2; exit 1; }
    case "$path" in /*.app) ;; *) fail "只能移除应用程序。" ;; esac
    case "$owner" in ''|*[!0-9]*) fail "用户无效。" ;; esac
    [ ! -L "$path" ] && [ -d "$path" ] && [ "$(/usr/bin/stat -f '%d:%i' "$path")" = "$identity" ] ||
        fail "应用的位置已变化，请重新检查移除项目。"
    # Deleting a file needs its folder, not the file, so only folders change hands: a hard link planted in
    # the bundle can then never hand a system file over. Children go first, while their parents are still
    # another account's and cannot be swapped.
    if [ "$scope" = contents ]; then
        /usr/bin/find -P "$path" -depth -mindepth 1 -type d -exec /usr/sbin/chown -h "$owner" {} + \
            -exec /bin/chmod -h u+rwx {} + || fail "无法更改应用内容的所有者。"
    fi
    /usr/sbin/chown -h "$owner" "$path" && /bin/chmod -h u+rwx "$path" || fail "无法更改应用的所有者。"
    """#
}
