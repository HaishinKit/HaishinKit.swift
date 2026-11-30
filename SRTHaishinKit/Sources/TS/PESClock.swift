import CoreMedia
import HaishinKit

/// One MPEG-TS PID's 33-bit clock. PTS is projected relative to DTS when present.
struct PESClock {
    private var clock = MediaTimestampUnwrapper(bits: 33)

    mutating func timing(_ header: PESOptionalHeader, previous: CMTime) -> CMSampleTimingInfo? {
        guard let raw = header.makeSampleTimingInfo(.invalid), raw.presentationTimeStamp.isNumeric else { return nil }
        let pts: Int64
        var dts = CMTime.invalid
        if raw.decodeTimeStamp.isNumeric {
            let value = clock.unwrap(UInt64(raw.decodeTimeStamp.value))
            dts = CMTime(value: value, timescale: CMTimeScale(TSTimestamp.resolution))
            pts = clock.project(UInt64(raw.presentationTimeStamp.value), near: value)
        } else {
            pts = clock.unwrap(UInt64(raw.presentationTimeStamp.value))
        }
        let presentation = CMTime(value: pts, timescale: CMTimeScale(TSTimestamp.resolution))
        let duration = previous.isNumeric && presentation > previous ? presentation - previous : .invalid
        return CMSampleTimingInfo(duration: duration, presentationTimeStamp: presentation, decodeTimeStamp: dts)
    }
}
