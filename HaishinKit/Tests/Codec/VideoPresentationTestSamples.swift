@preconcurrency import CoreMedia
import Foundation

final class VideoPresentationTestSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [CMSampleBuffer] = []
    var snapshot: [CMSampleBuffer] { lock.withLock { samples } }
    func append(_ sample: CMSampleBuffer) { lock.withLock { samples.append(sample) } }
}
