import CoreMedia
import Foundation

/// Callback-safe storage owned by VideoCodec. A new context captures a new counter,
/// so late callbacks retain the old, invalidated storage instead of touching current totals.
final class VideoCodecOutputCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var statistics: VideoCodecOutputStatistics

    init(generation: Int64) {
        statistics = .init(generation: generation, totalBytes: 0, totalOutputBuffers: 0)
    }

    var snapshot: VideoCodecOutputStatistics? { lock.withLock { active ? statistics : nil } }
    func invalidate() { lock.withLock { active = false } }

    // Only the manager-owned continuation is invoked under the lock, never a user callback.
    // Reset and enqueue are ordered so an invalidated context cannot enqueue into its replacement.
    func emit(_ sample: CMSampleBuffer, to output: AsyncStream<CMSampleBuffer>.Continuation) {
        guard sample.imageBuffer == nil, let format = sample.formatDescription, format.mediaType == .video, format.isCompressed else { return }
        let bytes = CMSampleBufferGetTotalSampleSize(sample)
        guard bytes > 0 else { return }
        lock.withLock {
            guard active else { return }
            statistics.totalBytes += Int64(bytes)
            statistics.totalOutputBuffers += 1
            output.yield(sample)
        }
    }
}
