import CoreMedia
import Foundation
@testable import HaishinKit

final class StubVideoCodec: VideoCodecConvertible {
    private let lifetime: VideoCodecTestLifetime
    private let emitDuringInvalidate: Bool
    private var lastOutput: VideoCodecOutputHandler?
    private var pending: CMSampleBuffer?
    private var closed = false
    init(_ lifetime: VideoCodecTestLifetime, emitDuringInvalidate: Bool = false) { self.lifetime = lifetime; self.emitDuringInvalidate = emitDuringInvalidate; lifetime.create() }
    deinit { invalidate() }
    func convert(_ sample: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws { pending = sample; lastOutput = output; output(sample) }
    func update(_ configuration: VideoCodecConfiguration) throws {
        if configuration.bitRate <= 0 { throw VideoCodecError.invalidConfiguration }
    }
    func finish(output: VideoCodecOutputHandler) throws { if let pending { output(pending) }; pending = nil }
    func invalidate() {
        if !closed {
            closed = true
            if emitDuringInvalidate, let pending { lastOutput?(pending) }
            pending = nil
            lastOutput = nil
            lifetime.end()
        }
    }
}
