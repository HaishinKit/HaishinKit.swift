@preconcurrency import CoreMedia
import CoreVideo
import Testing
@testable import HaishinKit

@Suite struct MediaLinkPresentationOrderingTests {
    @Test func bitstreamLookaheadOrdersReferenceAndBFramesWithoutDropping() throws {
        let buffer = try VideoFrameReorderBuffer(depth: 2)
        var actual: [CMSampleBuffer] = []
        for index: Int64 in [0, 3, 1, 2, 6, 4, 5] {
            actual += try buffer.append(frame(index))
        }
        actual += buffer.finish()
        #expect(actual.map(\.presentationTimeStamp) == (0...6).map { CMTime(value: Int64($0), timescale: 30) })
        #expect(buffer.finish().isEmpty)
    }

    @Test func zeroDepthHasNoExtraFrameWaitAndCancellationRejectsLateOutput() throws {
        let buffer = try VideoFrameReorderBuffer(depth: 0)
        #expect(try buffer.append(frame(0)).count == 1)
        buffer.invalidate()
        #expect(try buffer.append(frame(1)).isEmpty)
        #expect(buffer.finish().isEmpty)
    }

    @Test func aNewEpochRebasesForwardOrBackwardAndRejectsOnlyRetiredEpochs() async throws {
        let link = MediaLink()
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await sample in output { times.append(sample.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        let first = try frame(18_000) // 600 seconds before the seek.
        VideoPlaybackTimeline.setDecoded(1, on: first)
        await link.enqueue(first)
        await link.advanceFrame(0)
        let rewound = try frame(300)
        VideoPlaybackTimeline.setDecoded(2, on: rewound)
        await link.enqueue(rewound)
        await link.advanceFrame(0)
        let stale = try frame(18_001)
        VideoPlaybackTimeline.setDecoded(1, on: stale)
        await link.enqueue(stale)
        let forward = try frame(54_000)
        VideoPlaybackTimeline.setDecoded(3, on: forward)
        await link.enqueue(forward)
        await link.advanceFrame(0)
        await link.stopRunning()
        #expect(await reader.value == [first.presentationTimeStamp, rewound.presentationTimeStamp, forward.presentationTimeStamp])
    }

    private func frame(_ index: Int64) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess)
        let image = try #require(pixel)
        var description: CMVideoFormatDescription?
        try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description) == noErr)
        let format = try #require(description)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: index, timescale: 30), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
