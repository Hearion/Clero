import Foundation

func fileSizeRangeTitle(_ bytes: Int64) -> String {
    switch bytes {
    case ..<100_000: return "小于 100 KB"
    case ..<1_000_000: return "从 100 KB 到 1 MB"
    case ..<10_000_000: return "从 1 MB 到 10 MB"
    case ..<100_000_000: return "从 10 MB 到 100 MB"
    case ..<1_000_000_000: return "从 100 MB 到 1 GB"
    default: return "大于 1 GB"
    }
}

func fileDateRangeTitle(_ date: Date?, now: Date, calendar: Calendar) -> String {
    guard let date else { return "其他" }
    let start = calendar.startOfDay(for: date)
    let today = calendar.startOfDay(for: now)
    let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
    switch days {
    case ...0: return "今天"
    case 1: return "昨天"
    case 2...7: return "前 7 天"
    case 8...30: return "前 30 天"
    default: break
    }
    let year = calendar.component(.year, from: date)
    guard year == calendar.component(.year, from: now) else { return String(year) }
    return date.formatted(.dateTime.month(.wide).locale(Locale(identifier: "zh-Hans")))
}

struct FileCounts: Hashable {
    var files = 0
    var folders = 0

    var total: Int { files + folders }

    var summary: String {
        if folders == 0 { return "\(files.formatted()) 个文件" }
        if files == 0 { return "\(folders.formatted()) 个文件夹" }
        return "\(files.formatted()) 个文件和 \(folders.formatted()) 个文件夹"
    }

    mutating func add(_ other: Self) {
        files += other.files
        folders += other.folders
    }
}

struct FileMeasurement {
    static let sizeKeys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
    static let inventoryKeys = sizeKeys.union([.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])

    var bytes: Int64 = 0
    var counts = FileCounts()

    static func read(at url: URL, using manager: FileManager, inventoryRoot: URLResourceValues? = nil) -> Self {
        let root = inventoryRoot ?? (try? url.resourceValues(forKeys: sizeKeys))
        if root?.isRegularFile == true {
            return Self(bytes: Int64(root?.totalFileAllocatedSize ?? 0),
                        counts: inventoryRoot == nil ? FileCounts() : FileCounts(files: 1))
        }

        var measurement = Self()
        if let inventoryRoot {
            measurement.counts = inventoryRoot.isDirectory == true ? FileCounts(folders: 1) : FileCounts(files: 1)
        }
        let countDescendants = inventoryRoot != nil && root?.isPackage != true
        let keys = countDescendants ? inventoryKeys : sizeKeys
        guard let entries = manager.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else {
            return measurement
        }

        var packageLevel: Int?
        for case let item as URL in entries {
            guard let values = try? item.resourceValues(forKeys: keys) else { continue }
            if values.isRegularFile == true {
                measurement.bytes += Int64(values.totalFileAllocatedSize ?? 0)
            }
            guard countDescendants else { continue }
            let level = entries.level
            // Keep measuring bytes inside packages while counting each package as a single item.
            if let packageLevel, level > packageLevel { continue }
            packageLevel = nil
            if values.isDirectory == true && values.isSymbolicLink != true {
                measurement.counts.folders += 1
                if values.isPackage == true { packageLevel = level }
            } else {
                measurement.counts.files += 1
            }
        }
        return measurement
    }
}
