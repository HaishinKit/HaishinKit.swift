import AVFAudio
import CoreMedia
import Foundation
import HaishinKit

struct RTPTimestamp {
    static let startedAt: Double = -1

    private let rate: Double
    private var startedAt = Self.startedAt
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

    mutating func convert(_ time: CMTime) -> UInt32 {
        let seconds = time.seconds
        if startedAt == Self.startedAt {
            startedAt = seconds
        }
        let timestamp = UInt64((seconds - startedAt) * rate)
        return UInt32(timestamp & 0xFFFFFFFF)
    }

    mutating func reset() {
        startedAt = Self.startedAt
        previousAudio = nil
    }
}
