import AppKit
import Darwin
import Foundation

enum NetworkPeriod: String, CaseIterable, Identifiable {
    case live = "实时"
    case hour = "最近一小时"
    case today = "今天"
    case week = "本周"
    case month = "本月"

    var id: Self { self }
}

struct NetworkApplication: Codable, Hashable {
    let name: String
    let path: String?
    let bundleIdentifier: String?

    var id: String {
        guard let path else { return "macOS" }
        guard let bundleIdentifier else { return path }
        return "\(path.utf8.count):\(path)\(bundleIdentifier)"
    }

    var groupID: String { bundleIdentifier.map { "bundle:\($0)" } ?? id }

    init(name: String, path: String?, bundleIdentifier: String? = nil) {
        self.name = name
        self.path = path
        self.bundleIdentifier = bundleIdentifier.flatMap { $0.isEmpty ? nil : $0.lowercased() }
    }

    static let system = Self(name: "系统服务", path: nil)

    static func observe(at path: String, suggestedName: String? = nil) -> Self {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let name = Scanner.shared.localizedAppName(url) ?? suggestedName ?? url.deletingPathExtension().lastPathComponent
        let identifier = Scanner.shared.bundleInfo(at: url)?["CFBundleIdentifier"] as? String
        return Self(name: name, path: url.path, bundleIdentifier: identifier)
    }

    static func enclosingBundle(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var prefix = ""
        for component in path.split(separator: "/") {
            prefix += "/" + component
            let name = component.lowercased()
            if name.hasSuffix(".app") { return prefix }
            // An interpreter inside a framework may be serving its parent app.
            if [".framework", ".bundle", ".xpc", ".appex"].contains(where: { name.hasSuffix($0) }) { return nil }
        }
        return nil
    }
}

struct NetworkRow: Identifiable {
    var id: String { app.groupID }
    let app: NetworkApplication
    let paths: [String]
    let iconPath: String?
    let bytes: NetworkBytes
    let lastActivity: Date?
}

private struct NetworkArchive: Codable {
    private struct MinuteSlice: Codable {
        let start: TimeInterval
        let end: TimeInterval
        let bytes: NetworkBytes

        func fraction(from lower: TimeInterval, to upper: TimeInterval) -> Double {
            guard end > start else { return lower <= end && end <= upper ? 1 : 0 }
            return max(0, min(end, upper) - max(start, lower)) / (end - start)
        }
    }

    var apps: [String: NetworkApplication] = [:]
    var minutes: [Int: [String: NetworkBytes]] = [:]
    var days: [Int: [String: NetworkBytes]] = [:]
    var lastActivity: [String: Date] = [:]
    private var minuteSlices: [Int: [String: [MinuteSlice]]]?

    var hasSamples: Bool { !days.isEmpty }

    mutating func merge(_ additions: Self) {
        Self.merge(additions.minutes, into: &minutes)
        Self.merge(additions.days, into: &days)
        if let slices = additions.minuteSlices {
            if minuteSlices == nil { minuteSlices = [:] }
            for (minute, applications) in slices {
                for (id, samples) in applications {
                    minuteSlices?[minute, default: [:]][id, default: []].append(contentsOf: samples)
                }
            }
        }
        for (id, date) in additions.lastActivity where date >= (lastActivity[id] ?? .distantPast) {
            lastActivity[id] = date
            if let app = additions.apps[id] { apps[id] = app }
        }
    }

    private static func merge(_ additions: [Int: [String: NetworkBytes]], into buckets: inout [Int: [String: NetworkBytes]]) {
        for (bucket, entries) in additions {
            for (id, bytes) in entries { buckets[bucket, default: [:]][id, default: .init()] += bytes }
        }
    }

