import Foundation

/// Protocol flow control is driven by received bytes, independently of statistics.
package struct RTMPAcknowledgementTracker {
    private var acknowledged: Int64 = 0
    package mutating func receive(total: Int64, window: Int64) -> (sequence: UInt32, first: Bool)? {
        guard window > 0, total >= acknowledged, total - acknowledged >= window else { return nil }
        let first = acknowledged == 0
        acknowledged = total
        return (UInt32(truncatingIfNeeded: total), first)
    }
}
