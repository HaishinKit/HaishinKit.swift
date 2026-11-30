import CoreMedia
import Foundation

/// Holds at most the bitstream's DPB reorder bound plus the frame being emitted.
final class VideoFrameReorderBuffer: @unchecked Sendable {
    let depth: Int
    private let lock = NSLock()
    private let frames: TypedBlockQueue<CMSampleBuffer>
    private var active = true

    init(depth: Int) throws {
        self.depth = min(16, max(0, depth))
        frames = try TypedBlockQueue(capacity: self.depth + 1, handlers: .outputPTSSortedSampleBuffers)
    }

    func append(_ sample: CMSampleBuffer) throws -> [CMSampleBuffer] {
        lock.lock(); defer { lock.unlock() }
        guard active else { return [] }
        try frames.enqueue(sample)
        if frames.count > depth, let first = frames.dequeue() { return [first] }
        return []
    }

    func finish() -> [CMSampleBuffer] {
        lock.lock(); defer { lock.unlock() }
        guard active else { return [] }
        var result: [CMSampleBuffer] = []
        while let frame = frames.dequeue() { result.append(frame) }
        return result
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        active = false
        try? frames.reset()
    }
}
