import AVFoundation
import Testing

@testable import HaishinKit

@ScreenActor
@Suite struct ScreenTests {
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
