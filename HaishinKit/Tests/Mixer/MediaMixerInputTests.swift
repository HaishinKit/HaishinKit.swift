import AVFoundation
import Testing

@testable import HaishinKit

@Suite(.timeLimit(.minutes(1)))
struct MediaMixerInputTests {
    @Test func applicationStateTracksSetupAndRestartsBeforeTheConsumerRuns() async {
        let center = NotificationCenter()
        let background = Notification.Name("background")
        let foreground = Notification.Name("foreground")
        let state = MixerApplicationState(center: center, background: background, foreground: foreground)
        #expect(!state.isInBackground)
        center.post(name: background, object: nil)
        #expect(state.isInBackground)
        var changes = state.changes.makeAsyncIterator()
        _ = await changes.next()
        center.post(name: foreground, object: nil)
        center.post(name: background, object: nil)
        center.post(name: foreground, object: nil)
        #expect(!state.isInBackground)
        _ = await changes.next()
        #expect(!state.isInBackground)
    }

    @Test func anOutputAddedDuringRenderingStartsWithTheNextFrame() {
        let outputs = RenderOutputs()
        let output = Output()
        outputs.add(output)
        let frame = outputs.snapshot()
        outputs.remove(output)
        outputs.add(output)
        var count = 0
        outputs.forEachSelected(in: frame) { _ in count += 1 }
        #expect(count == 0)
        outputs.forEachSelected(in: outputs.snapshot()) { _ in count += 1 }
        #expect(count == 1)
    }

    @Test(arguments: [false, true])
    func removingAnOutputDuringDeliveryInvalidatesTheCurrentFrame(readd: Bool) {
        let outputs = RenderOutputs()
        let first = Output()
        let second = Output()
        let source = Output(videoTrackId: 0)
        outputs.add(first)
        outputs.add(second)
        outputs.add(source)
        var received: [ObjectIdentifier] = []
        outputs.forEachSelected(in: outputs.snapshot()) { output in
            received.append(ObjectIdentifier(output))
            if output === first {
                outputs.remove(second)
                if readd { outputs.add(second) }
            }
        }
        #expect(received == [ObjectIdentifier(first)])
        received.removeAll()
        outputs.forEachSelected(in: outputs.snapshot()) { received.append(ObjectIdentifier($0)) }
        #expect(received == (readd ? [first, second] : [first]).map(ObjectIdentifier.init))
    }

