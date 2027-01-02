import AVFoundation
import CoreImage
import Testing

@testable import HaishinKit

@ScreenActor
@Suite(.timeLimit(.minutes(1))) struct ScreenTests {
    private final class LayoutSignal: ScreenDelegate {
        let events = AsyncStream<Void>.makeStream()

        func screen(_ screen: Screen, willLayout time: CMTime) {
            events.continuation.yield(())
        }
    }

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

    // Keep the worker pending until the test gets back onto ScreenActor.
    private func withPendingRender(
        _ screen: Screen, at time: CMTime, perform: (Task<Bool, Never>) async throws -> Void
    ) async throws -> Bool {
        let signal = LayoutSignal()
        screen.delegate = signal
        let task = Task { @ScreenActor in
            defer { signal.events.continuation.finish() }
            return await screen.makeSampleBuffer(presentationTimeStamp: time, duration: duration) != nil
        }
        do {
            screen.renderQueue.suspend()
            defer { screen.renderQueue.resume() }
            var events = signal.events.stream.makeAsyncIterator()
            _ = try #require(await events.next())
            try await perform(task)
        }
        return await task.value
    }

    @Test(arguments: [false, true])
    func stopDrainsRenderingAfterReconfiguration(changeRate: Bool) async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let screen = mixer.screen
        screen.size = .init(width: 32, height: 32)
        let signal = LayoutSignal()
        screen.delegate = signal
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        var events = signal.events.stream.makeAsyncIterator()
        var released = false
        let stop: Task<Bool, Never>
        do {
            screen.renderQueue.suspend()
            defer {
                released = true
                screen.renderQueue.resume()
            }
            await mixer.startRunning()
            _ = try #require(await events.next())
            if changeRate {
                try await mixer.setFrameRate(50)
            } else {
                await mixer.setVideoMixerSettings(.init(mode: .passthrough))
            }
            stop = Task { @ScreenActor in
                await mixer.stopRunning()
                return released
            }
            while await mixer.isRunning { await Task.yield() }
            // Give a premature reset time to complete with the worker still paused.
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(await stop.value)
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        await mixer.startRunning()
        _ = try #require(await events.next())
        await mixer.stopRunning()
    }

    @Test func inputArrivingDuringRenderingIsUsedByTheNextLayout() async throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        let counter = FrameCounter()
        try #require(screen.registerVideoEffect(counter))
        let tick = CMTime(value: 150, timescale: 30)
        let next = tick + duration
        let rendered = try await withPendingRender(screen, at: tick) { _ in
            screen.append(0, buffer: try sample(at: next + duration), isMainTrack: true)
            #expect(screen.hasPendingMainInput)
            #expect(await screen.makeSampleBuffer(presentationTimeStamp: next, duration: duration) == nil)
        }
        #expect(rendered)
        #expect(counter.count == 0)
        _ = try #require(await screen.makeSampleBuffer(presentationTimeStamp: next, duration: duration))
        #expect(!screen.hasPendingMainInput)
        #expect(counter.count == 1)
    }

    enum Change: CaseIterable {
        case cancel, reset, resize, track, dynamicRange
    }

    @Test(arguments: Change.allCases)
    func invalidatedFrameIsNotDelivered(change: Change) async throws {
        let screen = Screen()
        screen.size = .init(width: 32, height: 32)
        let tick = CMTime(value: 150, timescale: 30)
        let rendered = try await withPendingRender(screen, at: tick) { task in
            switch change {
            case .cancel:
                task.cancel()
            case .reset:
                screen.reset()
            case .resize:
                screen.size = .init(width: 64, height: 64)
            case .track:
                screen.videoTrackScreenObject.track = 1
            case .dynamicRange:
                screen.dynamicRangeMode = .hdr
            }
        }
        #expect(!rendered)
        let next = try #require(await screen.makeSampleBuffer(presentationTimeStamp: tick + duration, duration: duration))
        #expect(next.presentationTimeStamp == tick + duration)
    }

    @Test func captureTimingDoesNotHoldBackTheMainImageOrRetimeTheOutput() async throws {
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
            let output = try #require(await screen.makeSampleBuffer(presentationTimeStamp: tick, duration: duration))
            #expect(output.presentationTimeStamp == tick)
            #expect(output.duration == duration)
            #expect(screen.renderer.presentationTimeStamp == tick)
        }
        #expect(counter.count == 12)
    }

    @Test func captureTimeOnlyAppliesToTheMatchingTrackForOneLayout() async throws {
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
        _ = try #require(await screen.makeSampleBuffer(presentationTimeStamp: tick, duration: duration))
        #expect(main.count == 1)
        #expect(other.count == 0)
        screen.append(7, buffer: frame)
        _ = try #require(await screen.makeSampleBuffer(presentationTimeStamp: tick, duration: duration))
        #expect(main.count == 1)
        _ = try #require(await screen.makeSampleBuffer(presentationTimeStamp: tick + duration, duration: duration))
        #expect(main.count == 2)
        #expect(other.count == 1)
    }

    @Test(arguments: [false, true])
    func restartUsesFreshTimingWhetherCaptureOrRenderArrivesFirst(captureFirst: Bool) async throws {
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
        let frame = try #require(await screen.makeSampleBuffer(presentationTimeStamp: start, duration: duration))
        #expect(frame.presentationTimeStamp == start)
        #expect(counter.count == (captureFirst ? 1 : 0))
        if !captureFirst {
            screen.append(0, buffer: try sample(at: start + duration), isMainTrack: true)
        }
        _ = try #require(await screen.makeSampleBuffer(presentationTimeStamp: start + duration, duration: duration))
        #expect(counter.count == 1)
    }

    @Test func modeChangeDiscardsThePreviousPresentationTimestamp() async throws {
        let screen = Screen()
        screen.size = .init(width: 64, height: 64)
        try #require(screen.prepareVideo(generation: 1))
        let later = CMTime(value: 30, timescale: 1)
        let earlier = CMTime(value: 20, timescale: 1)
        _ = try #require(await screen.makeSampleBuffer(presentationTimeStamp: later, duration: duration))
        #expect(await screen.makeSampleBuffer(presentationTimeStamp: earlier, duration: duration) == nil)
        try #require(screen.prepareVideo(generation: 2))
        #expect(!screen.prepareVideo(generation: 1))
        let frame = try #require(await screen.makeSampleBuffer(presentationTimeStamp: earlier, duration: duration))
        #expect(frame.presentationTimeStamp == earlier)
    }
}
