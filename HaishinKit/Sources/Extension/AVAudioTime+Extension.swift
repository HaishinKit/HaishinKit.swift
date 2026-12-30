import AVFoundation
import CoreMedia

extension AVAudioTime {
    /// Use the source clock when available. Sample-only time stays on its own timeline.
    package func makeTime() -> CMTime {
        if isHostTimeValid {
            return CMTime(seconds: AVAudioTime.seconds(forHostTime: hostTime), preferredTimescale: 1_000_000_000)
        }
        guard isSampleTimeValid, sampleRate.isFinite, sampleRate > 0 else { return .invalid }
        if let rate = CMTimeScale(exactly: sampleRate) {
            return CMTime(value: sampleTime, timescale: rate)
        }
        return CMTime(seconds: Double(sampleTime) / sampleRate, preferredTimescale: 1_000_000_000)
    }
}
