import HaishinKit

extension VideoCodecConfiguration {
    func vpxSettings(_ format: VPXVideoCodecSettings.Format) -> VPXVideoCodecSettings {
        .init(videoSize: videoSize, bitRate: bitRate, expectedFrameRate: expectedFrameRate,
              maxKeyFrameIntervalDuration: Double(maxKeyFrameIntervalDuration), format: format,
              bitRateMode: bitRateMode == .average ? .average : .constant)
    }
}
