@preconcurrency import AVFoundation
import Testing
import VideoToolbox
@testable import HaishinKit

@Suite struct VideoPresentationNativeTests {
    @Test(arguments: [VideoCodecType.h264, .hevc])
    func nativeBFramesDrainInPresentationOrderWithoutLosingPictures(codec: VideoCodecType) throws {
        let encoded = VideoPresentationTestSamples()
        let encoder = VideoToolboxCodec()
        encoder.settings = VideoCodecSettings(videoSize: .init(width: 320, height: 180), bitRate: 500_000,
            profileLevel: (codec == .h264 ? kVTProfileLevel_H264_Main_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
            allowFrameReordering: true)
        encoder.setOutput { encoded.append($0) }
        encoder.startRunning()
        defer { encoder.stopRunning() }
        for index in 1...45 { encoder.append(try frame(index)) }
        try encoder.finish(output: { encoded.append($0) })
        let packets = encoded.snapshot
        try #require(packets.count == 45, "Received \(packets.count) encoded samples")
        let format = try #require(packets.first?.formatDescription)
        let depth = VideoReorderDepth.value(for: format)
        #expect((0..<16).contains(depth))
        // The native encoder can choose not to use B pictures. The deterministic
        // queue test covers a mandatory 0,3,1,2 reorder independent of hardware.
        let decoded = VideoPresentationTestSamples()
        let decoder = try VideoToolboxCodec(codec: codec, operation: .decode, configuration: .init())
        defer { decoder.invalidate() }
        for packet in packets { try decoder.convert(packet, output: { decoded.append($0) }) }
        try decoder.finish(output: { decoded.append($0) })
        let times = decoded.snapshot.map(\.presentationTimeStamp)
        #expect(times.count == packets.count)
        #expect(times == times.sorted { CMTimeCompare($0, $1) < 0 })
        #expect(times == (1...45).map { CMTime(value: Int64($0), timescale: 30) })
    }

    @Test func malformedParameterSetsAreBoundedAndBaselineNeedsNoReorderWait() {
        let baseline = Data([0x67, 0x42, 0, 0x1f, 0x80])
        #expect(VideoReorderDepth.h264(baseline) == 0)
        for size in 0..<100 {
            let data = Data(repeating: 0, count: size)
            #expect(VideoReorderDepth.h264(data) == nil)
            #expect(VideoReorderDepth.hevc(data) == nil)
        }
        #expect(VideoReorderDepth.h264(Data([0x67, 77, 0, 31, 0])) == nil)
        #expect(VideoReorderDepth.hevc(Data([0x42, 1, 0])) == nil)
    }

    private func frame(_ index: Int) throws -> CMSampleBuffer {
        let sample = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 320, height: 180))
        let pixel = try #require(sample.imageBuffer)
        CVPixelBufferLockBaseAddress(pixel, [])
        if let base = CVPixelBufferGetBaseAddress(pixel) {
            memset(base, Int32(index * 5), CVPixelBufferGetDataSize(pixel))
        }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        try #require(CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &result) == noErr)
        return try #require(result)
    }
}
