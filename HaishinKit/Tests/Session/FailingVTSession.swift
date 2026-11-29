import CoreMedia
import VideoToolbox
@testable import HaishinKit

/// Models a batch setter that may partially apply native options before returning failure.
final class FailingVTSession: VTSessionConvertible {
    var onSetOptions: (() -> Void)?
    private(set) var updateCount = 0
    var status: OSStatus
    private(set) var invalidated = false
    private(set) var lastOptions: Set<VTSessionOption> = []
    init(status: OSStatus) { self.status = status }
    func setOption(_ option: VTSessionOption) -> OSStatus { status }
    func setOptions(_ options: Set<VTSessionOption>) -> OSStatus { lastOptions = options; updateCount += 1; onSetOptions?(); return status }
    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws {}
    func completeFrames() -> OSStatus { noErr }
    func invalidate() { invalidated = true }
}
