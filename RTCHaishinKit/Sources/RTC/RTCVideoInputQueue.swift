import Foundation

/// Orders synchronous track callbacks before their async hop to IncomingStream.
/// No user operation runs while the lock is held. Old receive runs are cancelled
/// by identity, not by comparing their media presentation timestamps.
final class RTCVideoInputQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var previous: Task<Void, Never>?
    private var generation: Int64 = 0
    private var enabled = false

    func setEnabled(_ value: Bool) {
        lock.withLock {
            if enabled != value { generation += 1 }
            enabled = value
        }
    }

    func isCurrent(_ value: Int64) -> Bool {
        lock.withLock { enabled && generation == value }
    }

    func append(_ operation: @escaping @Sendable (Int64) async -> Void) {
        lock.withLock {
            guard enabled else { return }
            let value = generation
            let preceding = previous
            previous = Task { [self] in
                await preceding?.value
                guard isCurrent(value) else { return }
                await operation(value)
            }
        }
    }
}
