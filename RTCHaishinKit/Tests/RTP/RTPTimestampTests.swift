import AVFoundation
import Foundation
import Testing

@testable import RTCHaishinKit

@Suite struct RTPTimestampTests {
    @Test func convertRTPPacketTimestamp_H264() throws {
        var timestamp = RTPTimestamp(90000.0)
        #expect(timestamp.convert(CMTime(value: 511364443358833, timescale: 1000000000)) == 0)
        #expect(timestamp.convert(CMTime(value: 511364476594833, timescale: 1000000000)) == 2991)
        #expect(timestamp.convert(CMTime(value: 511364509930833, timescale: 1000000000)) == 5991)
    }
}

extension RTPTimestampTests {
    @Test func receivedVideoClockUnwrapsAndRetainsBFrameOffsets() {
        var timestamp = RTPTimestamp(90_000)
        let a: CMTime = timestamp.convert(UInt32.max - 2999)
        let b: CMTime = timestamp.convert(UInt32(0))
        let c: CMTime = timestamp.convert(UInt32(6000))
        let d: CMTime = timestamp.convert(UInt32(3000))
        #expect((b - a).value == 3000)
        #expect((c - b).value == 6000)
        #expect((d - c).value == -3000)
        timestamp.resetReceiveClock()
        let reset: CMTime = timestamp.convert(UInt32(3000))
        #expect(reset.value == 3000)
    }
}
