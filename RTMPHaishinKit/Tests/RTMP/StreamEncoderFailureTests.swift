import AVFoundation
import Testing
import VideoToolbox
@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct StreamEncoderFailureTests {
    @Test func reportsOnlyFailedSubmissionsToCurrentOutputs() async throws {
        let factory = TestFactory()
        try await VideoCodecRegistry.shared.register(factory)
        let connection = RTMPConnection()
        let first = RTMPStream(connection: connection)
        let second = RTMPStream(connection: connection)
        let output = Output()
        let removed = Output()
        await first.addOutput(output)
        await first.addOutput(output)
        await second.addOutput(output)
        await first.addOutput(removed)
        await first.removeOutput(removed)
        try await first.submitTestFrames(factory)
        try await second.submitTestFrames(factory)
        output.events.continuation.finish()
        removed.events.continuation.finish()

        var senders: [ObjectIdentifier] = []
        var statuses: [OSStatus] = []
        for await (sender, error) in output.events.stream {
            guard case .videoCodec(.encode, let status) = error else {
                Issue.record("Expected a video encoding failure")
                continue
            }
            senders.append(sender)
            statuses.append(status)
        }
        let failures = [kVTVideoEncoderMalfunctionErr, kVTInvalidSessionErr]
        #expect(statuses == failures + failures)
        #expect(senders == [first, first, second, second].map(ObjectIdentifier.init))
        for await _ in removed.events.stream { Issue.record("Removed output received a failure") }
    }

    private final class Output: StreamOutput {
        let events = AsyncStream<(ObjectIdentifier, StreamError)>.makeStream()

        func stream(_ stream: some StreamConvertible, didFailWithError error: StreamError) {
            events.continuation.yield((ObjectIdentifier(stream), error))
        }

        func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {}
        func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {}
    }
}

private extension RTMPStream {
    func submitTestFrames(_ factory: TestFactory) throws {
        // Exercise the shared encoding path without publishing or changing real codec selection.
        try outgoing.setVideoSettings(.init(codec: factory.type, codecFactoryIdentifier: factory.identifier))
        let output = outgoing.videoOutputStream
        defer { withExtendedLifetime(output) {} }
        outgoing.startRunning()
        defer { outgoing.stopRunning() }
        var pixel: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixel) == noErr)
        let image = try #require(pixel)
        let format = try CMVideoFormatDescription(imageBuffer: image)
        for frame in 1...5 {
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(frame), timescale: 30), decodeTimeStamp: .invalid)
            encodeVideo(try CMSampleBuffer(imageBuffer: image, formatDescription: format, sampleTiming: timing))
        }
    }
}

private struct TestFactory: VideoCodecFactory {
    let identifier = UUID().uuidString
    let type = VideoCodecType(rawValue: 0x74657374) // test
    var capabilities: VideoCodecCapabilities { .init(encoding: [type]) }

    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        TestEncoder()
    }
}

private final class TestEncoder: VideoCodecConvertible {
    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws {
        switch sampleBuffer.presentationTimeStamp.value {
        case 1: throw VTSessionError.failedToConvert(status: kVTVideoEncoderMalfunctionErr)
        case 2: throw VTSessionError.failedToCreate(status: kVTInvalidSessionErr)
        case 3: throw VTSessionError.failedToConvert(status: kVTParameterErr)
        case 4: throw VTSessionError.failedToConvert(status: kVTInvalidSessionErr)
        default: output(sampleBuffer)
        }
    }

    func update(_ configuration: VideoCodecConfiguration) throws {}
    func finish(output: VideoCodecOutputHandler) throws {}
    func invalidate() {}
}
