import CoreMedia

/// Tracks the last image submitted to an encoder on its serial executor.
struct FpsController {
    private var lastPresentationTime: CMTime?

    func shouldEncode(_ time: CMTime, minimumInterval: Double) -> Bool {
        guard time.isNumeric, time.timescale > 0 else { return false }
        guard let lastPresentationTime else { return true }
        guard time > lastPresentationTime else { return false }
        // A new epoch starts a new timeline. Durations only apply within an epoch.
        guard minimumInterval > 0, time.epoch == lastPresentationTime.epoch else { return true }
        // Dividing by a decimal rate can round one ULP above the same
        // rational duration (for example, 1 / 29.97 versus 100 / 2997).
        let threshold = minimumInterval.nextDown
        let elapsed = time - lastPresentationTime
        if elapsed.hasBeenRounded, time.timescale != lastPresentationTime.timescale {
            return Self.seconds(from: lastPresentationTime, to: time) >= threshold
        }
        return elapsed.seconds >= threshold
    }

    /// Only advance after a successful submission to the same encoder.
    mutating func didSubmit(_ time: CMTime) {
        if time.isNumeric, time.timescale > 0 { lastPresentationTime = time }
    }

    // CMTime can round the difference when the common timescale exceeds Int32.max.
    // Subtract the cross products before converting to Double to preserve small
    // intervals at large time origins. A 64-bit timestamp times a 32-bit scale fits in 96 bits.
    private static func seconds(from start: CMTime, to end: CMTime) -> Double {
        let endTicks = end.value.multipliedFullWidth(by: Int64(start.timescale))
        let startTicks = start.value.multipliedFullWidth(by: Int64(end.timescale))
        let (low, borrow) = endTicks.low.subtractingReportingOverflow(startTicks.low)
        let high = endTicks.high - startTicks.high - (borrow ? 1 : 0)
        let scale = UInt64(start.timescale) * UInt64(end.timescale)
        guard high == 0 else {
            return (Double(high) * 0x1p64 + Double(low)) / Double(scale)
        }

        // Reduce the fraction first. Both products can exceed Double's 53-bit precision.
        var (divisor, remainder) = (scale, low)
        while remainder != 0 {
            (divisor, remainder) = (remainder, divisor % remainder)
        }
        return Double(low / divisor) / Double(scale / divisor)
    }
}
