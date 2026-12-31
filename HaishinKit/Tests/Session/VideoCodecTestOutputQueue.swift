import Foundation
import CoreMedia
@testable import HaishinKit

/// Retains callbacks externally to model work already in flight when an implementation is invalidated.
final class VideoCodecTestOutputQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [VideoCodecOutputHandler] = []
    var count: Int { lock.withLock { handlers.count } }
    func append(_ handler: @escaping VideoCodecOutputHandler) { lock.withLock { handlers.append(handler) } }
    func emit(_ index: Int, sample: CMSampleBuffer) {
        let handler = lock.withLock { handlers[index] }
        handler(sample)
    }
}
