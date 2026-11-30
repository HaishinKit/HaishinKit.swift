import CoreMedia
import HaishinKit
import Testing
@testable import SRTHaishinKit

@Suite struct PESClockTests {
    @Test func ptsAndDtsStayInTheSameCycleAcrossWrapAndBFrames() throws {
        let modulus = Int64(1) << 33
        var clock = PESClock()
        let firstOptional = clock.timing(header(pts: 100, dts: modulus - 100), previous: .invalid)
        let first = try #require(firstOptional)
        #expect(first.presentationTimeStamp.value == modulus + 100)
        #expect(first.decodeTimeStamp.value == modulus - 100)
        let secondOptional = clock.timing(header(pts: 50, dts: 0), previous: first.presentationTimeStamp)
        let second = try #require(secondOptional)
        #expect(second.presentationTimeStamp.value == modulus + 50)
        #expect(second.decodeTimeStamp.value == modulus)
        #expect(second.duration == .invalid) // Backwards PTS is not a negative frame duration.
        let nextOptional = clock.timing(header(pts: 200, dts: 100), previous: second.presentationTimeStamp)
        let next = try #require(nextOptional)
        #expect(next.presentationTimeStamp.value == modulus + 200)
        #expect(next.duration.value == 150)
    }

    @Test func ptsOnlyClockWrapsWithoutAFalseDiscontinuity() throws {
        let modulus = Int64(1) << 33
        var clock = PESClock()
        let firstOptional = clock.timing(header(pts: modulus - 100), previous: .invalid)
        let first = try #require(firstOptional)
        let secondOptional = clock.timing(header(pts: 100), previous: first.presentationTimeStamp)
        let second = try #require(secondOptional)
        #expect(second.presentationTimeStamp.value == modulus + 100)
        #expect(second.duration.value == 200)
    }

    private func header(pts: Int64, dts: Int64? = nil) -> PESOptionalHeader {
        var header = PESOptionalHeader()
        header.ptsDtsIndicator = dts == nil ? 2 : 3
        header.optionalFields = TSTimestamp.encode(pts, header.ptsDtsIndicator << 4)
        if let dts { header.optionalFields += TSTimestamp.encode(dts, 0x10) }
        header.pesHeaderLength = UInt8(header.optionalFields.count)
        return header
    }
}
