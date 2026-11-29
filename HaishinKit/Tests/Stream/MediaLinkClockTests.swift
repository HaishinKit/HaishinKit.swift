@preconcurrency import CoreMedia
import CoreVideo
import Testing
@testable import HaishinKit

@Suite struct MediaLinkClockTests {
    @Test func earlierPresentationTimesRemainDeliverableAndRestartAcceptsANewTimeline() async throws {
        let link = MediaLink()
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await frame in output { times.append(frame.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        await link.enqueue(try frame(seconds: 20))
        await link.advanceFrame(1.0 / 60)
        await link.enqueue(try frame(seconds: 0))
        await link.enqueue(try frame(seconds: 21))
        await link.advanceFrame(2)
        await link.advanceFrame(0)
        await link.stopRunning()
        #expect(await reader.value == [CMTime(value: 20, timescale: 1), .zero, CMTime(value: 21, timescale: 1)])

        let restarted = await link.dequeue
        let next = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await frame in restarted { times.append(frame.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        await link.enqueue(try frame(seconds: 0))
        await link.advanceFrame(1.0 / 60)
        await link.stopRunning()
        #expect(await next.value == [.zero])
    }

    @Test func waitingForFirstVideoDoesNotMakeFutureFramesDue() async throws {
        let link = MediaLink()
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await frame in output { times.append(frame.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        // Simulate elapsed startup time without waiting on a real display. The
        // first decoded frame should establish time zero for video-only playback.
        await link.advanceFrame(60)
        await link.enqueue(try frame(seconds: 20))
        await link.enqueue(try frame(seconds: 50))
        await link.advanceFrame(1.0 / 60)
        await link.stopRunning()
        #expect(await reader.value == [CMTime(value: 20, timescale: 1)])
    }

    private func frame(seconds: Int64) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess)
        let image = try #require(pixel)
        var description: CMVideoFormatDescription?
        try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description) == noErr)
        let resolved = try #require(description)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: seconds, timescale: 1), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
            formatDescription: resolved, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
