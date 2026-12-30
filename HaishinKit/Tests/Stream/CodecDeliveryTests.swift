import AVFoundation
import Testing
@testable import HaishinKit

@Suite struct CodecDeliveryTests {
    private actor Receiver {
        var kinds: [String] = []
        func accept(_ sample: StreamSample) {
            switch sample {
            case .video: kinds.append("video")
            case .audio: kinds.append("audio")
            }
        }
    }

    @Test func retainedCallbacksCannotDeliverAcrossRestarts() async throws {
        let receiver = Receiver()
        let frame = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16))
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave())
        let first = CodecDelivery()
        first.queue.start(on: receiver) { $0.accept($1) }
        first.videoCodec(didOutput: frame)
        first.audioCodec(didOutput: pcm, when: .init())
        await first.queue.flush()
        first.queue.cancel()

        let next = CodecDelivery()
        next.queue.start(on: receiver) { $0.accept($1) }
        first.videoCodec(didOutput: frame)
        first.audioCodec(didOutput: pcm, when: .init())
        next.audioCodec(didOutput: pcm, when: .init())
        next.videoCodec(didOutput: frame)
        await next.queue.finish()
        #expect(await receiver.kinds == ["video", "audio", "audio", "video"])
    }
}
