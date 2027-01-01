import AVFoundation
import CoreImage
import Testing

@testable import HaishinKit

@ScreenActor
@Suite struct ScreenTests {
    private final class FrameCounter: VideoEffect {
        private(set) var count = 0

        func execute(_ image: CIImage) -> CIImage {
            count += 1
            return image
        }
    }

    private let duration = CMTime(value: 1, timescale: 30)

    private func sample(at time: CMTime) throws -> CMSampleBuffer {
        let source = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 32, height: 32))
        let timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        return try CMSampleBuffer(copying: source, withNewTiming: [timing])
    }

    @Test func captureTimingDoesNotHoldBackTheMainImageOrRetimeTheOutput() throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        let counter = FrameCounter()
        try #require(screen.registerVideoEffect(counter))

        // The camera alternates between 31 and 35 2/3 ms, just ahead of the output.
        for index in 0..<12 {
            let tick = CMTime(value: 150 + Int64(index), timescale: 30)
            let offset: Int64 = index.isMultiple(of: 2) ? 130 : 60
            let pts = tick + CMTime(value: offset, timescale: 30_000)
            screen.append(0, buffer: try sample(at: pts), isMainTrack: true)
            let output = try #require(screen.makeSampleBuffer(presentationTimeStamp: tick, duration: duration))
            #expect(output.presentationTimeStamp == tick)
            #expect(output.duration == duration)
            #expect(screen.renderer.presentationTimeStamp == tick)
        }
        #expect(counter.count == 12)
    }

    @Test func captureTimeOnlyAppliesToTheMatchingTrackForOneLayout() throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        screen.videoTrackScreenObject.track = 7
        let second = VideoScreenObject()
        try screen.addChild(second)
        let main = FrameCounter()
        let other = FrameCounter()
        try #require(screen.registerVideoEffect(main))
        try #require(second.registerVideoEffect(other))
        let tick = CMTime(value: 150, timescale: 30)
        let frame = try sample(at: tick + CMTime(value: 1, timescale: 1_000))
        screen.append(0, buffer: frame)
        screen.append(7, buffer: frame, isMainTrack: true)
        _ = try #require(screen.makeSampleBuffer(presentationTimeStamp: tick, duration: duration))
        #expect(main.count == 1)
        #expect(other.count == 0)
        screen.append(7, buffer: frame)
        _ = try #require(screen.makeSampleBuffer(presentationTimeStamp: tick, duration: duration))
        #expect(main.count == 1)
        _ = try #require(screen.makeSampleBuffer(presentationTimeStamp: tick + duration, duration: duration))
        #expect(main.count == 2)
        #expect(other.count == 1)
    }

    @Test(arguments: [false, true])
    func restartUsesFreshTimingWhetherCaptureOrRenderArrivesFirst(captureFirst: Bool) throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        let counter = FrameCounter()
        try #require(screen.registerVideoEffect(counter))
        try #require(screen.prepareVideo(generation: 1))
        let start = CMTime(value: 600, timescale: 30)
        screen.append(0, buffer: try sample(at: start + duration), isMainTrack: true)
        screen.reset()
        if captureFirst {
            screen.append(0, buffer: try sample(at: start + duration), isMainTrack: true)
        }
        try #require(screen.prepareVideo(generation: 1))
        let frame = try #require(screen.makeSampleBuffer(presentationTimeStamp: start, duration: duration))
        #expect(frame.presentationTimeStamp == start)
        #expect(counter.count == (captureFirst ? 1 : 0))
        if !captureFirst {
            screen.append(0, buffer: try sample(at: start + duration), isMainTrack: true)
        }
        _ = try #require(screen.makeSampleBuffer(presentationTimeStamp: start + duration, duration: duration))
        #expect(counter.count == 1)
    }

    @Test func modeChangeDiscardsThePreviousPresentationTimestamp() throws {
        let screen = Screen()
        screen.size = .init(width: 64, height: 64)
        try #require(screen.prepareVideo(generation: 1))
        let later = CMTime(value: 30, timescale: 1)
        let earlier = CMTime(value: 20, timescale: 1)
        _ = try #require(screen.makeSampleBuffer(presentationTimeStamp: later, duration: duration))
        #expect(screen.makeSampleBuffer(presentationTimeStamp: earlier, duration: duration) == nil)
        try #require(screen.prepareVideo(generation: 2))
        #expect(!screen.prepareVideo(generation: 1))
        let frame = try #require(screen.makeSampleBuffer(presentationTimeStamp: earlier, duration: duration))
        #expect(frame.presentationTimeStamp == earlier)
    }
}