    @ScreenActor
    @Test func passthroughFollowsTheLastOffscreenDelivery() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        mixer.screen.size = .init(width: 32, height: 32)
        let output = Output()
        let input = try makeImage(1)
        await mixer.addOutput(output)
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        await mixer.startRunning()
        var frames = output.video.stream.makeAsyncIterator()
        _ = try #require(await frames.next())
        await mixer.setVideoMixerSettings(.init(mode: .passthrough))
        mixer.append(input)
        while let sample = await frames.next() {
            if sample === input { break }
        }
        await mixer.stopRunning()
        output.video.continuation.finish()
        #expect(await frames.next() == nil)
    }

    @Test func manualVideoKeepsInputOrderAndStorageAcrossRestarts() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = Output()
        await mixer.addOutput(output)
        var frames = output.video.stream.makeAsyncIterator()
        for run in 0..<2 {
            mixer.append(try makeImage(0))
            await mixer.startRunning()
            await mixer.startRunning()
            let samples = try (1...64).map { try makeImage(Int64(run * 64 + $0)) }
            for sample in samples {
                mixer.append(sample)
            }
            for sample in samples {
                let received = try #require(await frames.next())
                #expect(received === sample)
            }
            await mixer.stopRunning()
        }
    }

    @Test func manualInputCanRunOnTheCaptureCallbackQueue() async throws {
        let video = VideoMixer()
        let image = try makeImage(0)
        let audio = AudioMixerInput(multiTrack: false)
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        let sample = try #require(pcm.makeSampleBuffer(AVAudioTime(sampleTime: 1024, atRate: 48_000)))
        let frames = AsyncStream<VideoMixer.Frame>.makeStream()
        video.start { $0.start { frame in frames.continuation.yield(frame) } }
        audio.start { $0.start { _ in } }
        defer {
            video.finish()
            audio.finish()
        }
        video.queue.sync { video.append(0, buffer: image) }
        video.queue.sync { video.capture(0, sampleBuffer: image, cameraArrival: 10) }
        var input = frames.stream.makeAsyncIterator()
        let manual = try #require(await input.next())
        #expect(manual.input === image)
        #expect(manual.cameraArrival == nil)
        #expect(await input.next()?.cameraArrival == 10)
        audio.queue.sync {
            audio.append(0, buffer: pcm, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
            audio.append(0, buffer: sample)
        }
        #expect(video.inputFormats[0] == image.formatDescription)
        #expect(audio.inputFormats[0] == pcm.format)
    }

    @MainActor
    @Test(arguments: [false, true])
    func videoReleaseCallbackSeesCompletedReplacementOrTrackChange(changeTrack: Bool) async throws {
        final class ReleaseCallback: NSObject {
            let submit: @Sendable () -> Void
            init(_ submit: @escaping @Sendable () -> Void) { self.submit = submit }
            deinit { submit() }
        }

        let mixer = VideoMixer()
        let replacement = try makeImage(1)
        let next = try makeImage(2)
        var installed: MediaQueue<VideoMixer.Frame>?
        mixer.start { queue in
            installed = queue
            queue.start { _ in }
        }
        defer { mixer.finish() }
        let queue = try #require(installed)
        try autoreleasepool {
            let first = try makeImage(0)
            let image = try #require(first.imageBuffer)
            let callback = ReleaseCallback { [weak mixer] in mixer?.append(0, buffer: next) }
            CVBufferSetAttachment(image, "release" as CFString, callback, .shouldNotPropagate)
            mixer.append(0, buffer: first)
        }
        // Release the worker's entire batch so only lastFrame holds the first image.
        await queue.finish()
        var frames: [VideoMixer.Frame] = []
        queue.startIsolated { frames.append($0) }
        if changeTrack {
            mixer.setSettings(.init(isMuted: true, mainTrack: 1))
        }
        mixer.append(changeTrack ? 1 : 0, buffer: replacement)
        await queue.finish()
        let expected = changeTrack ? [next, replacement] : [replacement, next]
        #expect(frames.map(\.input).elementsEqual(expected, by: { $0 === $1 }))
        if changeTrack {
            #expect(frames.allSatisfy { $0.output == nil })
        }
    }

    @Test func concurrentVideoProducersSubmitSynchronouslyInTrackOrder() async throws {
        func submit(_ mixer: isolated MediaMixer, samples: [[CMSampleBuffer]]) {
            // Keep the mixer actor busy while the synchronous producers submit.
            // A per-frame Task on the actor could not update the formats yet.
            DispatchQueue.concurrentPerform(iterations: samples.count) { index in
                for sample in samples[index] {
                    mixer.append(sample, track: UInt8(index))
                }
            }
            #expect(mixer.videoInputFormats.keys.sorted() == [0, 1])
        }

        let mixer = MediaMixer(captureSessionMode: .manual)
        let outputs = [Output(videoTrackId: 0), Output(videoTrackId: 1)]
        let samples = try outputs.map { _ in try (0..<32).map { try makeImage(Int64($0)) } }
        for output in outputs {
            await mixer.addOutput(output)
        }
        await mixer.startRunning()
        await submit(mixer, samples: samples)
        for (output, track) in zip(outputs, samples) {
            var frames = output.video.stream.makeAsyncIterator()
            for sample in track {
                #expect(await frames.next() === sample)
            }
        }
        await mixer.stopRunning()
    }

    @Test(arguments: [false, true])
    func pendingMixedFrameCannotCrossModeChangeOrRestart(restart: Bool) async throws {
        func enqueueAndTransition(_ mixer: isolated MediaMixer, _ sample: CMSampleBuffer, restart: Bool) async {
            // Hold the mixer actor until the old mode or run has ended. The
            // queued frame cannot reach the outputs before the transition.
            mixer.append(sample)
            if restart {
                await mixer.stopRunning()
                await mixer.startRunning()
            } else {
                mixer.setVideoMixerSettings(.init(mode: .offscreen))
                mixer.setVideoMixerSettings(.init(mode: .passthrough))
            }
        }

        let mixer = MediaMixer(captureSessionMode: .manual)
        let raw = Output(videoTrackId: 0)
        let mixed = Output()
        let previous = try makeImage(0)
        let next = try makeImage(1)
        await mixer.addOutput(raw)
        await mixer.addOutput(mixed)
        await mixer.startRunning()
        await enqueueAndTransition(mixer, previous, restart: restart)
        mixer.append(next)
        var program = mixed.video.stream.makeAsyncIterator()
        let first = try #require(await program.next())
        await mixer.stopRunning()
        #expect(first === next)

        // A mode change preserves source tracks. A restart cancels all pending input.
        raw.video.continuation.finish()
        var source = raw.video.stream.makeAsyncIterator()
        if !restart {
            #expect(await source.next() === previous)
        }
        #expect(await source.next() === next)
        #expect(await source.next() == nil)
    }

    @Test func mixerReadsCurrentTracksFromActorOutput() async throws {
        actor SelectedOutput: MediaMixerOutput {
            private nonisolated let trackSelection = MixerTrackSelection()
            nonisolated let video = AsyncStream<CMTime>.makeStream()
            nonisolated let audio = AsyncStream<AVAudioFramePosition>.makeStream()

            nonisolated var videoTrackId: UInt8? { trackSelection.videoTrackId }
            nonisolated var audioTrackId: UInt8? { trackSelection.audioTrackId }

            func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {
                trackSelection.selectTrack(id, mediaType: mediaType)
            }

            nonisolated func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
                video.continuation.yield(sampleBuffer.presentationTimeStamp)
            }

            nonisolated func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
                audio.continuation.yield(when.sampleTime)
            }
        }

        let mixer = MediaMixer(captureSessionMode: .manual)
        let selected = SelectedOutput()
        // The last output is the delivery barrier, including when the first is disabled.
        let observer = Output()
        await mixer.addOutput(selected)
        await mixer.addOutput(observer)
        await mixer.startRunning()
        var video = observer.video.stream.makeAsyncIterator()
        var audio = observer.audio.stream.makeAsyncIterator()
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        let tracks: [UInt8?] = [.max, nil, 1, 0, .max]
        for (index, track) in tracks.enumerated() {
            await selected.selectTrack(track, mediaType: .video)
            await selected.selectTrack(track, mediaType: .audio)
            mixer.append(try makeImage(Int64(index)))
            mixer.append(pcm, when: AVAudioTime(sampleTime: Int64(index * 1024), atRate: 48_000))
            _ = try #require(await video.next())
            _ = try #require(await audio.next())
        }
        await mixer.stopRunning()
        selected.video.continuation.finish()
        selected.audio.continuation.finish()
        var times: [CMTime] = []
        var positions: [AVAudioFramePosition] = []
        for await time in selected.video.stream { times.append(time) }
        for await position in selected.audio.stream { positions.append(position) }
        #expect(times == [0, 3, 4].map { CMTime(value: $0, timescale: 60) })
        #expect(positions == [0, 4096])
    }

    @Test func mutedVideoRetimesTheLastImageWithoutChangingTheSelectedTrack() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let mixed = Output()
        let raw = Output(videoTrackId: 1)
        await mixer.addOutput(mixed)
        await mixer.addOutput(raw)
        await mixer.setVideoMixerSettings(.init(mainTrack: 1))
        await mixer.startRunning()
        let first = try makeImage(1)
        let second = try makeImage(2)
        mixer.append(first, track: 1)
        await mixer.setVideoMixerSettings(.init(isMuted: true, mainTrack: 1))
        mixer.append(second, track: 1)
        var program = mixed.video.stream.makeAsyncIterator()
        var track = raw.video.stream.makeAsyncIterator()
        _ = try #require(await program.next())
        _ = try #require(await track.next())
        let frozen = try #require(await program.next())
        let current = try #require(await track.next())
        await mixer.stopRunning()
        #expect(frozen.presentationTimeStamp == second.presentationTimeStamp)
        #expect(frozen.imageBuffer === first.imageBuffer)
        #expect(current === second)
        #expect(first.presentationTimeStamp != second.presentationTimeStamp)
    }

    @Test func mutedVideoDoesNotRevealANewSourceAfterTrackChangeResetOrRestart() async throws {
        let mixer = VideoMixer()
        let frame = try makeImage(1)
        let output = AsyncStream<VideoMixer.Frame>.makeStream()
        var frames = output.stream.makeAsyncIterator()
        mixer.start { $0.start { output.continuation.yield($0) } }
        for step in 0...2 {
            mixer.setSettings(.init())
            mixer.append(0, buffer: frame)
            #expect(await frames.next()?.output != nil)
            let track: UInt8 = step == 0 ? 1 : 0
            mixer.setSettings(.init(isMuted: true, mainTrack: track))
            if step == 1 {
                mixer.reset(track)
            } else if step == 2 {
                mixer.finish()
                mixer.start { $0.start { output.continuation.yield($0) } }
            }
            mixer.append(track, buffer: frame)
            let muted = try #require(await frames.next())
            #expect(muted.output == nil)
            #expect(muted.input === frame)
        }
        mixer.finish()
    }

    @Test(arguments: [false, true])
    func mixedPCMIsRetainedAndOnlyDeliveredToMixedOutputs(multiTrack: Bool) async throws {
        let mixer = MediaMixer(captureSessionMode: .manual, multiTrackAudioMixingEnabled: multiTrack)
        let raw = Output(audioTrackId: 0)
        let disabled = Output(audioTrackId: nil)
        let mixed = Output()
        await mixer.addOutput(raw)
        await mixer.addOutput(disabled)
        await mixer.addOutput(mixed)
        await mixer.startRunning()
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        mixer.append(pcm, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        await mixer.setAudioMixerSettings(.init(isMuted: true))
        mixer.append(pcm, when: AVAudioTime(sampleTime: 1024, atRate: 48_000))
        #expect(!isSilent(pcm))
        pcm.muted(true)
        var frames = mixed.audio.stream.makeAsyncIterator()
        let first = try #require(await frames.next())
        let second = try #require(await frames.next())
        await mixer.stopRunning()
        #expect(first.when.sampleTime == 0)
        #expect(second.when.sampleTime == 1024)
        #expect(!isSilent(first.buffer))
        #expect(isSilent(second.buffer))
        for output in [raw, disabled] {
            output.audio.continuation.finish()
            var input = output.audio.stream.makeAsyncIterator()
            #expect(await input.next() == nil)
        }
    }

    @Test func nativeAndCoreMediaPCMShareHostTimelineAndKeepDeviceSampleCounter() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = Output()
        let pcm = try #require(AVAudioPCMBufferFactory.makeSinWave(48_000))
        let start = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1), sampleTime: 0, atRate: 48_000)
        let next = AVAudioTime(sampleTime: 48_000 + 1024, atRate: 48_000)
        let sample = try #require(pcm.makeSampleBuffer(next))
        await mixer.addOutput(output)
        await mixer.startRunning()
        mixer.append(pcm, when: start)
        mixer.append(sample)
        var frames = output.audio.stream.makeAsyncIterator()
        let first = try #require(await frames.next())
        let second = try #require(await frames.next())
        await mixer.stopRunning()
        #expect(first.when.sampleTime == 0)
        #expect(second.when.sampleTime == 1024)
        #expect(abs(second.when.makeTime().seconds - next.makeTime().seconds) < 0.000_001)
        #expect(!isSilent(second.buffer))
    }

    @Test func audioRestartPreservesConfigurationAndDiscardsPartialPCMAndClock() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = Output()
        await mixer.addOutput(output)
        await mixer.setAudioMixerSettings(.init(mainTrack: 1))
        let partial = try #require(CMAudioSampleBufferFactory.makeSinWave(48_000, numSamples: 512))
        await mixer.startRunning()
        mixer.append(partial, track: 1)
        await mixer.stopRunning()
        mixer.append(partial, track: 1)
        #expect(await mixer.audioInputFormats.isEmpty)
        await mixer.startRunning()
        let next = CMTime(value: 48_000, timescale: 48_000)
        let silence = try #require(CMAudioSampleBufferFactory.makeSilence(48_000, presentaionTimeStamp: next))
        mixer.append(silence, track: 1)
        var frames = output.audio.stream.makeAsyncIterator()
        let first = try #require(await frames.next())
        await mixer.stopRunning()
        #expect(first.when.makeTime() == next)
        #expect(isSilent(first.buffer))
        #expect(await mixer.audioMixerSettings.mainTrack == 1)
    }

    private func isSilent(_ pcm: AVAudioPCMBuffer) -> Bool {
        UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList).allSatisfy { plane in
            UnsafeRawBufferPointer(start: plane.mData, count: Int(plane.mDataByteSize)).allSatisfy { $0 == 0 }
        }
    }

    private func makeImage(_ index: Int64) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &pixels) == kCVReturnSuccess)
        let image = try #require(pixels)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                        presentationTimeStamp: CMTime(value: index, timescale: 60),
                                        decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: image, formatDescription: CMVideoFormatDescription(imageBuffer: image), sampleTiming: timing)
    }

    private final class Output: MediaMixerOutput {
        let videoTrackId: UInt8?
        let audioTrackId: UInt8?
        let video = AsyncStream<CMSampleBuffer>.makeStream()
        let audio = AsyncStream<AudioMixerInput.Frame>.makeStream()

        init(videoTrackId: UInt8? = .max, audioTrackId: UInt8? = .max) {
            self.videoTrackId = videoTrackId
            self.audioTrackId = audioTrackId
        }

        func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
            video.continuation.yield(sampleBuffer)
        }

        func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
            audio.continuation.yield((buffer, when))
        }

        func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {}
    }
}
