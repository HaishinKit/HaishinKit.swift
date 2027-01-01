import CoreMedia
import Testing

@testable import HaishinKit

@Suite struct FrameClockTests {
    @ScreenActor
    @Test func onlyRecentCameraInputKeepsBackgroundCompositionActive() {
        let gate = FrameClock.CameraGate()
        #expect(!gate.shouldWait(at: 10))
        gate.requiresCamera = true
        #expect(gate.shouldWait(at: 10))
        gate.observe(arrival: 10, duration: CMTime(value: 1, timescale: 30))
        #expect(!gate.shouldWait(at: 10.050))
        #expect(gate.shouldWait(at: 10.101))
        gate.observe(arrival: 11, duration: CMTime(value: 1, timescale: 30))
        #expect(!gate.shouldWait(at: 11))
        gate.reset()
        #expect(gate.shouldWait(at: 11))
        gate.requiresCamera = false
        #expect(!gate.shouldWait(at: 11))
    }

    @ScreenActor
    @Test func slowCameraKeepsEveryBackgroundRenderSlotUntilCaptureStops() {
        let gate = FrameClock.CameraGate()
        gate.requiresCamera = true
        for slot in 0..<30 {
            let now = 10 + Double(slot) / 30
            if slot.isMultiple(of: 6) {
                gate.observe(arrival: now, duration: CMTime(value: 1, timescale: 5))
            }
            #expect(!gate.shouldWait(at: now))
        }
        gate.observe(arrival: 10.81, duration: CMTime(value: 1, timescale: 60))
        #expect(!gate.shouldWait(at: 10.99))
        #expect(gate.shouldWait(at: 11.21))
        gate.reset()
        gate.observe(arrival: 12, duration: .invalid)
        gate.observe(arrival: 12.2, duration: .invalid)
        #expect(!gate.shouldWait(at: 12.39))
        #expect(gate.shouldWait(at: 12.61))
        gate.observe(arrival: 13, duration: CMTime(value: 60, timescale: 1))
        #expect(gate.shouldWait(at: 15.01))
    }

    @ScreenActor
    @Test(.timeLimit(.minutes(1)))
    func backgroundWaitEndsOnForegroundOrCancellation() async {
        let gate = FrameClock.CameraGate()
        gate.requiresCamera = true
        let foreground = Task { @ScreenActor in await gate.waitForCamera() }
        await Task.yield()
        gate.requiresCamera = false
        await foreground.value
        gate.requiresCamera = true
        let cancelled = Task { @ScreenActor in await gate.waitForCamera() }
        await Task.yield()
        cancelled.cancel()
        await cancelled.value
    }

    @Test(arguments: [24.0, 30, 50, 60, 29.97, 30_000.0 / 1_001, 60_000.0 / 1_001])
    func exactCadenceSurvivesLongRunsAndEncoderRateControl(fps: Double) throws {
        let interval = try #require(FrameClock.frameDuration(fps))
        var clock = FrameClock(duration: interval, now: 345_678)
        var encoder = FpsController()
        let first = clock.nextPresentationTimeStamp
        for index in 0..<120 {
            let pts = clock.advance(at: clock.deadline + 0.0005)
            #expect(pts == first + CMTimeMultiply(interval, multiplier: Int32(index)))
            #expect(encoder.shouldEncode(pts, minimumInterval: 1 / fps))
            encoder.didSubmit(pts)
        }
        let day = 86_400.0
        let count = Int32((day * fps).rounded(.down))
        let late = clock.advance(at: first.seconds + (Double(count) + 0.1) / fps)
        #expect(late == first + CMTimeMultiply(interval, multiplier: count))
        #expect(clock.nextPresentationTimeStamp == late + interval)
        #expect(abs((late - first).seconds - Double(count) / fps) < 0.000001)
    }

    @Test(arguments: [Double(Float(59.94)), 29.97002997])
    func fractionalRatesNeverRunAheadOfTheEncoder(fps: Double) throws {
        let interval = try #require(FrameClock.frameDuration(fps))
        let rate = Double(interval.timescale) / Double(interval.value)
        #expect(rate <= fps)
        #expect(fps - rate < 0.000001)
        var clock = FrameClock(duration: interval, now: 345_678)
        var encoder = FpsController()
        for _ in 0..<120 {
            let pts = clock.advance(at: clock.deadline)
            try #require(encoder.shouldEncode(pts, minimumInterval: 1 / fps))
            encoder.didSubmit(pts)
        }
    }

