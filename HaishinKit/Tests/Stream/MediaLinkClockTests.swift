@preconcurrency import CoreMedia
import CoreVideo
@preconcurrency import AVFoundation
import Testing
@testable import HaishinKit

@Suite struct MediaLinkClockTests {
    @Test func earlierPresentationTimesRemainDeliverableAndRestartAcceptsANewTimeline() async throws {
        let link = MediaLink(displayLink: nil)
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await frame in output { times.append(frame.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        await link.enqueue(try frame(seconds: 20))
        await link.advanceFrame(at: 10)
        await link.enqueue(try frame(seconds: 0))
        await link.enqueue(try frame(seconds: 21))
        // The next delivered tick includes the two seconds skipped by the consumer.
        await link.advanceFrame(at: 12)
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
        // A tick from the previous run can reach the actor after cancellation.
        let staleTick = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await link.advanceFrame(at: 60)
        }
        await staleTick.value
        await link.advanceFrame(at: 0)
        await link.stopRunning()
        #expect(await next.value == [.zero])
    }

    @Test func waitingForFirstVideoDoesNotMakeFutureFramesDue() async throws {
        let link = MediaLink(displayLink: nil)
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await frame in output { times.append(frame.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        // Simulate elapsed startup time without waiting on a real display. The
        // first decoded frame should establish time zero for video-only playback.
        await link.advanceFrame(at: 60)
        await link.enqueue(try frame(seconds: 20))
        await link.enqueue(try frame(seconds: 50))
        await link.advanceFrame(at: 60 + 1.0 / 60)
        await link.stopRunning()
        #expect(await reader.value == [CMTime(value: 20, timescale: 1)])
    }

    @Test func bufferingHoldsAnEarlyReferenceUntilEarlierPicturesArrive() async throws {
        let link = MediaLink(displayLink: nil)
        let engine = AVAudioEngine()
        let player = AudioPlayer(audioEngine: engine)
        let node = await player.makePlayerNode()
        // An attached player without incoming audio must not stall video.
        await link.setAudioPlayer(node)
        await link.setBufferTime(0.3)
        let output = await link.dequeue
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await frame in output { times.append(frame.presentationTimeStamp) }
            return times
        }
        await link.startRunning()
        await link.advanceFrame(at: 0)
        await link.enqueue(try frame(seconds: 3))
        // Even an overdue reference must remain buffered for the configured window.
        await link.advanceFrame(at: 100)
        await link.enqueue(try frame(seconds: 1))
        try await Task.sleep(nanoseconds: 350_000_000)
        await link.advanceFrame(at: 100.35)
        await link.stopRunning()
        #expect(await reader.value == [CMTime(value: 1, timescale: 1), CMTime(value: 3, timescale: 1)])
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
