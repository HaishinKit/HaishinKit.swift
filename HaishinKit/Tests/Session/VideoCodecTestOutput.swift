import CoreMedia
import Foundation
@testable import HaishinKit

final class VideoCodecTestOutput: VideoCodecDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [CMSampleBuffer] = []
    private let onFirst: (@Sendable (VideoCodecTestOutput) -> Void)?

    init(onFirst: (@Sendable (VideoCodecTestOutput) -> Void)? = nil) {
        self.onFirst = onFirst
    }

    var snapshot: [CMSampleBuffer] { lock.withLock { samples } }

    func videoCodec(didOutput sampleBuffer: CMSampleBuffer) {
        let first = lock.withLock {
            samples.append(sampleBuffer)
            return samples.count == 1
        }
        if first { onFirst?(self) }
    }
}
