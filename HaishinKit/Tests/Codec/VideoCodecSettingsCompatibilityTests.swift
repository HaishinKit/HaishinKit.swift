import AVFoundation
import Testing
@testable import HaishinKit

@Suite struct VideoCodecSettingsCompatibilityTests {
    @Test func legacyInitializerRemainsUsableAsAFunctionValue() {
        let make: (CGSize, Int, String, VideoCodecSettings.ScalingMode, VideoCodecSettings.BitRateMode,
            Int32, Bool?, [Double]?, Bool, Bool, Double?) -> VideoCodecSettings = VideoCodecSettings.init
        let settings = make(.init(width: 1280, height: 720), 3_000_000,
            kVTProfileLevel_H264_Main_AutoLevel as String, .trim, .average, 2, false, nil, false, true, 30)
        #expect(settings.videoSize == CGSize(width: 1280, height: 720))
        #expect(settings.bitRate == 3_000_000)
        #expect(settings.profileLevel == kVTProfileLevel_H264_Main_AutoLevel as String)
        #expect(settings.allowFrameReordering == false)
        #expect(settings.expectedFrameRate == 30)
        #expect(settings.codec == nil && settings.codecFactoryIdentifier == nil)
        #expect(VideoCodecSettings().videoSize == CGSize(width: 854, height: 480))
        #expect(VideoCodecSettings(codec: .vp9).codec == .vp9)
    }
}