    mutating func record(_ frame: [String: NetworkBytes], apps: [String: NetworkApplication],
                         at date: Date, interval: TimeInterval) {
        let minute = Self.minute(date)
        let boundary = Date(timeIntervalSince1970: TimeInterval(minute) * 60)
        let start = interval > 0 && interval.isFinite ? date.addingTimeInterval(-interval) : date
        for id in frame.keys {
            self.apps[id] = apps[id]
            lastActivity[id] = max(lastActivity[id] ?? date, date)
        }
        if start < boundary && Self.minute(start) == minute - 1 {
            // nettop reports one delta for the interval. Apportion a crossing sample by time.
            let fraction = boundary.timeIntervalSince(start) / interval
            var earlier: [String: NetworkBytes] = [:]
            var later: [String: NetworkBytes] = [:]
            for (id, bytes) in frame {
                let share = Self.portion(bytes, fraction)
                earlier[id] = share
                later[id] = Self.remaining(bytes, after: share)
            }
            add(earlier, from: start, to: boundary, at: start)
            add(later, from: boundary, to: date, at: date)
        } else {
            add(frame, from: max(start, boundary), to: date, at: date)
        }
    }

    private mutating func add(_ frame: [String: NetworkBytes], from start: Date, to end: Date, at date: Date) {
        let entries = frame.filter { $0.value.total > 0 }
        guard !entries.isEmpty else { return }
        let minute = Self.minute(date)
        let day = Self.day(date)
        let boundary = Date(timeIntervalSince1970: TimeInterval(minute) * 60)
        let sampleStart = start.timeIntervalSince(boundary)
        let sampleEnd = end.timeIntervalSince(boundary)
        if minuteSlices == nil { minuteSlices = [:] }
        for (id, bytes) in entries {
            minutes[minute, default: [:]][id, default: .init()] += bytes
            days[day, default: [:]][id, default: .init()] += bytes
            minuteSlices?[minute, default: [:]][id, default: []].append(
                MinuteSlice(start: sampleStart, end: sampleEnd, bytes: bytes)
            )
        }
    }

    private static func portion(_ bytes: NetworkBytes, _ fraction: Double) -> NetworkBytes {
        func scale(_ count: Int64) -> Int64 {
            let share = Double(count) * fraction
            return share >= Double(count) ? count : Int64(share.rounded(.down))
        }
        return NetworkBytes(received: scale(bytes.received), sent: scale(bytes.sent))
    }

    private static func remaining(_ bytes: NetworkBytes, after counted: NetworkBytes) -> NetworkBytes {
        func difference(_ total: Int64, _ recorded: Int64) -> Int64 {
            let total = max(0, total)
            return total - min(total, max(0, recorded))
        }
        return NetworkBytes(received: difference(bytes.received, counted.received),
                            sent: difference(bytes.sent, counted.sent))
    }

    mutating func trim(at date: Date) {
        let minute = Self.minute(date)
        minutes = minutes.filter { minute - 60...minute ~= $0.key }
        minuteSlices = minuteSlices?.filter { minute - 60...minute ~= $0.key }
        guard let cutoff = Calendar.autoupdatingCurrent.date(byAdding: .day, value: -40, to: date) else { return }
        let firstDay = Self.day(cutoff)
        days = days.filter { $0.key >= firstDay }
        lastActivity = lastActivity.filter { $0.value >= cutoff }
        apps = apps.filter { lastActivity[$0.key] != nil }
    }

    func totals(for period: NetworkPeriod, at date: Date) -> [String: NetworkBytes] {
        let buckets: [Int: [String: NetworkBytes]]
        switch period {
        case .live:
            return [:]
        case .hour:
            return hourlyTotals(at: date)
        case .today:
            return days[Self.day(date)] ?? [:]
        case .week, .month:
            let unit: Calendar.Component = period == .week ? .weekOfYear : .month
            guard let start = Calendar.autoupdatingCurrent.dateInterval(of: unit, for: date)?.start else { return [:] }
            let first = Self.day(start)
            let last = Self.day(date)
            buckets = days.filter { first...last ~= $0.key }
        }
        return buckets.values.reduce(into: [:]) { totals, items in
            for (id, bytes) in items { totals[id, default: .init()] += bytes }
        }
    }