    @Test(arguments: [false, true])
    func cameraJitterMovesOnlyTheRenderDeadline(jitterInPTS: Bool) throws {
        let duration = try #require(FrameClock.frameDuration(30))
        let period = duration.seconds
        for phase in [0.0, 0.001, period / 2, period - 0.001] {
            var clock = FrameClock(duration: duration, now: 10)
            let first = clock.nextPresentationTimeStamp
            var previous = clock.deadline
            var input = 0
            var repeats = 0
            for index in 0..<300 {
                let tick = clock.deadline
                let lastInput = input
                // Only frames already at the renderer can be selected. Alternate
                // 31 and 35.67 ms arrivals around the output slot boundary.
                while true {
                    let pts = 10 + Double(input) * period + phase
                    let jitter = input.isMultiple(of: 2) ? -0.001166667 : 0.001166667
                    let arrival = pts + period + jitter
                    guard arrival <= tick else { break }
                    clock.observe(capture: jitterInPTS ? pts + jitter : pts, arrival: arrival)
                    input += 1
                }
                let pts = clock.advance(at: tick)
                try #require(pts == first + CMTimeMultiply(duration, multiplier: Int32(index)))
                if index > 0 {
                    try #require(abs((tick - previous) - period) < 0.001001)
                }
                if index >= 90, input == lastInput { repeats += 1 }
                previous = tick
            }
            #expect(repeats == 0)
        }
    }

    @Test func missingOrUnrelatedInputDoesNotDriveTheClock() throws {
        let duration = try #require(FrameClock.frameDuration(50))
        var clock = FrameClock(duration: duration, now: 20)
        let start = clock.nextPresentationTimeStamp
        for index in 0..<200 {
            let deadline = clock.deadline
            clock.observe(capture: .nan, arrival: deadline)
            clock.observe(capture: 0, arrival: deadline)
            clock.observe(capture: deadline + 1, arrival: deadline)
            let pts = clock.advance(at: deadline)
            #expect(pts == start + CMTimeMultiply(duration, multiplier: Int32(index)))
            #expect(deadline == pts.seconds)
        }
    }

    @Test func switchingTracksForgetsThePreviousInputPhase() throws {
        let duration = try #require(FrameClock.frameDuration(30))
        var clock = FrameClock(duration: duration, now: 10)
        clock.observe(capture: 10, arrival: 10.03)
        clock.observe(capture: 10 + duration.seconds, arrival: 10.065)
        _ = clock.advance(at: clock.deadline)
        let offset = clock.deadline - clock.nextPresentationTimeStamp.seconds
        #expect(offset > 0)
        clock.resetInput()
        clock.observe(capture: 10 + 2 * duration.seconds, arrival: 10.096)
        _ = clock.advance(at: clock.deadline)
        #expect(abs(clock.deadline - clock.nextPresentationTimeStamp.seconds - offset) < 0.000001)
    }

    @Test func skipsOverdueSlotsWithoutMovingTheFollowingDeadline() throws {
        let duration = try #require(FrameClock.frameDuration(50))
        var clock = FrameClock(duration: duration, now: 30)
        let first = clock.advance(at: clock.deadline)
        let now = clock.deadline + 0.071
        let late = clock.advance(at: now)
        #expect(late == first + CMTime(value: 4, timescale: 50))
        #expect(clock.deadline > now)
        #expect(clock.advance(at: clock.deadline) == late + duration)
    }

    @Test func rateChangeStartsAtTheLastSlotAndUsesTheNewPeriod() throws {
        let original = try #require(FrameClock.frameDuration(30))
        let updated = try #require(FrameClock.frameDuration(50))
        var clock = FrameClock(duration: original, now: 123)
        let last = clock.advance(at: clock.deadline)
        clock = FrameClock(duration: updated, now: last.seconds + 0.007, previous: clock)
        let next = clock.advance(at: clock.deadline)
        #expect(abs((next - last).seconds - 0.020) < 0.000001)
        #expect(clock.advance(at: clock.deadline) == next + updated)
    }

    @Test func invalidRatesDoNotReplaceTheActiveRate() async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        await mixer.setVideoMixerSettings(.init(mode: .offscreen))
        for rate in [0, -1.0, .nan, -.infinity, .infinity, .greatestFiniteMagnitude, .leastNormalMagnitude] {
            await #expect(throws: MediaMixer.Error.self) {
                try await mixer.setFrameRate(rate)
            }
        }
        #expect(await mixer.frameRate == 30)
    }
}
