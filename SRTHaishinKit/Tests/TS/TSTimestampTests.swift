import Foundation
import Testing
@testable import SRTHaishinKit

@Suite struct TSTimestampTests {
    @Test func incompleteOptionalTimestampsAreRejectedBeforeByteAccess() {
        for (indicator, count): (UInt8, Int) in [(2, 4), (3, 9), (1, 10)] {
            var header = PESOptionalHeader()
            header.ptsDtsIndicator = indicator
            header.optionalFields = Data(repeating: 0, count: count)
            #expect(header.makeSampleTimingInfo(.invalid) == nil)
        }
        var pts = PESOptionalHeader()
        pts.ptsDtsIndicator = 2
        pts.optionalFields = TSTimestamp.encode(1, 0x20)
        #expect(pts.makeSampleTimingInfo(.invalid)?.presentationTimeStamp.value == 1)
        pts.ptsDtsIndicator = 3
        pts.optionalFields += TSTimestamp.encode(0, 0x10)
        #expect(pts.makeSampleTimingInfo(.invalid)?.decodeTimeStamp.value == 0)
    }
    @Test func decodesTheLowSevenBitsFromTheFifthByte() {
        // Independent five-byte PTS vectors, including a nonzero data offset.
        #expect(TSTimestamp.decode(Data([0x21, 0, 1, 0, 3])) == 1)
        #expect(TSTimestamp.decode(Data([0x21, 0, 5, 0xbf, 0x21])) == 90_000)
        #expect(TSTimestamp.decode(Data([0x2f, 0xff, 0xff, 0xff, 0xff])) == (Int64(1) << 33) - 1)
        #expect(TSTimestamp.decode(Data([0xaa, 0xbb, 0x21, 0, 1, 0, 0xff]), offset: 2) == 127)
    }

    @Test(arguments: [0, 1, 127, 128, 255, 90_000, (1 << 32) + 37, (1 << 33) - 100, (1 << 33) - 1] as [Int64])
    func allCounterBitsSurviveTheWireFormat(value: Int64) {
        #expect(TSTimestamp.decode(TSTimestamp.encode(value, 0x20)) == value)
    }
}
