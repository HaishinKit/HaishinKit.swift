import CoreMedia
import Foundation

/// The output timeline advances in whole frame durations. Only the wake-up
/// time follows the camera, so a missing input cannot pause the composition.
struct FrameClock {
    let duration: CMTime
    private(set) var nextPresentationTimeStamp: CMTime
    private var delay: TimeInterval
    private var targetDelay: TimeInterval?
    private var previousCapture: TimeInterval?
    private var capturePeriod: TimeInterval?
    private var lastCameraInput: TimeInterval?
    private var cameraIntervals = 0

    var deadline: TimeInterval {
        nextPresentationTimeStamp.seconds + delay
    }

    static func frameDuration(_ frameRate: Double) -> CMTime? {
        // Keep common fractional rates exact, without rounding 1/30 s to nanoseconds.
        let ntsc = (frameRate * 1001).rounded()
        let scale: Double = frameRate != frameRate.rounded() && frameRate == ntsc / 1001 ? 1_001_000 : 1_000_000
        // Rounding the rate up would make every interval shorter than 1 / frameRate.
        // Compare rates after scaling back so exact decimal rates keep their ticks.
        let nearest = (frameRate * scale).rounded()
        let ticks = nearest / scale > frameRate ? nearest - 1 : nearest
        guard ticks >= 1, ticks <= Double(Int32.max) else { return nil }
        return CMTime(value: Int64(scale), timescale: CMTimeScale(ticks))
    }

    init(duration: CMTime, now: TimeInterval, previous: FrameClock? = nil) {
        self.duration = duration
        delay = previous?.delay ?? 0
        let start = previous.map { ($0.nextPresentationTimeStamp - $0.duration).seconds } ?? now
        nextPresentationTimeStamp = CMTime(seconds: start, preferredTimescale: duration.timescale) + duration
    }

    /// Sample the main input in host time. Never use a file's relative timeline
    /// or an old queued sample to schedule a live composition.
    mutating func observe(capture: TimeInterval, arrival: TimeInterval, isCamera: Bool = false) {
        let latency = arrival - capture
        guard (0...0.5).contains(latency) else {
            lastCameraInput = nil
            cameraIntervals = 0
            return
        }
        let previous = previousCapture
        previousCapture = capture
        let cameraInterval = isCamera && lastCameraInput != nil
        lastCameraInput = isCamera ? arrival : nil
        let period = duration.seconds
        guard let previous, capture > previous, capture - previous < 0.5 else {
            resetEstimates()
            return
        }
        // Estimate the cadence over several frames. Alternating 31 / 35.7 ms
        // intervals still describe a 30 fps camera.
        let samplePeriod = capture - previous
        let interval = capturePeriod.map { $0 + (samplePeriod - $0) / 8 } ?? samplePeriod
        capturePeriod = interval
        cameraIntervals = cameraInterval ? min(8, cameraIntervals + 1) : 0

        // At matching rates draw just after the camera callback. Align to the
        // nearest output slot, keeping the previous choice near a slot boundary.
        // At different rates do not follow the beat between the two clocks.
        var target = latency + interval / 2
        if abs(interval - period) <= period * 0.01 {
            let margin = min(0.003, period / 4)
            let offset = arrival + margin - nextPresentationTimeStamp.seconds
            let center = latency + margin
            let reference = targetDelay ?? center
            target = reference + (offset - reference).remainder(dividingBy: period)
            if abs(target - center) > period * 0.6 {
                target = center + (offset - center).remainder(dividingBy: period)
            }
        }
        let sample = max(0, target)
        targetDelay = targetDelay.map { $0 + (sample - $0) / 8 } ?? sample
    }

    mutating func resetInput() {
        previousCapture = nil
        lastCameraInput = nil
        resetEstimates()
    }

    private mutating func resetEstimates() {
        capturePeriod = nil
        targetDelay = nil
        cameraIntervals = 0
    }

