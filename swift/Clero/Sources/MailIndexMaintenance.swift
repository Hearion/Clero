import AppKit
import Darwin
import Foundation

enum MailIndexMaintenance {
    @MainActor
    static func optimize(in home: URL, report: (URL) -> Void) async throws -> Bool {
        guard try await vacuum(in: home) else { return false }
        let mailDirectory = home.appendingPathComponent("Library/Mail", isDirectory: true)
        report(mailDirectory)
        let result = try await ProcessCommand.run(URL(fileURLWithPath: "/usr/bin/mdimport"),
                                                   arguments: [mailDirectory.path], timeout: 600)
        guard result.status == 0 else {
            throw CommandFailure("邮件数据库已整理，Spotlight 导入请求失败。\(result.error)")
        }
        return true
    }

    static func vacuum(in home: URL) async throws -> Bool {
        let index = try await Task.detached(priority: .utility) { try envelopeIndex(in: home) }.value
        guard let index else { return false }
        // The SQLite CLI's no-follow mode needs the physical spelling even for /tmp and /var.
        let canonical = try index.url.withUnsafeFileSystemRepresentation { path in
            guard let path, let resolved = realpath(path, nil) else { throw CommandFailure("无法定位邮件索引。") }
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved))
        }
        var database = URLComponents(url: canonical, resolvingAgainstBaseURL: false)
        database?.queryItems = [URLQueryItem(name: "mode", value: "rw")]
        guard let databasePath = database?.url?.absoluteString else {
            throw CommandFailure("无法打开邮件索引数据库。")
        }

        let result = try await ProcessCommand.run(URL(fileURLWithPath: "/usr/bin/sqlite3"),
                                                   arguments: ["-init", "/dev/null", "-batch", "-bail", "-nofollow",
                                                               "-cmd", ".timeout 5000", databasePath, "VACUUM;"],
                                                   timeout: 7_200,
                                                   validateBeforeLaunching: {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty else {
                throw CommandFailure("请退出“邮件”，然后重新运行加速邮件。")
            }
            guard FileIdentity(index.url) == index.identity else {
                throw CommandFailure("邮件索引的位置已变化。请重试。")
            }
        })
        guard result.status == 0 else {
            let detail = result.error.isEmpty ? "请检查邮件索引的访问权限。" : result.error
            throw CommandFailure("未能整理邮件索引。\(detail)")
        }
        return true
    }

    private static func envelopeIndex(in home: URL) throws -> (url: URL, identity: FileIdentity)? {
        // Ventura and later use V10. Other version folders may contain old or migrated mail stores.
        let index = home.resolvingSymlinksInPath().appendingPathComponent("Library/Mail/V10/MailData/Envelope Index").standardizedFileURL
        do {
            let values = try index.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true, let identity = FileIdentity(index), !identity.isDirectory else {
                throw CommandFailure("邮件索引不是可直接访问的数据库文件。")
            }
            return (index, identity)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw CommandFailure("Clero 无法读取邮件索引。请在系统设置中为 Clero 开启完全磁盘访问权限。")
        }
    }
}
