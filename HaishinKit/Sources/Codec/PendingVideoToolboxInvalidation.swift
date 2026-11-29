import Foundation

/// Coalesces system notifications without mutating codec-executor state from the posting thread.
final class PendingVideoToolboxInvalidation: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    func request() { lock.withLock { pending = true } }
    func consume() -> Bool {
        lock.withLock { defer { pending = false }; return pending }
    }
}
