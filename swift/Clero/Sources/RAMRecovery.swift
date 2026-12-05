import Darwin
import Foundation

enum RAMRecovery {
    private static let mebibyte = 1_024 * 1_024
    private static let minimumBlockSize = 32 * mebibyte
    private static let preferredBlockSize = 256 * mebibyte

    struct Outcome: Sendable {
        let freeMemoryIncrease: Int64
        let cacheDecrease: Int64
    }

    struct Progress: Sendable {
        let allocated: Int
        let limit: Int
        let measuring: Bool
    }

    static func run(report: @escaping @Sendable (Progress) async -> Void = { _ in }) async throws -> Outcome? {
        try await Task.detached(priority: .utility) {
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            guard let before = vm_statistics64_data_t.read(from: host) else {
                throw CommandFailure("无法读取系统内存状态。")
            }
            guard try await reclaim(from: before, host: host, report: report) else { return nil }

            try await Task.sleep(for: .milliseconds(550))
            guard let after = vm_statistics64_data_t.read(from: host) else {
                throw CommandFailure("无法读取释放后的内存状态。")
            }
            return Outcome(freeMemoryIncrease: max(0, Int64(after.free_count) - Int64(before.free_count)) * Int64(vm_kernel_page_size),
                           cacheDecrease: cacheDecrease(from: before, to: after))
        }.value
    }

    private static func reclaim(from before: vm_statistics64_data_t, host: host_t,
                                report: @Sendable (Progress) async -> Void) async throws -> Bool {
        let total = Int(clamping: ProcessInfo.processInfo.physicalMemory)
        let pageSize = Int(vm_kernel_page_size)
        let reserve = max(32 * mebibyte, total / 512)
        let cached = (Int(min(before.inactive_count, before.external_page_count)) + Int(before.purgeable_count)) * pageSize
        let maximumBytes = min(total / 3, 4_096 * mebibyte, Int(before.free_count) * pageSize + cached / 2)
        let cacheTarget = Int64(min(256 * mebibyte, max(64 * mebibyte, cached / 8)))
        let deadline = ContinuousClock.now + .seconds(30)
        let compressionLimit = UInt64(64 * mebibyte / pageSize)
        var buffers: [(address: UnsafeMutableRawPointer, size: Int)] = []
        var allocated = 0
        defer { for buffer in buffers { munmap(buffer.address, buffer.size) } }

        // The budget can exceed initially free memory, so the kernel has a reason to reclaim cached pages.
        while maximumBytes - allocated >= minimumBlockSize && ContinuousClock.now < deadline {
            guard isPressureNormal(), let current = vm_statistics64_data_t.read(from: host),
                  current.swapouts == before.swapouts,
                  current.compressions &- before.compressions < compressionLimit,
                  cacheDecrease(from: before, to: current) < cacheTarget else { break }

            // Use smaller increments when free and file-backed inactive pages are scarce.
            let headroom = (Int(current.free_count) + Int(min(current.inactive_count, current.external_page_count))) * pageSize - reserve
            let capacity = min(preferredBlockSize, maximumBytes - allocated, headroom)
            let blockSize = capacity / minimumBlockSize * minimumBlockSize
            guard blockSize >= minimumBlockSize else { break }
            guard let buffer = mmap(nil, blockSize, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
                  buffer != MAP_FAILED else {
                if buffers.isEmpty { throw CommandFailure("暂时无法申请用于释放 RAM 的内存。") }
                break
            }
            buffers.append((buffer, blockSize))
            arc4random_buf(buffer, blockSize)
            allocated += blockSize
            await report(Progress(allocated: allocated, limit: maximumBytes, measuring: false))
            try await Task.sleep(for: .milliseconds(12))
        }
        if !buffers.isEmpty { await report(Progress(allocated: allocated, limit: maximumBytes, measuring: true)) }
        return !buffers.isEmpty
    }

    private static func cacheDecrease(from before: vm_statistics64_data_t, to after: vm_statistics64_data_t) -> Int64 {
        let filePages = max(0, Int64(before.external_page_count) - Int64(after.external_page_count))
        let purgedPages = after.purges >= before.purges ? Int64(clamping: after.purges - before.purges) : 0
        return max(filePages, purgedPages) * Int64(vm_kernel_page_size)
    }

    private static func isPressureNormal() -> Bool {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        // If the pressure level is unavailable, the free-page and compression limits still apply.
        return status != 0 || Int(level) == Int(DispatchSource.MemoryPressureEvent.normal.rawValue)
    }
}
