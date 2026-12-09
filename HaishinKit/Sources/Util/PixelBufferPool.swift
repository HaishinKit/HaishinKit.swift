import CoreVideo
import Foundation

/// Wraps a Core Video pool and returns owned pixel buffers.
package final class PixelBufferPool {
    package enum Failure: Swift.Error {
        case coreVideo(CVReturn)
        case missingResult
    }

    private let pool: CVPixelBufferPool

    package init(pixelBufferAttributes: CFDictionary) throws(Failure) {
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, pixelBufferAttributes, &pool)
        guard status == kCVReturnSuccess else { throw .coreVideo(status) }
        guard let pool else { throw .missingResult }
        self.pool = pool
    }

    package func makePixelBuffer() throws(Failure) -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        guard status == kCVReturnSuccess else { throw .coreVideo(status) }
        guard let pixelBuffer else { throw .missingResult }
        return pixelBuffer
    }
}
