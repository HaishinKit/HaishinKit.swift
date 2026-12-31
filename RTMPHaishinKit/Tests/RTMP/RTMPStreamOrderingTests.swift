import AVFoundation
import Testing
@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct RTMPStreamOrderingTests {
    enum RecorderRoute: CaseIterable, Sendable {
        case mixer
        case mixerViaStream
        case directViaStream
    }

    @Test(.timeLimit(.minutes(1)), arguments: RecorderRoute.allCases)
    func inputReachesRecorderInOrder(route: RecorderRoute) async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let recorder = StreamRecorder()
        let stream = RTMPStream(connection: RTMPConnection())
        // The queues hold their actor receivers weakly between batches.
        defer { withExtendedLifetime((stream, recorder)) {} }
        if route != .mixer {
            await stream.addOutput(recorder)
        }
        let target: any MediaMixerOutput = route == .mixer ? recorder : stream
        let input: any StreamConvertible = stream

        // Observe delivery on the recorder actor before writer backpressure or
        // timestamp checks can discard a sample and hide a reordering (#1889).
        let frames = AsyncStream<Frame>.makeStream()
        recorder.samples.start(on: recorder) { recorder, input in
            guard let sample = recorder.makeSampleBuffer(input) else {
                Issue.record("Recorder input conversion failed")
                return
            }
            let pts = sample.presentationTimeStamp
            frames.continuation.yield(sample.formatDescription?.mediaType == .audio ? .audio(pts) : .video(pts))
        }

        // One synchronous producer, with both receiving actors free to run.
        let expected = try submitBurst(count: 1024) { audio, when, video in
            if route == .directViaStream {
                input.append(audio, when: when)
                input.append(video)
            } else {
                target.mixer(mixer, didOutput: audio, when: when)
                target.mixer(mixer, didOutput: video)
            }
        }
        if route != .mixer {
            await input.flushInput()
        }
        await recorder.samples.finish()
        frames.continuation.finish()
        var received = frames.stream.makeAsyncIterator()
        for (index, frame) in expected.enumerated() {
            let next = await received.next()
            try #require(next == frame, "Callback \(index)")
        }
        #expect(await received.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func mixedCallbacksReachOutputsInOrderBeforePublishing() async throws {
        let stream = RTMPStream(connection: RTMPConnection())
        let output = Output()
        await stream.addOutput(output)
        let expected = try await submitBurst(to: stream)
        #expect(await output.drain(stream) == expected)
    }

    @Test(arguments: [false, true])
    func videoLimitAppliesOnlyToPendingMixerInput(direct: Bool) async throws {
        let stream = RTMPStream(connection: RTMPConnection())
        let output = Output()
        await stream.addOutput(output)
        await stream.setVideoInputBufferCounts(1)
        let expected = try await submitBurst(to: stream, mode: direct ? .direct : .mixer)
        let received = await output.drain(stream)
        // An attached recorder or preview sees all PCM and only the newest waiting image.
        let filtered = expected.filter {
            if case .audio = $0 { return true }
            return false
        }
        #expect(received == (direct ? expected : filtered + expected.suffix(1)))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [0, 1])
    func interleavedDirectAndMixerInputShareOneFIFO(videoLimit: Int) async throws {
        let stream = RTMPStream(connection: RTMPConnection())
        let output = Output()
        await stream.addOutput(output)
        await stream.setVideoInputBufferCounts(videoLimit)
        var expected = try await submitBurst(to: stream, mode: .alternating, count: 4)
        if videoLimit == 1 {
            // The second mixer image replaces the first. Both direct images survive.
            expected.remove(at: 1)
        }
        #expect(await output.drain(stream) == expected)
    }

    private enum InputMode {
        case mixer
        case direct
        case alternating
    }

    // Hold the stream actor for the entire burst so every callback queues before delivery.
    private func submitBurst(to stream: isolated RTMPStream, mode: InputMode = .mixer, count: Int = 128) throws -> [Frame] {
        let mixer = MediaMixer(captureSessionMode: .manual)
        var direct = mode == .direct
        return try submitBurst(count: count) { audio, when, video in
            if direct {
                stream.append(audio, when: when)
                stream.append(video)
            } else {
                stream.mixer(mixer, didOutput: audio, when: when)
                stream.mixer(mixer, didOutput: video)
            }
            if mode == .alternating { direct.toggle() }
        }
    }

    private func submitBurst(count: Int, submit: (AVAudioPCMBuffer, AVAudioTime, CMSampleBuffer) -> Void) throws -> [Frame] {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let audio = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        audio.frameLength = 1024
        audio.muted(true)
        var pixelBuffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixelBuffer) == kCVReturnSuccess)
        let image = try #require(pixelBuffer)
        let description = try CMVideoFormatDescription(imageBuffer: image)
        var expected: [Frame] = []
        for index in 0..<count {
            let sampleTime = Int64(index * 1024)
            let pts = CMTime(value: Int64(index), timescale: 60)
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            let video = try CMSampleBuffer(imageBuffer: image, formatDescription: description, sampleTiming: timing)
            let when = AVAudioTime(sampleTime: sampleTime, atRate: 48_000)
            submit(audio, when, video)
            expected.append(.audio(CMTime(value: sampleTime, timescale: 48_000)))
            expected.append(.video(pts))
        }
        return expected
    }

    private enum Frame: Equatable, Sendable {
        case audio(CMTime)
        case video(CMTime)
    }

    private final class Output: StreamOutput {
        let frames = AsyncStream<Frame>.makeStream()

        func drain(_ stream: RTMPStream) async -> [Frame] {
            await stream.flushInput()
            frames.continuation.finish()
            var received: [Frame] = []
            for await frame in frames.stream { received.append(frame) }
            return received
        }

        func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
            frames.continuation.yield(.audio(when.makeTime()))
        }

        func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
            frames.continuation.yield(.video(video.presentationTimeStamp))
        }
    }
}
