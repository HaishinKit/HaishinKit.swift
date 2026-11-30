import Testing
@testable import HaishinKit

@Suite struct MediaTimestampUnwrapperTests {
    @Test(arguments: [32, 33])
    func wrapAndSmallBFrameStepsKeepTheirMeaning(bits: Int) {
        let modulus = UInt64(1) << bits
        var clock = MediaTimestampUnwrapper(bits: bits)
        #expect(clock.unwrap(modulus - 3000) == Int64(modulus) - 3000)
        #expect(clock.unwrap(0) == Int64(modulus))
        #expect(clock.unwrap(6000) == Int64(modulus) + 6000)
        #expect(clock.unwrap(3000) == Int64(modulus) + 3000)
        #expect(clock.unwrap(9000) == Int64(modulus) + 9000)
    }

    @Test func ptsAndDtsCanStraddleTheWrapInTheVeryFirstPacket() {
        let modulus = UInt64(1) << 33
        var clock = MediaTimestampUnwrapper(bits: 33)
        let dts = clock.unwrap(modulus - 100)
        #expect(clock.project(100, near: dts) == Int64(modulus) + 100)
        #expect(clock.unwrap(200) == Int64(modulus) + 200)
    }
}
