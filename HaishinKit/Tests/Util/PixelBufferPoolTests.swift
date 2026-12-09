import CoreVideo
import Foundation
import Testing
@testable import HaishinKit

@Suite struct PixelBufferPoolTests {
    @Test func allocationThresholdLimitsNewBuffersAndAllowsReuse() throws {
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: 16,
            kCVPixelBufferHeightKey: 16,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ]
        let pool = try PixelBufferPool(pixelBufferAttributes: attributes as CFDictionary)
        do {
            let first = try pool.makePixelBuffer(allocationThreshold: 1)
            do {
                _ = try pool.makePixelBuffer(allocationThreshold: 1)
                Issue.record("The pool allocated a second buffer above the threshold.")
            } catch PixelBufferPool.Failure.coreVideo(let status) {
                #expect(status == kCVReturnWouldExceedAllocationThreshold)
            }
            withExtendedLifetime(first) {}
        }
        let reused = try pool.makePixelBuffer(allocationThreshold: 1)
        #expect(reused.width == 16)
    }
}
