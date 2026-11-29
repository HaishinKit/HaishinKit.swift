import Foundation

/// Cumulative transport counters and their monotonic observation time.
package struct NetworkTransportReport: Sendable {
    /// The source monotonic observation time.
    package let timestampNanos: Int64
    /// Bytes currently queued for transmission.
    package let queueBytesOut: Int
    /// Total received transport bytes.
    package let totalBytesIn: Int
    /// Total sent transport bytes.
    package let totalBytesOut: Int

    /// Creates a new instance.
    package init(queueBytesOut: Int, totalBytesIn: Int, totalBytesOut: Int, timestampNanos: Int64 = streamMonotonicTime()) {
        self.timestampNanos = timestampNanos
        self.queueBytesOut = queueBytesOut
        self.totalBytesIn = totalBytesIn
        self.totalBytesOut = totalBytesOut
    }
}
