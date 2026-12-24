import Foundation

extension VideoCodecSettings {
    package var codecConfiguration: VideoCodecConfiguration {
        get throws {
            if bitRateMode != .average {
                guard #available(iOS 16, tvOS 16, macOS 13, *), bitRateMode == .constant else { throw VideoCodecError.invalidConfiguration }
            }
            return .init(videoSize: videoSize, bitRate: bitRate, expectedFrameRate: expectedFrameRate ?? 30,
              maxKeyFrameIntervalDuration: maxKeyFrameIntervalDuration,
              bitRateMode: bitRateMode == .average ? .average : .constant, scalingMode: scalingMode)
        }
    }
}
