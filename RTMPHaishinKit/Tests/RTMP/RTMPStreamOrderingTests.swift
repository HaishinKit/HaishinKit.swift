import AVFoundation
import Testing
@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct RTMPStreamOrderingTests {
    @Test(.timeLimit(.minutes(1)))
    func mixedCallbacksReachOutputsInOrderBeforePublishing() async throws {
        let stream = RTMPStream(connection: RTMPConnection())
        let output = Output()
        await stream.addOutput(output)
        let expected = try await submitBurst(to: stream)
        await stream.input.flush()
        output.frames.continuation.finish()
        var received: [Frame] = []
        for await frame in output.frames.stream { received.append(frame) }
        #expect(received == expected)
    }

    @Test(arguments: [false, true])
    func videoLimitAppliesOnlyToPendingMixerInput(direct: Bool) async throws {
        let stream = RTMPStream(connection: RTMPConnection())
        let output = Output()
        await stream.addOutput(output)
        await stream.setVideoInputBufferCounts(1)
        let expected = try await submitBurst(to: stream, direct: direct)
        await stream.input.flush()
        output.frames.continuation.finish()
        var received: [Frame] = []
        for await frame in output.frames.stream { received.append(frame) }
        // An attached recorder or preview sees all PCM and only the newest waiting image.
        let filtered = expected.filter {
            if case .audio = $0 { return true }
            return false
        }
        #expect(received == (direct ? expected : filtered + expected.suffix(1)))
    }

    // Hold the stream actor for the entire burst so every callback queues before delivery.
    private func submitBurst(to stream: isolated RTMPStream, direct: Bool = false) throws -> [Frame] {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let audio = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        audio.frameLength = 1024
        var pixelBuffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixelBuffer) == kCVReturnSuccess)
        let image = try #require(pixelBuffer)
        let description = try CMVideoFormatDescription(imageBuffer: image)
        var expected: [Frame] = []
        for index in 0..<128 {
            let sampleTime = Int64(index * 1024)
            let pts = CMTime(value: Int64(index), timescale: 60)
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            let video = try CMSampleBuffer(imageBuffer: image, formatDescription: description, sampleTiming: timing)
            let when = AVAudioTime(sampleTime: sampleTime, atRate: 48_000)
            if direct {
                stream.append(audio, when: when)
                stream.append(video)
            } else {
                stream.mixer(mixer, didOutput: audio, when: when)
                stream.mixer(mixer, didOutput: video)
            }
            expected.append(.audio(sampleTime))
            expected.append(.video(pts))
        }
        return expected
    }

    private enum Frame: Equatable, Sendable {
        case audio(AVAudioFramePosition)
        case video(CMTime)
    }

    private final class Output: StreamOutput {
        let frames = AsyncStream<Frame>.makeStream()

        func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
            frames.continuation.yield(.audio(when.sampleTime))
        }

        func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
            frames.continuation.yield(.video(video.presentationTimeStamp))
        }
    }
}
