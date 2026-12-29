import CoreMedia
import Foundation

/// Serializes native callbacks across codec replacements without holding a lock
/// during delegate calls. Each handler belongs to exactly one generation.
final class VideoCodecOutputContext: @unchecked Sendable {
    private struct Pending {
        let generation: Int64
        let sample: CMSampleBuffer
        weak var delegate: (any VideoCodecDelegate)?
    }

    private let lock = NSLock()
    private var generation: Int64?
    private var statistics: VideoCodecOutputStatistics?
    private var delivering = false
    private var pending: [Pending] = []

    var snapshot: VideoCodecOutputStatistics? { lock.withLock { statistics } }

    func makeHandler(generation: Int64, operation: VideoCodecOperation, delegate: any VideoCodecDelegate) -> VideoCodecOutputHandler {
        lock.withLock {
            self.generation = generation
            statistics = operation == .encode ? .init(generation: generation, totalBytes: 0, totalOutputBuffers: 0) : nil
        }
        return { [weak delegate] sample in
            guard let delegate else { return }
            self.emit(sample, generation: generation, operation: operation, to: delegate)
        }
    }

    func invalidate() {
        // Releasing a sample may invoke a custom block buffer deallocator.
        var discarded: [Pending] = []
        lock.withLock {
            generation = nil
            statistics = nil
            swap(&pending, &discarded)
        }
        withExtendedLifetime(discarded) {}
    }

    private func emit(_ sample: CMSampleBuffer, generation: Int64, operation: VideoCodecOperation, to delegate: any VideoCodecDelegate) {
        guard let format = sample.formatDescription, format.mediaType == .video else { return }
        let bytes: Int
        if operation == .encode {
            guard sample.imageBuffer == nil, format.isCompressed else { return }
            bytes = sample.totalSampleSize
            guard bytes > 0 else { return }
        } else {
            guard sample.imageBuffer != nil else { return }
            bytes = 0
        }

        // Only overlapping or reentrant callbacks need buffering. A replacement
        // waits behind an in-flight delivery, even after the old handler is invalid.
        let shouldDeliver = lock.withLock {
            guard self.generation == generation else { return false }
            statistics?.totalBytes += Int64(bytes)
            statistics?.totalOutputBuffers += 1
            guard !delivering else {
                pending.append(Pending(generation: generation, sample: sample, delegate: delegate))
                return false
            }
            delivering = true
            return true
        }
        guard shouldDeliver else { return }
        delegate.videoCodec(didOutput: sample)
        while let batch = takePending() {
            for next in batch {
                guard lock.withLock({ self.generation == next.generation }) else { continue }
                next.delegate?.videoCodec(didOutput: next.sample)
            }
        }
    }

    private func takePending() -> [Pending]? {
        lock.withLock {
            guard !pending.isEmpty else {
                delivering = false
                return nil
            }
            defer { pending = [] }
            return pending
        }
    }
}