    private func hourlyTotals(at date: Date) -> [String: NetworkBytes] {
        let end = date.timeIntervalSince1970
        let start = end - 3600
        var totals: [String: NetworkBytes] = [:]
        for (minute, entries) in minutes {
            let boundary = TimeInterval(minute) * 60
            let lower = max(0, start - boundary)
            let upper = min(60, end - boundary)
            guard lower <= upper, lower < 60 else { continue }
            if lower == 0 && upper == 60 {
                for (id, bytes) in entries { totals[id, default: .init()] += bytes }
                continue
            }
            for (id, bytes) in entries {
                var detailed = NetworkBytes()
                var total = NetworkBytes()
                for slice in minuteSlices?[minute]?[id] ?? [] {
                    detailed += slice.bytes
                    total += Self.portion(slice.bytes, slice.fraction(from: lower, to: upper))
                }
                // Archives from older versions only locate these bytes to a minute.
                let legacy = Self.remaining(bytes, after: detailed)
                let wholeLegacyMinuteObserved = lower == 0 && (lastActivity[id].map { $0 <= date } ?? false)
                let legacyFraction = wholeLegacyMinuteObserved ? 1 : (upper - lower) / 60
                total += Self.portion(legacy, legacyFraction)
                if total.total > 0 { totals[id, default: .init()] += total }
            }
        }
        return totals
    }

    static func minute(_ date: Date) -> Int { Int(floor(date.timeIntervalSince1970 / 60)) }

    private static func day(_ date: Date) -> Int {
        let parts = Calendar.autoupdatingCurrent.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }
}

private struct NetworkArchiveStore {
    private let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/应用整理/Swift")
    private var file: URL { directory.appendingPathComponent("network-traffic.json") }

    func lock() throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("network-traffic.lock").path
        let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            Darwin.close(descriptor)
            if error == EWOULDBLOCK {
                throw NetworkMonitorError.alreadyRecording
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
        return descriptor
    }

    func load() throws -> NetworkArchive {
        do {
            return try JSONDecoder().decode(NetworkArchive.self, from: Data(contentsOf: file))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return NetworkArchive()
        }
    }

    func save(_ history: NetworkArchive) throws {
        try JSONEncoder().encode(history).write(to: file, options: .atomic)
    }
}

private enum NetworkMonitorError: LocalizedError {
    case alreadyRecording

    var errorDescription: String? { "另一个应用整理实例正在记录网络流量。" }
}

@MainActor
final class NetworkMonitor: ObservableObject {
    @Published var period: NetworkPeriod = .live {
        didSet {
            if !recording && period != .live { refreshPausedHistory() }
            else { refreshRows() }
        }
    }
    @Published private(set) var rows: [NetworkRow] = []
    @Published private(set) var recording = false
    @Published private(set) var awaitingSample = false
    @Published private(set) var error: String?
    @Published private(set) var archiveError: String?
    @Published private(set) var lastSample: Date?

    private static let preference = "recordsNetworkTraffic"
    private let storage = NetworkArchiveStore()
    private var history = NetworkArchive()
    private var pending = NetworkArchive()
    private var catalog: [String: NetworkApplication] = [:]
    private var running: [String: NetworkApplication] = [:]
    private var rates: [String: NetworkBytes] = [:]
    private var sampler: NetworkSampling.Session?
    private var watchdog: Timer?
    private var lastFrameUptime: TimeInterval = 0
    private var lease: Int32?
    private var generation = UUID()
    private var exclusions: [OrganizerExclusion] = []
    private var lastTrim: Int?
    private var lastSave = ProcessInfo.processInfo.systemUptime

    func restorePreference() {
        if UserDefaults.standard.bool(forKey: Self.preference) { start() }
    }

    func prepare() {
        if recording { refreshRows() }
        else {
            flushWhenPossible()
            load()
        }
    }

