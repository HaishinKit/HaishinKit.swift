import CoreMedia
import Foundation
import Testing

@testable import HaishinKit

@Suite struct FpsControllerTests {
    @Test func exactFractionalIntervalsAtALargeTimeOrigin() {
        var controller = FpsController()
        let interval = 1001.0 / 30_000
        #expect(!controller.shouldEncode(.invalid, minimumInterval: interval))
        #expect(!controller.shouldEncode(.indefinite, minimumInterval: interval))
        let start = CMTime(value: 86_400, timescale: 1)
        controller.didSubmit(start)
        let early = start + CMTime(value: 3002, timescale: 90_000)
        let boundary = start + CMTime(value: 3003, timescale: 90_000)
        #expect(!controller.shouldEncode(early, minimumInterval: interval))
        #expect(controller.shouldEncode(boundary, minimumInterval: interval))
    }

    @Test func minimumIntervalAtFiftyFramesPerSecond() {
        for (inputRate, expectedCount): (CMTimeScale, Int) in [(50, 50), (60, 30), (100, 50)] {
            var controller = FpsController()
            var count = 0
            for index in 0..<inputRate {
                let time = CMTime(value: Int64(index), timescale: inputRate)
                if controller.shouldEncode(time, minimumInterval: 1.0 / 50) {
                    controller.didSubmit(time)
                    count += 1
                }
            }
            #expect(count == expectedCount)
        }
    }

    @Test func legacyVideoToolboxAcceptsZeroAndExactFrameIntervalsAcrossRestarts() throws {
        let codec = VideoToolboxCodec()
        codec.settings = .init(videoSize: .init(width: 64, height: 48), allowFrameReordering: false)
        for interval in [0.0, 1.0 / 30] {
            codec.settings.frameInterval = interval
            let output = VideoCodecTestOutput()
            codec.setOutput { output.videoCodec(didOutput: $0) }
            codec.startRunning()
            defer { codec.stopRunning() }
            for index in [0, 1, 1, 0, 2, 3, 4] {
                codec.append(try frame(index: index))
            }
            let session = try #require(codec.session)
            try #require(session.completeFrames() == noErr)
            let expected = (0...4).map { CMTime(value: Int64($0), timescale: 30) }
            #expect(output.snapshot.map(\.presentationTimeStamp) == expected)
        }
    }

    @Test func registeredEncoderThrottlesFromTheLastAcceptedFrame() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let factory = VideoCodecCounterTestFactory(identifier: UUID().uuidString, outputs: outputs)
        try await VideoCodecRegistry.shared.register(factory)
        let codec = VideoCodec()
        let output = VideoCodecTestOutput()
        codec.delegate = output
        defer {
            codec.stopRunning()
            withExtendedLifetime(output) {}
        }
        var settings = VideoCodecSettings(codec: VideoCodecCounterTestFactory.codec, codecFactoryIdentifier: factory.identifier)
        settings.frameInterval = 1.0 / 30
        try codec.configure(settings)
        codec.startRunning()
        for index in [0, 1, 1, 0, 2, 3, 4] {
            codec.append(try frame(index: index))
        }
        #expect(outputs.count == 5)

        settings.frameInterval = 2.0 / 30
        try codec.configure(settings)
        codec.append(try frame(index: 5))
        #expect(outputs.count == 5)
        codec.append(try frame(index: 6))
        #expect(outputs.count == 6)

        codec.stopRunning()
        codec.startRunning()
        codec.append(try frame(index: 0))
        #expect(outputs.count == 7)

        // With throttling disabled, the selected factory owns timestamp validation.
        settings.frameInterval = 0
        try codec.configure(settings)
        for index in [1, 1, 0] { codec.append(try frame(index: index)) }
        #expect(outputs.count == 10)
    }

    private func frame(index: Int) throws -> CMSampleBuffer {
        let source = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 64, height: 48))
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMTime(value: Int64(index), timescale: 30),
                                        decodeTimeStamp: .invalid)
        return try CMSampleBuffer(copying: source, withNewTiming: [timing])
    }
}
