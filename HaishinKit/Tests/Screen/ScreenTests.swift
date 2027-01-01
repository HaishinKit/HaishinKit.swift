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

    @Test func captureTimingDoesNotHoldBackTheMainImageOrRetimeTheOutput() throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        let counter = FrameCounter()
        try #require(screen.registerVideoEffect(counter))
        let source = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 32, height: 32))
        let interval = 1.0 / 30
        _ = try #require(screen.makeSampleBuffer(.init(timestamp: 5 - interval, targetTimestamp: 5)))

        // Alternate 31 and 35 2/3 ms. Neither capture latency lands on the
        // 0.1 ms grid used to timestamp the composed output.
        for index in 0..<12 {
            let tick = 5 + Double(index) * interval
            let offset = index.isMultiple(of: 2) ? 301 : 371
            let pts = CMTime(value: Int64(150_000 + 1_000 * index - offset), timescale: 30_000)
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
            let frame = try CMSampleBuffer(copying: source, withNewTiming: [timing])
            screen.append(0, buffer: frame)
            screen.setVideoCaptureLatency(pts)
            let output = try #require(screen.makeSampleBuffer(.init(timestamp: tick, targetTimestamp: tick + interval)))
            let latency = index.isMultiple(of: 2) ? 0.0101 : 0.0124
            #expect(output.presentationTimeStamp == CMTime(seconds: tick - latency, preferredTimescale: 1_000_000_000))
            #expect(output.presentationTimeStamp < pts)
            #expect(screen.renderer.presentationTimeStamp == output.presentationTimeStamp)
        }
        #expect(counter.count == 12)
    }

    @Test func captureTimeOnlyAppliesToTheMatchingTrackForOneDisplayTick() throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        screen.videoTrackScreenObject.track = 7
        let second = VideoScreenObject()
        try screen.addChild(second)
        let main = FrameCounter()
        let other = FrameCounter()
        try #require(screen.registerVideoEffect(main))
        try #require(second.registerVideoEffect(other))
        let source = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 32, height: 32))
        let pts = CMTime(value: 99_799, timescale: 20_000)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        let frame = try CMSampleBuffer(copying: source, withNewTiming: [timing])
        _ = try #require(screen.makeSampleBuffer(.init(timestamp: 4.97, targetTimestamp: 5)))
        screen.append(0, buffer: frame)
        screen.append(7, buffer: frame)
        screen.setVideoCaptureLatency(pts, track: 7)
        let tick = DisplayLinkTime(timestamp: 5, targetTimestamp: 5.03)
        _ = try #require(screen.makeSampleBuffer(tick))
        #expect(main.count == 1)
        #expect(other.count == 0)
        // The next draw without a new capture uses only its own timestamp.
        screen.append(7, buffer: frame)
        _ = try #require(screen.makeSampleBuffer(tick))
        #expect(main.count == 1)
        _ = try #require(screen.makeSampleBuffer(.init(timestamp: 5.03, targetTimestamp: 5.06)))
        #expect(main.count == 2)
        #expect(other.count == 1)
    }

    @Test(arguments: [false, true])
    func restartUsesFreshTimingWhetherCaptureOrDisplayArrivesFirst(captureFirst: Bool) throws {
        let screen = Screen()
        screen.size = .init(width: 64, height: 64)
        let interval = 1.0 / 32
        func render(at time: Double) throws -> Double {
            let frame = try #require(screen.makeSampleBuffer(.init(timestamp: time, targetTimestamp: time + interval)))
            return frame.presentationTimeStamp.seconds
        }

        try #require(screen.prepareVideo(generation: 1))
        _ = try render(at: 10)
        screen.setVideoCaptureLatency(CMTime(value: 10, timescale: 1))
        screen.reset()
        try #require(screen.prepareVideo(generation: 1))

        // Simulate a ten-second pause. A stale display target would push the
        // first PTS into the future and block the next frame after capture resumes.
        if captureFirst {
            screen.setVideoCaptureLatency(CMTime(value: 20, timescale: 1))
        }
        #expect(try render(at: 20) == 20)
        screen.setVideoCaptureLatency(CMTime(value: 20 * 32 + 1, timescale: 32))
        #expect(try render(at: 20 + interval) == 20 + interval)
    }

    @Test func modeChangeDiscardsThePreviousPresentationTimestamp() throws {
        let screen = Screen()
        screen.size = .init(width: 64, height: 64)
        try #require(screen.prepareVideo(generation: 1))
        _ = try #require(screen.makeSampleBuffer(.init(timestamp: 30, targetTimestamp: 30.03)))
        let earlier = DisplayLinkTime(timestamp: 20, targetTimestamp: 20.03)
        #expect(screen.makeSampleBuffer(earlier) == nil)
        try #require(screen.prepareVideo(generation: 2))
        let frame = try #require(screen.makeSampleBuffer(earlier))
        #expect(frame.presentationTimeStamp.seconds == 20)
    }
}
