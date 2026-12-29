import AVFoundation
import Foundation

/// A helper class for interoperating between AVAudioTime and CMTime.
/// Preserves the source clock as the output advances in converted frames.
final class AudioTime {
    var at: AVAudioTime {
        let now = AVAudioTime(sampleTime: sampleTime, atRate: sampleRate)
        guard let anchorTime, anchorTime.isHostTimeValid else {
            return now
        }
        return now.extrapolateTime(fromAnchor: anchorTime) ?? now
    }

    var hasAnchor: Bool {
        return anchorTime != nil
    }

    private var sampleRate: Double = 0.0
    private var anchorTime: AVAudioTime?
    private var sampleTime: AVAudioFramePosition = 0

    func advanced(_ count: AVAudioFramePosition) {
        sampleTime += count
    }

    func anchor(_ time: CMTime, sampleRate: Double) {
        guard anchorTime == nil, time.isNumeric, sampleRate > 0,
              let position = AVAudioFramePosition(exactly: (time.seconds * sampleRate).rounded()) else { return }
        if time.seconds >= 0 {
            anchor(.init(hostTime: AVAudioTime.hostTime(forSeconds: time.seconds), sampleTime: position, atRate: sampleRate))
        } else {
            anchor(.init(sampleTime: position, atRate: sampleRate))
        }
    }

    func anchor(_ time: AVAudioTime, sampleRate: Double) {
        guard anchorTime == nil else { return }
        if time.isSampleTimeValid, time.sampleRate == sampleRate {
            anchor(time)
            return
        }
        let seconds = time.isSampleTimeValid ? Double(time.sampleTime) / time.sampleRate : 0
        guard let position = AVAudioFramePosition(exactly: (seconds * sampleRate).rounded()) else { return }
        if time.isHostTimeValid {
            anchor(.init(hostTime: time.hostTime, sampleTime: position, atRate: sampleRate))
        } else {
            anchor(.init(sampleTime: position, atRate: sampleRate))
        }
    }

    func anchor(_ time: AVAudioTime) {
        guard anchorTime == nil else {
            return
        }
        sampleRate = time.sampleRate
        sampleTime = time.sampleTime
        anchorTime = time
    }

    func reset() {
        sampleRate = 0.0
        sampleTime = 0
        anchorTime = nil
    }
}
