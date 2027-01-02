import Foundation
import HaishinKit

/// Per-stream RTMP message statistics.
public struct RTMPStreamInfo: Sendable {
    /// The number of message bytes processed by this stream.
    public internal(set) var byteCount = 0
    /// The resource name of a stream.
    public internal(set) var resourceName: String?
    /// Message bytes per second, refreshed by explicit session or connection monitoring.
    public internal(set) var currentBytesPerSecond = 0
    private var previousByteCount = 0
    private var previousTime: Int64?

    mutating func update(time: Int64 = streamMonotonicTime()) {
        if let previousTime, time > previousTime, byteCount >= previousByteCount {
            let rate = Double(byteCount - previousByteCount) * 1_000_000_000 / Double(time - previousTime)
            currentBytesPerSecond = Int(min(Double(Int.max).nextDown, rate))
        } else { currentBytesPerSecond = 0 }
        previousByteCount = byteCount
        previousTime = time
    }

    mutating func clear() {
        byteCount = 0
        currentBytesPerSecond = 0
        previousByteCount = 0
        previousTime = nil
    }
}

extension RTMPStreamInfo: CustomDebugStringConvertible {
    // MARK: CustomDebugStringConvertible
    public var debugDescription: String {
        Mirror(reflecting: self).debugDescription
    }
}
