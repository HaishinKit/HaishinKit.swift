import AVFAudio
import CoreMedia
import Foundation
import HaishinKit

struct RTPTimestamp {
    private let rate: Double
    private var video: (origin: CMTime, offset: UInt32, maxElapsed: UInt64)?
    private var previousAudio: (host: Bool, ticks: Int64, timestamp: UInt32, duration: UInt32)?

    init(_ rate: Double) {
        self.rate = rate
    }

    func convert(_ timestamp: UInt32) -> AVAudioTime {
        return AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: Double(timestamp) / rate))
    }

    func convert(_ timestamp: UInt32) -> CMTime {
        return CMTime(value: CMTimeValue(timestamp), timescale: CMTimeScale(rate))
    }

    mutating func convert(_ when: AVAudioTime, duration: UInt32) -> UInt32? {
        let time = when.makeTime().convertScale(CMTimeScale(rate), method: .default)
        guard time.isNumeric else { return nil }
        var timestamp: UInt32 = 0
        if let previousAudio {
            // A retained track can outlive the encoder's clock. Resume at the end
            // of the previous packet if the source restarts or changes clocks.
            let continuous = previousAudio.host == when.isHostTimeValid && time.value > previousAudio.ticks
            let delta = continuous ? UInt32(truncatingIfNeeded: time.value &- previousAudio.ticks) : previousAudio.duration
            timestamp = previousAudio.timestamp &+ delta
        }
        previousAudio = (when.isHostTimeValid, time.value, timestamp, duration)
        return timestamp
    }

    mutating func convert(_ time: CMTime, rounding: CMTimeRoundingMethod = .roundTowardZero) -> UInt32? {
        guard time.isNumeric else { return nil }
        // Preserve reordered PTS within a run. Only a time before its origin
        // starts a new timeline, one tick past the latest presentation.
        guard var video, time >= video.origin else {
            let offset = self.video.map { $0.offset &+ UInt32(truncatingIfNeeded: $0.maxElapsed) &+ 1 } ?? 0
            self.video = (time, offset, 0)
            return offset
        }
        let ticks: UInt64
        if rounding == .roundTowardZero {
            // H.264 historically truncates the difference in seconds.
            guard let value = UInt64(exactly: ((time.seconds - video.origin.seconds) * rate).rounded(.towardZero)) else { return nil }
            ticks = value
        } else {
            let elapsed = (time - video.origin).convertScale(CMTimeScale(rate), method: rounding)
            guard elapsed.isNumeric, elapsed.value >= 0 else { return nil }
            ticks = UInt64(elapsed.value)
        }
        video.maxElapsed = max(video.maxElapsed, ticks)
        self.video = video
        return video.offset &+ UInt32(truncatingIfNeeded: ticks)
    }

    mutating func reset() {
        video = nil
        previousAudio = nil
    }
}
