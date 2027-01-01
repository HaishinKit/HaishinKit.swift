import AVFoundation
import HaishinKit
import Testing

@Suite(.timeLimit(.minutes(1)))
struct FrameClockMixerTests {
    @ScreenActor
    @Test func offscreenRunsWithoutInputAcrossRateChangeAndRestart() async throws {
        func changeRate(_ mixer: isolated MediaMixer, from previous: Output, to next: Output) throws {
            // Swap observers in the same actor turn so queued 30 fps samples
            // cannot be mistaken for deliveries after setFrameRate returns.
            mixer.removeOutput(previous)
            try mixer.setFrameRate(50)
            mixer.addOutput(next)
        }

        let mixer = MediaMixer(captureSessionMode: .manual)
        mixer.screen.size = .init(width: 32, height: 32)
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        let initial = Output()
        await mixer.addOutput(initial)
        await mixer.startRunning()
        do {
            let before = try await initial.checkCadence(30)
            let changed = Output()
            try await changeRate(mixer, from: initial, to: changed)
            let after = try await changed.checkCadence(50)
            #expect(after.first > before.last)

            await mixer.stopRunning()
            await mixer.removeOutput(changed)
            let restarted = Output()
            await mixer.addOutput(restarted)
            await mixer.startRunning()
            _ = try await restarted.checkCadence(50)
        } catch {
            await mixer.stopRunning()
            throw error
        }
        await mixer.stopRunning()
    }

    private final class Output: MediaMixerOutput {
        let videoTrackId: UInt8? = .max
        let audioTrackId: UInt8? = nil
        private let timings = AsyncStream<(pts: CMTime, duration: CMTime)>.makeStream()

        func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
            timings.continuation.yield((sampleBuffer.presentationTimeStamp, sampleBuffer.duration))
        }

        func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}

        func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {}

        func checkCadence(_ rate: CMTimeScale) async throws -> (first: CMTime, last: CMTime) {
            var frames = timings.stream.makeAsyncIterator()
            let period = CMTime(value: 1, timescale: rate)
            let first = try #require(await frames.next())
            #expect(first.duration == period)
            var last = first.pts
            for _ in 0..<2 {
                let next = try #require(await frames.next())
                #expect(next.duration == period)
                // Under load the clock may skip whole periods.
                let elapsed = next.pts - last
                #expect(elapsed >= period)
                #expect(elapsed == elapsed.convertScale(rate, method: .roundTowardZero))
                last = next.pts
            }
            return (first.pts, last)
        }
    }
}
