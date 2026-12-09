import CoreVideo
import Foundation

/// Wraps a Core Video pool and returns owned pixel buffers. Serialize access to the pool.
package final class PixelBufferPool {
    package enum Failure: Swift.Error {
        case coreVideo(CVReturn)
        case missingResult
    }

    private var pool: CVPixelBufferPool?

    package init() {}

    package convenience init(pixelBufferAttributes: CFDictionary) throws(Failure) {
        self.init()
        try setAttributes(pixelBufferAttributes)
    }

    /// Recreates the pool with the supplied pixel buffer attributes.
    /// If creation fails, the pool stays unconfigured until the next successful call.
    package func setAttributes(_ pixelBufferAttributes: CFDictionary) throws(Failure) {
        self.pool = nil
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, pixelBufferAttributes, &pool)
        guard status == kCVReturnSuccess else { throw .coreVideo(status) }
        guard let pool else { throw .missingResult }
        self.pool = pool
    }

    /// Reuses a buffer or allocates one, subject to the optional maximum number of allocated buffers.
    package func makePixelBuffer(allocationThreshold: Int? = nil) throws(Failure) -> CVPixelBuffer {
        guard let pool else { throw .missingResult }
        var pixelBuffer: CVPixelBuffer?
        let status: CVReturn
        if let allocationThreshold {
            let attributes = [kCVPixelBufferPoolAllocationThresholdKey: allocationThreshold] as CFDictionary
            status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool, attributes, &pixelBuffer)
        } else {
            status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        }
        guard status == kCVReturnSuccess else { throw .coreVideo(status) }
        guard let pixelBuffer else { throw .missingResult }
        return pixelBuffer
    }
}
