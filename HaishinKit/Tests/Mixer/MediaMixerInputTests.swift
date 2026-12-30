import AVFoundation
import Testing

@testable import HaishinKit

@Suite(.timeLimit(.minutes(1)))
struct MediaMixerInputTests {
    @Test func manualVideoKeepsInputOrderAndStorageAcrossRestarts() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = Output()
        await mixer.addOutput(output)
        var frames = output.video.stream.makeAsyncIterator()
        for run in 0..<2 {
            await mixer.append(try makeImage(0))
            await mixer.startRunning()
            await mixer.startRunning()
            let samples = try (1...64).map { try makeImage(Int64(run * 64 + $0)) }
            for sample in samples {
                await mixer.append(sample)
            }
            for sample in samples {
                let received = try #require(await frames.next())
                #expect(received === sample)
            }
            await mixer.stopRunning()
        }
    }

    @Test(arguments: [false, true])
    func suspendedMixedFrameCannotCrossModeChangeOrRestart(restart: Bool) async throws {
        actor DelayedOutput: MediaMixerOutput {
            let audioTrackId: UInt8? = nil
            let entered = AsyncStream<Void>.makeStream()
            let received = AsyncStream<CMTime>.makeStream()
            private var pending: CheckedContinuation<Void, Never>?
            private var first = true
            var videoTrackId: UInt8? {
                get async {
                    if first {
                        first = false
                        // Simulate an output whose track selection ignores cancellation.
                        await withCheckedContinuation { continuation in
                            pending = continuation
                            entered.continuation.yield(())
                        }
                    }
                    return .max
                }
            }

            func resume() { pending?.resume() }

            nonisolated func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
                received.continuation.yield(sampleBuffer.presentationTimeStamp)
            }

            nonisolated func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}
            func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {}
        }

        let mixer = MediaMixer(captureSessionMode: .manual)
        let output = DelayedOutput()
        let next = try makeImage(1)
        await mixer.addOutput(output)
        await mixer.startRunning()
        var entered = output.entered.stream.makeAsyncIterator()
        await mixer.append(try makeImage(0))
        _ = await entered.next()
        if restart {
            await mixer.stopRunning()
            await mixer.startRunning()
        } else {
            await mixer.setVideoMixerSettings(.init(mode: .offscreen))
            await mixer.setVideoMixerSettings(.init(mode: .passthrough))
        }
        await output.resume()
        await mixer.append(next)
        for await time in output.received.stream where time == .zero || time == next.presentationTimeStamp {
            #expect(time == next.presentationTimeStamp)
            if time == next.presentationTimeStamp { break }
        }
        await mixer.stopRunning()
    }

    @Test func mixerReadsLiveTracksWithoutCallingAsyncGetters() async throws {
        final class SelectedOutput: MediaMixerOutput, MixerTrackSelectionProviding {
            let trackSelection = MixerTrackSelection()
            let video = AsyncStream<CMTime>.makeStream()
            let audio = AsyncStream<AVAudioFramePosition>.makeStream()

            var videoTrackId: UInt8? {
                get async {
                    Issue.record("Mixer queried the video track asynchronously")
                    return trackSelection.videoTrackId
                }
            }

            var audioTrackId: UInt8? {
                get async {
                    Issue.record("Mixer queried the audio track asynchronously")
                    return trackSelection.audioTrackId
                }
            }

            func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {
                trackSelection.selectTrack(id, mediaType: mediaType)
            }

            func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
                video.continuation.yield(sampleBuffer.presentationTimeStamp)
            }

            func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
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
            selected.selectTrack(track, mediaType: .video)
            selected.selectTrack(track, mediaType: .audio)
            await mixer.append(try makeImage(Int64(index)))
            await mixer.append(pcm, when: AVAudioTime(sampleTime: Int64(index * 1024), atRate: 48_000))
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
        await mixer.append(first, track: 1)
        await mixer.setVideoMixerSettings(.init(isMuted: true, mainTrack: 1))
        await mixer.append(second, track: 1)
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
        mixer.start { output.continuation.yield($0) }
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
                mixer.start { output.continuation.yield($0) }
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
        await mixer.append(pcm, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        await mixer.setAudioMixerSettings(.init(isMuted: true))
        await mixer.append(pcm, when: AVAudioTime(sampleTime: 1024, atRate: 48_000))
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
        await mixer.append(pcm, when: start)
        await mixer.append(sample)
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
        await mixer.append(partial, track: 1)
        await mixer.stopRunning()
        await mixer.append(partial, track: 1)
        #expect(await mixer.audioInputFormats.isEmpty)
        await mixer.startRunning()
        let next = CMTime(value: 48_000, timescale: 48_000)
        let silence = try #require(CMAudioSampleBufferFactory.makeSilence(48_000, presentaionTimeStamp: next))
        await mixer.append(silence, track: 1)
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
