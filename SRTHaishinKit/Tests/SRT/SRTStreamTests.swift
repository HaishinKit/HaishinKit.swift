import AVFoundation
import Foundation
import HaishinKit
@testable import SRTHaishinKit
import Testing

@Suite actor SRTStreamTests {
    @Test(.timeLimit(.minutes(1)))
    func directInputSharesMixerOrderAndBypassesTheVideoLimit() async throws {
        let connection = SRTConnection()
        defer { withExtendedLifetime(connection) {} }
        let stream = SRTStream(connection: connection)
        let output = Output()
        await stream.addOutput(output)
        await stream.setVideoInputBufferCounts(1)
        try await Self.submit(to: stream)
        await stream.flushInput()
        output.times.continuation.finish()
        var times: [CMTime] = []
        for await time in output.times.stream { times.append(time) }
        // Only the first waiting mixer image is replaceable.
        #expect(times == (1...4).map { CMTime(value: Int64($0), timescale: 30) })
    }

    private static func submit(to stream: isolated SRTStream) throws {
        // Hold the actor until all five inputs are waiting.
        let mixer = MediaMixer(captureSessionMode: .manual)
        var pixels: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixels) == kCVReturnSuccess)
        let image = try #require(pixels)
        let format = try CMVideoFormatDescription(imageBuffer: image)
        func video(_ index: Int64) throws -> CMSampleBuffer {
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMTime(value: index, timescale: 30),
                                            decodeTimeStamp: .invalid)
            return try CMSampleBuffer(imageBuffer: image, formatDescription: format, sampleTiming: timing)
        }
        let audio = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: audio, frameCapacity: 1024))
        pcm.frameLength = 1024
        pcm.floatChannelData?.pointee.update(repeating: 0, count: 1024)
        stream.mixer(mixer, didOutput: try video(0))
        stream.append(try video(1))
        stream.append(pcm, when: AVAudioTime(sampleTime: 3200, atRate: 48_000))
        stream.mixer(mixer, didOutput: try video(3))
        stream.append(try video(4))
    }

    private final class Output: StreamOutput {
        let times = AsyncStream<CMTime>.makeStream()

        func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
            times.continuation.yield(when.makeTime())
        }

        func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
            times.continuation.yield(video.presentationTimeStamp)
        }
    }

    @Test func activePlaybackRejectsBufferChangesUntilStopped() async throws {
        let listener = SRTConnection()
        let connection = SRTConnection()
        let accepting = Task { try await listener.connect(URL(string: "srt://:10002")) }
        do {
            try await listener.waitUntilListening()
            try await connection.connect(URL(string: "srt://127.0.0.1:10002?conntimeo=1000&rcvtimeo=2000"))
            try await accepting.value
            let stream = SRTStream(connection: connection)
            try await stream.setBufferTime(0.3)
            await stream.play()
            #expect(await stream.readyState == .playing)
            do {
                try await stream.setBufferTime(0.8)
                Issue.record("Active playback accepted a buffer change")
            } catch SRTStream.Error.invalidState {
                #expect(await stream.bufferTime == 0.3)
            }
            await stream.close()
            try await stream.setBufferTime(0.8)
            #expect(await stream.bufferTime == 0.8)
        } catch {
            await listener.close()
            await connection.close()
            accepting.cancel()
            throw error
        }
        await listener.close()
        await connection.close()
    }

    @Test func bufferTimeValidatesDurationAndPreservesTheAcceptedValue() async throws {
        let stream = SRTStream(connection: .init())
        #expect(await stream.bufferTime == 0)
        try await stream.setBufferTime(0.3)
        #expect(await stream.bufferTime == 0.3)
        for invalid in [-1.0, 1.001, 300, .greatestFiniteMagnitude, .infinity, -.infinity, .nan] {
            do {
                try await stream.setBufferTime(invalid)
                Issue.record("Invalid duration accepted")
            } catch SRTStream.Error.invalidBufferTime {
                #expect(await stream.bufferTime == 0.3)
            }
        }
        try await stream.setBufferTime(1)
        #expect(await stream.bufferTime == 1)
        try await stream.setBufferTime(0)
        #expect(await stream.bufferTime == 0)
    }

    @Test func unsupportedAudioCodec() async {
        await #expect(throws: SRTStream.Error.unsupportedCodec.self) {
            let stream = SRTStream(connection: .init())
            var audio = AudioCodecSettings()
            audio.format = .opus
            try await stream.setAudioSettings(audio)
        }
    }
}
