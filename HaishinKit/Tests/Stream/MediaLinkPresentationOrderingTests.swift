@preconcurrency import CoreMedia
import CoreVideo
import Testing
@testable import HaishinKit

/// A reproducible acceptance case for the separate presentation-ordering work.
@Suite struct MediaLinkPresentationOrderingTests {
    @Test func lateBFramesNeedOrderingWithoutDiscardingAValidTimeline() async throws {
        let link = MediaLink()
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await sample in output { times.append(sample.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        await link.enqueue(try frame(0))
        await link.advanceFrame(0)
        // A reference picture can complete before the intervening B pictures.
        await link.enqueue(try frame(3))
        await link.advanceFrame(0.25)
        await link.advanceFrame(0)
        await link.enqueue(try frame(1))
        await link.enqueue(try frame(2))
        await link.advanceFrame(0)
        await link.stopRunning()
        let actual = await reader.value
        // Keep this visible as an unresolved acceptance condition. A future fix
        // must remove this annotation and preserve seek/wrap behavior as well.
        withKnownIssue("Presentation ordering is deferred from PR #2033; do not restore a global PTS high-water filter.") {
            #expect(actual == (0...3).map { CMTime(value: Int64($0), timescale: 30) })
        }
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
