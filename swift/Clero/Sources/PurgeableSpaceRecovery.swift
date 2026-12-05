import CoreServices
import Foundation

@MainActor
final class PurgeableSpaceRecovery {
    struct Outcome {
        let recovered: UInt64
        let cancelled: Bool
        let reachedTarget: Bool
    }

    struct Progress {
        let recovered: UInt64
        let requested: UInt64
    }

    private let volume: URL
    private var operation: CFUUID?
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var timeout: Task<Void, Never>?
    private var monitoring: Task<Void, Never>?
    private var cancelled = false

    init(volume: URL = StartupStorage.volume) { self.volume = volume }

    nonisolated static func estimate(on volume: URL = StartupStorage.volume) -> UInt64 {
        CSDiskSpaceGetRecoveryEstimate(volume as CFURL)
    }

    func run(report: @escaping @MainActor (Progress) -> Void = { _ in }) async throws -> Outcome {
        let volume = self.volume
        let (available, estimate) = try await Task.detached(priority: .utility) {
            let values = try volume.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
            guard let available = values.volumeAvailableCapacity, let total = values.volumeTotalCapacity,
                  available >= 0, total > 0, total >= available else {
                throw CommandFailure("暂时无法读取启动磁盘可用空间。")
            }
            return (UInt64(available), min(UInt64(total - available), Self.estimate(on: volume)))
        }.value
        if cancelled || estimate == 0 { return Outcome(recovered: 0, cancelled: cancelled, reachedTarget: true) }
        return try await recover(available: available, requested: estimate, report: report)
    }

    func recover(available: UInt64, requested: UInt64,
                 report: @escaping @MainActor (Progress) -> Void) async throws -> Outcome {
        let volume = self.volume
        report(Progress(recovered: 0, requested: requested))
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            var operation: Unmanaged<CFUUID>?
            CSDiskSpaceStartRecovery(volume as CFURL, available + requested, 0, &operation, .main) { [weak self] succeeded, free, error in
                let message = error.map { CFErrorCopyDescription($0) as String? ?? "macOS 无法回收储存空间。" }
                // CarbonCore removes the operation from its token table after returning from this callback.
                DispatchQueue.main.async {
                    guard let self else { return }
                    let recovered = free > available ? free - available : 0
                    if let message, recovered == 0, !self.cancelled {
                        self.finish(.failure(CommandFailure(message)))
                    } else {
                        self.finish(.success(Outcome(recovered: recovered, cancelled: self.cancelled, reachedTarget: succeeded)))
                    }
                }
            }
            // CarbonCore returns a borrowed UUID owned by its token table. Keep our own strong reference for cancellation.
            self.operation = operation?.takeUnretainedValue()
            monitoring = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) }
                    catch { return }
                    let free = await Task.detached(priority: .utility) {
                        (try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
                    }.value
                    guard !Task.isCancelled else { return }
                    if let free, free >= 0 {
                        report(Progress(recovered: UInt64(free) > available ? UInt64(free) - available : 0,
                                        requested: requested))
                    }
                }
            }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(600)) }
                catch { return }
                guard let self else { return }
                self.cancel()
                self.finish(.failure(CommandFailure("储存空间回收超时，已请求 macOS 停止。")))
            }
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        if let operation { CSDiskSpaceCancelRecovery(operation) }
    }

    private func finish(_ result: Result<Outcome, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        operation = nil
        monitoring?.cancel()
        monitoring = nil
        timeout?.cancel()
        timeout = nil
        continuation.resume(with: result)
    }
}
