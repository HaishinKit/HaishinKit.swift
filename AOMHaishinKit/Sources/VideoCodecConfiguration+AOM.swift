import HaishinKit

extension VideoCodecConfiguration {
    var aomSettings: AOMVideoCodecSettings {
        .init(videoSize: videoSize, bitRate: bitRate, expectedFrameRate: expectedFrameRate,
              maxKeyFrameIntervalDuration: Double(maxKeyFrameIntervalDuration),
              bitRateMode: bitRateMode == .average ? .average : .constant)
    }
}