    func updateNames(from apps: [AppRecord]) {
        catalog = apps.flatMap(\.installations).reduce(into: [:]) { result, copy in
            let item = NetworkApplication(name: copy.name, path: copy.path.path, bundleIdentifier: copy.bundleID)
            result[item.id] = item
        }
        refreshRows()
    }

    func installedLocations(for row: NetworkRow) -> [URL] {
        let known = catalog.values.filter { $0.groupID == row.id }.compactMap(\.path)
        return Set(row.paths + known).sorted().compactMap { path in
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard FileIdentity(url)?.isDirectory == true else { return nil }
            if let expected = row.app.bundleIdentifier {
                let actual = Scanner.shared.bundleInfo(at: url)?["CFBundleIdentifier"] as? String
                guard actual?.lowercased() == expected else { return nil }
            }
            return url
        }
    }

    func updateExclusions(_ rules: [OrganizerExclusion]) {
        exclusions = rules
        refreshRows()
    }

    func start() {
        guard sampler == nil else { return }
        error = nil
        let session = UUID()
        do {
            lease = try storage.lock()
            load()
            save()
            generation = session
            sampler = try NetworkSampling.start(onSamples: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == session, let sampler = self.sampler else { return }
                    for frame in sampler.takeSamples() { self.record(frame, updateLive: true) }
                }
            }, onStop: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == session else { return }
                    self.stop()
                    self.error = "macOS 流量采样已停止。"
                }
            })
            recording = true
            awaitingSample = true
            lastFrameUptime = ProcessInfo.processInfo.systemUptime
            UserDefaults.standard.set(true, forKey: Self.preference)
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.checkSampler(session)
                }
            }
            watchdog = timer
            RunLoop.main.add(timer, forMode: .common)
        } catch {
            stop()
            self.error = "无法开始监测。\(error.localizedDescription)"
        }
    }

    func pause() {
        UserDefaults.standard.set(false, forKey: Self.preference)
        stop()
    }

    func stop() {
        generation = UUID()
        watchdog?.invalidate()
        watchdog = nil
        recording = false
        awaitingSample = false
        rates.removeAll()
        if let sampler {
            for frame in sampler.stopAndTakeSamples() { record(frame, updateLive: false) }
        }
        sampler = nil
        flushWhenPossible()
        if let lease {
            Darwin.close(lease)
            self.lease = nil
        }
        refreshRows()
    }

    func refreshPausedHistory() {
        guard !recording, period != .live else { return }
        flushWhenPossible()
        load()
    }

    private func checkSampler(_ session: UUID) {
        guard generation == session, ProcessInfo.processInfo.systemUptime - lastFrameUptime >= 8 else { return }
        let message = awaitingSample ? "未收到 macOS 流量采样。" : "macOS 流量采样中断，已停止监测。"
        stop()
        error = message
    }

    private func load() {
        do {
            history = try archiveIncludingPendingSamples()
            if !pending.hasSamples { archiveError = nil }
        } catch {
            archiveError = "无法读取已保存的流量记录。\(error.localizedDescription)"
        }
        refreshRows()
    }

    private func archiveIncludingPendingSamples() throws -> NetworkArchive {
        var archive = try storage.load()
        archive.merge(pending)
        archive.trim(at: Date())
        return archive
    }

    private func flushWhenPossible() {
        guard pending.hasSamples else { return }
        if lease != nil {
            save()
        } else if let lock = try? storage.lock() {
            defer { Darwin.close(lock) }
            save()
        }
    }

    private func save() {
        guard pending.hasSamples else { return }
        lastSave = ProcessInfo.processInfo.systemUptime
        let archive: NetworkArchive
        do {
            archive = try archiveIncludingPendingSamples()
        } catch {
            archiveError = "无法读取已保存的流量记录。\(error.localizedDescription)"
            return
        }
        do {
            try storage.save(archive)
            history = archive
            pending = NetworkArchive()
            archiveError = nil
        } catch {
            archiveError = "无法保存流量记录。\(error.localizedDescription)"
        }
    }

    private func record(_ sample: NetworkSample, updateLive: Bool) {
        guard let interval = sample.interval else { return }
        lastSample = sample.date
        if updateLive {
            lastFrameUptime = ProcessInfo.processInfo.systemUptime
            awaitingSample = false
            running.removeAll(keepingCapacity: true)
        }
        var anchors: [Int32: NetworkApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let url = app.bundleURL?.resolvingSymlinksInPath(),
                  let path = NetworkApplication.enclosingBundle(url.path), app.processIdentifier > 0 else { continue }
            let name = url.path == path ? app.localizedName : nil
            let item = NetworkApplication.observe(at: path, suggestedName: name)
            if app.launchDate.map({ $0 <= sample.date }) != false {
                anchors[app.processIdentifier] = sample.applications[path] ?? item
            }
            if updateLive && shows(item) { running[item.id] = item }
        }
        rates.removeAll(keepingCapacity: true)
        var totals: [String: NetworkBytes] = [:]
        var owners: [String: NetworkApplication] = [:]
        for (pid, bytes) in sample.bytes {
            guard let app = owner(of: pid, anchors: anchors, in: sample), shows(app) else { continue }
            totals[app.id, default: .init()] += bytes
            owners[app.id] = app
        }
        if !totals.isEmpty {
            history.record(totals, apps: owners, at: sample.date, interval: interval)
            pending.record(totals, apps: owners, at: sample.date, interval: interval)
        }
        let minute = NetworkArchive.minute(sample.date)
        if lastTrim != minute {
            history.trim(at: sample.date)
            pending.trim(at: sample.date)
            lastTrim = minute
        }
        if updateLive {
            rates = totals.mapValues { $0.perSecond(interval) }
            if lease != nil, ProcessInfo.processInfo.systemUptime - lastSave >= 15 { save() }
            refreshRows()
        }
    }

    private func refreshRows() {
        let totals = period == .live ? rates : history.totals(for: period, at: Date())
        let apps = history.apps.merging(running) { _, running in running }
        let groups = Dictionary(grouping: apps.values.filter(shows), by: \.groupID)
        rows = groups.values.compactMap { members in
            guard let app = members.min(by: { left, right in
                let leftRunning = running[left.id] != nil
                let rightRunning = running[right.id] != nil
                if leftRunning != rightRunning { return leftRunning }
                let leftActivity = history.lastActivity[left.id] ?? .distantPast
                let rightActivity = history.lastActivity[right.id] ?? .distantPast
                if leftActivity != rightActivity { return leftActivity > rightActivity }
                return left.id < right.id
            }) else { return nil }
            let bytes = members.reduce(into: NetworkBytes()) { $0 += totals[$1.id] ?? .init() }
            let lastActivity = members.compactMap { history.lastActivity[$0.id] }.max()
            let iconPath = running[app.id]?.path ?? catalog[app.id]?.path
            return NetworkRow(app: catalog[app.id] ?? app, paths: Set(members.compactMap(\.path)).sorted(),
                              iconPath: iconPath, bytes: bytes, lastActivity: lastActivity)
        }
    }

    private func shows(_ app: NetworkApplication) -> Bool {
        guard let path = app.path else { return true }
        return !exclusions.contains { $0.contains(path) }
    }

    private func owner(of pid: Int32, anchors: [Int32: NetworkApplication], in sample: NetworkSample) -> NetworkApplication? {
        var current = pid
        var seen = Set<Int32>()
        while current > 1 && seen.insert(current).inserted, let process = sample.processes[current] {
            if let path = NetworkApplication.enclosingBundle(process.executable), let app = sample.applications[path] {
                return app
            }
            if let app = anchors[current] { return app }
            current = process.parent
        }
        if let path = sample.processes[pid]?.executable,
           ["/System/Library/", "/usr/libexec/", "/usr/sbin/"].contains(where: { path.hasPrefix($0) }) {
            return .system
        }
        return nil
    }
}
