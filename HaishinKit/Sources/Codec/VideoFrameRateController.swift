import CoreMedia

/// Tracks the last image submitted to an encoder on its serial executor.
struct VideoFrameRateController {
    private var lastPresentationTime: CMTime?

    func shouldEncode(_ time: CMTime, minimumInterval: Double) -> Bool {
        guard time.isNumeric else { return false }
        guard let lastPresentationTime else { return true }
        guard time > lastPresentationTime else { return false }
        guard minimumInterval > 0 else { return true }
        // Subtract before converting to seconds so an exact frame interval
        // does not round down when the two timestamps have a large origin.
        return (time - lastPresentationTime).seconds >= minimumInterval
    }

    /// Only advance after a successful submission to the same encoder.
    mutating func didSubmit(_ time: CMTime) {
        if time.isNumeric { lastPresentationTime = time }
    }
}
