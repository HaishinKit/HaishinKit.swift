import CoreMedia
import Foundation

final class RTMPVideoToolboxTestOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [CMSampleBuffer] = []

    var snapshot: [CMSampleBuffer] { lock.withLock { frames } }

    func append(_ frame: CMSampleBuffer) {
        lock.withLock { frames.append(frame) }
    }
}
