import AVFoundation
import Testing
@testable import HaishinKit

@Suite struct CodecOutputStreamsTests {
    @Test func replacingVideoSubscriptionFinishesRetainedReceiver() async throws {
        var outputs = CodecOutputStreams()
        let codec = VideoCodec()
        var previous = outputs.videoStream(for: codec).makeAsyncIterator()
        let inFlight = try #require(codec.delegate)
        let frame = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16))
        inFlight.videoCodec(didOutput: frame)

        var current = outputs.videoStream(for: codec).makeAsyncIterator()
        // Model a native callback that already holds a strong reference to the old delegate.
        inFlight.videoCodec(didOutput: frame)
        codec.delegate?.videoCodec(didOutput: frame)
        outputs.finish()

        #expect(await previous.next() === frame)
        #expect(await previous.next() == nil)
        #expect(await current.next() === frame)
        #expect(await current.next() == nil)
    }

    @Test func replacingAudioSubscriptionFinishesRetainedReceiver() async throws {
        var outputs = CodecOutputStreams()
        let codec = HaishinKit.AudioCodec()
        var previous = outputs.audioStream(for: codec).makeAsyncIterator()
        let receiver = try #require(codec.delegate)
        let buffer = try #require(AVAudioPCMBufferFactory.makeSinWave())
        var current = outputs.audioStream(for: codec).makeAsyncIterator()
        receiver.audioCodec(didOutput: buffer, when: .init())
        codec.delegate?.audioCodec(didOutput: buffer, when: .init())
        outputs.finish()

        #expect(await previous.next() == nil)
        #expect(await current.next()?.0 === buffer)
        #expect(await current.next() == nil)
    }
}
