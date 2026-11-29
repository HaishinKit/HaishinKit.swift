import CoreMedia
import Foundation
@testable import HaishinKit

final class StubVideoCodec: VideoCodec {
    private let lifetime: VideoCodecTestLifetime
    private var pending: CMSampleBuffer?
    private var closed = false
    init(_ lifetime: VideoCodecTestLifetime) { self.lifetime = lifetime; lifetime.create() }
    deinit { invalidate() }
    func convert(_ sample: CMSampleBuffer, output: AsyncStream<CMSampleBuffer>.Continuation) throws { pending = sample; output.yield(sample) }
    func update(_ configuration: VideoCodecConfiguration) throws {
        if configuration.bitRate <= 0 { throw VideoCodecError.invalidConfiguration }
    }
    func finish(output: AsyncStream<CMSampleBuffer>.Continuation) throws { if let pending { output.yield(pending) }; pending = nil }
    func invalidate() { if !closed { closed = true; pending = nil; lifetime.end() } }
}
