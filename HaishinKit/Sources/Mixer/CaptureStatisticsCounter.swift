import Foundation

final class CaptureStatisticsCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var completed: Int64 = 0
    private var failed: Int64 = 0
    func record(dropped: Bool = false) {
        lock.withLock {
            if dropped { failed += 1 } else { completed += 1 }
        }
    }
    var snapshot: (completed: Int64, failed: Int64) { lock.withLock { (completed, failed) } }
}
