import CoreMedia
import Foundation
import Testing
@testable import SRTHaishinKit

@Suite struct TSTimestampTests {
    @Test func pesHeaderKeepsTheDtsPrefixBeforeItsTimestampOrigin() {
        var header = PESOptionalHeader()
        header.setTimestamp(.zero, presentationTimeStamp: .zero,
                            decodeTimeStamp: CMTime(value: -1, timescale: 1))
        #expect(header.ptsDtsIndicator == 3)
        #expect(header.optionalFields[0] & 0xf0 == 0x30)
        #expect(header.optionalFields[5] & 0xf0 == 0x10)
        #expect(TSTimestamp.decode(header.optionalFields, offset: 5) == (Int64(1) << 33) - 90_000)
    }

    @Test(arguments: [-9_000, -6_000, -1, 1 << 33, (1 << 33) + 37] as [Int64])
    func wrappingPreservesTheTimestampPrefix(value: Int64) {
        for prefix in [0x10, 0x20, 0x30] as [UInt8] {
            let bytes = TSTimestamp.encode(value, prefix)
            #expect(bytes[0] & 0xf0 == prefix)
            #expect(TSTimestamp.decode(bytes) == value & ((Int64(1) << 33) - 1))
            #expect(bytes[0] & 1 == 1)
            #expect(bytes[2] & 1 == 1)
            #expect(bytes[4] & 1 == 1)
        }
        #expect(TSTimestamp.encode(-1, 0x10) == Data([0x1f, 0xff, 0xff, 0xff, 0xff]))
    }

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
