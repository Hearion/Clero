import Darwin
import Foundation

struct SystemCapacity: Sendable {
    let used: Int64
    let total: Int64

    var available: Int64 { total - used }
    var fraction: Double { Double(used) / Double(total) }

    init?(used: Int64, total: Int64) {
        guard total > 0 else { return nil }
        self.total = total
        self.used = min(total, max(0, used))
    }
}

struct StartupStorage: Sendable {
    let name: String
    let capacity: SystemCapacity
    static var volume: URL {
        let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        return FileManager.default.fileExists(atPath: dataVolume.path) ? dataVolume : URL(fileURLWithPath: "/")
    }

    static func read() -> StartupStorage? {
        guard let values = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity,
              let capacity = SystemCapacity(used: Int64(total) - Int64(available), total: Int64(total)) else { return nil }
        let name = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName
        return StartupStorage(name: name ?? "启动磁盘", capacity: capacity)
    }
}

struct SystemUsage: Sendable {
    let cpu: Double?
    let memory: SystemCapacity?
    let storage: StartupStorage?
}

/// Keeps reading while the menu bar icon is there, so the overview opens on a full CPU trace and current
/// figures instead of starting from nothing each time.
@MainActor
final class SystemUsageMonitor: ObservableObject {
    static let shared = SystemUsageMonitor()
    static let historyLength = 40

    @Published private(set) var usage: SystemUsage?
    @Published private(set) var cpuHistory: [Double] = []
    /// True while the overview is on screen. Hidden, only the CPU counter is read and nothing is published,
    /// so no view redraws and the disk is left alone.
    var isVisible = false {
        didSet { if isVisible, !oldValue { cpuHistory = recent } }
    }
    private var recent: [Double] = []
    private var sampling: Task<Void, Never>?

    func start() {
        guard sampling == nil else { return }
        sampling = Task { [weak self] in
            let sampler = SystemUsageSampler()
            while !Task.isCancelled {
                let visible = self?.isVisible ?? false
                let snapshot = await sampler.sample(detailed: visible)
                guard !Task.isCancelled, let self else { return }
                self.record(snapshot)
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    func stop() {
        sampling?.cancel()
        sampling = nil
        recent = []
        cpuHistory = []
        usage = nil
    }

    private func record(_ snapshot: SystemUsage) {
        if let cpu = snapshot.cpu {
            recent.append(cpu)
            if recent.count > Self.historyLength { recent.removeFirst(recent.count - Self.historyLength) }
        }
        guard isVisible else { return }
        cpuHistory = recent
        // A reading taken just before the overview opened carries the CPU figure only.
        if snapshot.memory != nil || usage == nil { usage = snapshot }
    }
}

// The first CPU reading needs two samples.
actor SystemUsageSampler {
    private var previousCPU: host_cpu_load_info_data_t?

    /// `detailed` adds memory and storage, which only the open overview shows.
    func sample(detailed: Bool = true) -> SystemUsage {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        return SystemUsage(cpu: cpuLoad(host), memory: detailed ? memoryUsage(host) : nil,
                           storage: detailed ? StartupStorage.read() : nil)
    }

    private func cpuLoad(_ host: host_t) -> Double? {
        var current = host_cpu_load_info_data_t()
        let count = MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var words = mach_msg_type_number_t(count)
        let status = withUnsafeMutablePointer(to: &current) {
            $0.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &words)
            }
        }
        guard status == KERN_SUCCESS, words == count else { return nil }
        let previous = previousCPU
        previousCPU = current
        guard let previous else { return nil }
        let now = current.cpu_ticks
        let before = previous.cpu_ticks
        // Darwin orders these counters as user, system, idle, and nice. Counters can wrap.
        let busy = UInt64(now.0 &- before.0) + UInt64(now.1 &- before.1) + UInt64(now.3 &- before.3)
        let total = busy + UInt64(now.2 &- before.2)
        return total > 0 ? Double(busy) / Double(total) : nil
    }

    private func memoryUsage(_ host: host_t) -> SystemCapacity? {
        guard let stats = vm_statistics64_data_t.read(from: host) else { return nil }
        // Anonymous, wired and compressed pages, with reclaimable anonymous pages excluded.
        let anonymous = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count))
        let pages = anonymous + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return SystemCapacity(used: pages * Int64(vm_kernel_page_size), total: Int64(ProcessInfo.processInfo.physicalMemory))
    }
}

extension vm_statistics64_data_t {
    static func read(from host: host_t) -> Self? {
        var stats = Self()
        // Use the revision 1 layout. Older macOS kernels return fewer words than the latest SDK structure.
        guard let lastField = MemoryLayout<Self>.offset(of: \.total_uncompressed_pages_in_compressor) else {
            return nil
        }
        let count = (lastField + MemoryLayout<UInt64>.size) / MemoryLayout<integer_t>.stride
        var words = mach_msg_type_number_t(count)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics64(host, HOST_VM_INFO64, $0, &words)
            }
        }
        return status == KERN_SUCCESS && words == count ? stats : nil
    }
}
