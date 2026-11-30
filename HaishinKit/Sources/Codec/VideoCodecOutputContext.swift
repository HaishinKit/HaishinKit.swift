import CoreMedia
import Foundation

/// Callback-safe output lifetime and optional encoder counters owned by VideoCodec. A new context captures a new counter,
/// so late callbacks retain the old, invalidated storage instead of touching current totals.
final class VideoCodecOutputContext: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private let operation: VideoCodecOperation
    private let generation: Int64
    private var statistics: VideoCodecOutputStatistics?

    init(generation: Int64, operation: VideoCodecOperation) {
        self.operation = operation
        self.generation = generation
        statistics = operation == .encode ? .init(generation: generation, totalBytes: 0, totalOutputBuffers: 0) : nil
    }

    var snapshot: VideoCodecOutputStatistics? { lock.withLock { active ? statistics : nil } }
    func invalidate() { lock.withLock { active = false } }

    // Only the manager-owned continuation is invoked under the lock, never a user callback.
    // Reset and enqueue are ordered so an invalidated context cannot enqueue into its replacement.
    func emit(_ sample: CMSampleBuffer, to output: AsyncStream<CMSampleBuffer>.Continuation) {
        guard let format = sample.formatDescription, format.mediaType == .video else { return }
        let bytes: Int
        if operation == .encode {
            guard sample.imageBuffer == nil, format.isCompressed else { return }
            bytes = CMSampleBufferGetTotalSampleSize(sample)
            guard bytes > 0 else { return }
        } else {
            guard sample.imageBuffer != nil else { return }
            bytes = 0
        }
        lock.withLock {
            guard active else { return }
            statistics?.totalBytes += Int64(bytes)
            statistics?.totalOutputBuffers += 1
            if operation == .decode { VideoPlaybackTimeline.setDecoded(generation, on: sample) }
            output.yield(sample)
        }
    }
}
