import Foundation

/// Allocates process-unique source epochs even when a transport replaces its reader.
final class VideoTimelineEpochCounter: @unchecked Sendable {
    static let shared = VideoTimelineEpochCounter()
    private let lock = NSLock()
    private var value: Int64 = 0

    func next() -> Int64 {
        lock.withLock { value += 1; return value }
    }
}