    /// Only a recent, rate-matched camera can justify delaying a repeated image.
    /// Call after reserving the output timestamp so the wait cannot retime it.
    func cameraWait(at now: TimeInterval) -> TimeInterval? {
        let period = duration.seconds
        guard cameraIntervals >= 8, let capturePeriod, let lastCameraInput,
              abs(capturePeriod - period) <= period * 0.01,
              now - lastCameraInput < 1.5 * period else { return nil }
        let limit = min(0.005, period / 4)
        return deadline - now > limit ? limit : nil
    }

    /// Advance directly to the most recent due slot after a slow render.
    mutating func advance(at now: TimeInterval) -> CMTime {
        let period = duration.seconds
        let skipped = Int64(max(0, ((now - deadline + now.ulp) / period).rounded(.down)))
        let time = nextPresentationTimeStamp + CMTime(value: skipped * duration.value, timescale: duration.timescale)
        nextPresentationTimeStamp = time + duration
        if let targetDelay {
            // Spread phase changes across ticks without retiming an output frame.
            let limit = min(0.001, period / 8)
            delay += min(limit, max(-limit, targetDelay - delay))
        }
        return time
    }

    @ScreenActor
    static func sleep(until deadline: TimeInterval) async throws {
        let remaining = deadline - CMClock.hostTimeClock.time.seconds
        guard remaining > 0 else {
            // Even a consistently overloaded renderer must let input reach ScreenActor.
            await Task.yield()
            return
        }
        let nanoseconds = Int64((remaining * 1_000_000_000).rounded(.up))
        if #available(iOS 16, macOS 13, tvOS 16, *) {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .nanoseconds(nanoseconds)), tolerance: .zero)
        } else {
            try await Task.sleep(nanoseconds: UInt64(nanoseconds))
        }
    }
}

extension FrameClock {
    /// PiP may keep a camera running in the background. Park the render task
    /// when capture stops, without polling or starting a task for each input.
    @ScreenActor
    final class CameraGate {
        var requiresCamera = false {
            didSet {
                if !requiresCamera { wake() }
            }
        }
        private var lastArrival: TimeInterval?
        private var validUntil = -TimeInterval.infinity
        private var waiter: AsyncStream<Void>.Continuation?
        private var mainInputWaiter: AsyncStream<Void>.Continuation?

        func observe(arrival: TimeInterval, duration: CMTime) {
            // Allow for jitter at normal rates, and at least two capture periods
            // for slower cameras. Bound the grace period after disconnection.
            let seconds = duration.seconds
            let period = seconds.isFinite && seconds > 0 ? seconds : arrival - (lastArrival ?? arrival)
            let timeout = min(2, max(0.1, 2 * period))
            // A faster secondary camera must not shorten a slower camera's window.
            validUntil = max(validUntil, arrival + timeout)
            lastArrival = arrival
            if requiresCamera { wake() }
        }

        func reset() {
            lastArrival = nil
            validUntil = -.infinity
            resumeMainInput()
            wake()
        }

        /// The render loop is the sole consumer. A timeout can only finish
        /// its own signal, even when a new wait starts before the timer fires.
        func waitForMainInput(for limit: TimeInterval) async {
            let deadline = DispatchTime.now() + limit
            let (stream, signal) = AsyncStream<Void>.makeStream()
            mainInputWaiter = signal
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInitiated))
            timer.setEventHandler { signal.finish() }
            timer.schedule(deadline: deadline, leeway: .nanoseconds(0))
            timer.activate()
            defer {
                timer.cancel()
                mainInputWaiter = nil
            }
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        func resumeMainInput() {
            mainInputWaiter?.finish()
        }

        func shouldWait(at now: TimeInterval) -> Bool {
            requiresCamera && now > validUntil
        }

        func waitForCamera() async {
            while !Task.isCancelled, shouldWait(at: CMClock.hostTimeClock.time.seconds) {
                let signal = AsyncStream<Void>.makeStream()
                waiter = signal.continuation
                var iterator = signal.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
        }

        private func wake() {
            waiter?.finish()
            waiter = nil
        }
    }
}
