import Accelerate
import CoreImage
import CoreVideo
import Foundation

extension CVPixelBuffer {
    enum Error: Swift.Error {
        case failedToLock(_ status: CVReturn)
        case failedToUnlock(_ status: CVReturn)
        case unsupportedFormat(_ format: OSType)
    }

    static let lockFlags = CVPixelBufferLockFlags(rawValue: .zero)

    @inlinable @inline(__always)
    var size: CGSize {
        .init(width: width, height: height)
    }

    @inlinable @inline(__always)
    var dataSize: Int {
        CVPixelBufferGetDataSize(self)
    }

    @inlinable @inline(__always)
    package var pixelFormatType: OSType {
        CVPixelBufferGetPixelFormatType(self)
    }

    @inlinable @inline(__always)
    package var baseAddress: UnsafeMutableRawPointer? {
        CVPixelBufferGetBaseAddress(self)
    }

    @inlinable @inline(__always)
    package var planeCount: Int {
        CVPixelBufferGetPlaneCount(self)
    }

    @inlinable @inline(__always)
    package var bytesPerRow: Int {
        CVPixelBufferGetBytesPerRow(self)
    }

    @inlinable @inline(__always)
    package var width: Int {
        CVPixelBufferGetWidth(self)
    }

    @inlinable @inline(__always)
    package var height: Int {
        CVPixelBufferGetHeight(self)
    }

    @inline(__always)
    func copy(_ pixelBuffer: CVPixelBuffer?) throws {
        // https://stackoverflow.com/questions/53132611/copy-a-cvpixelbuffer-on-any-ios-device
        try pixelBuffer?.mutate(.readOnly) { pixelBuffer in
            if planeCount == 0 {
                let dst = self.baseAddress
                let src = pixelBuffer.baseAddress
                let bytesPerRowSrc = pixelBuffer.bytesPerRow
                let bytesPerRowDst = bytesPerRowSrc
                if bytesPerRowSrc == bytesPerRowDst {
                    memcpy(dst, src, height * bytesPerRowSrc)
                } else {
                    var startOfRowSrc = src
                    var startOfRowDst = dst
                    for _ in 0..<height {
                        memcpy(startOfRowDst, startOfRowSrc, min(bytesPerRowSrc, bytesPerRowDst))
                        startOfRowSrc = startOfRowSrc?.advanced(by: bytesPerRowSrc)
                        startOfRowDst = startOfRowDst?.advanced(by: bytesPerRowDst)
                    }
                }
            } else {
                for plane in 0..<planeCount {
                    let dst = baseAddress(ofPlane: plane)
                    let src = pixelBuffer.baseAddress(ofPlane: plane)
                    let height = height(ofPlane: plane)
                    let bytesPerRowSrc = pixelBuffer.bytesPerRow(ofPlane: plane)
                    let bytesPerRowDst = bytesPerRow(ofPlane: plane)
                    if bytesPerRowSrc == bytesPerRowDst {
                        memcpy(dst, src, height * bytesPerRowSrc)
                    } else {
                        var startOfRowSrc = src
                        var startOfRowDst = dst
                        for _ in 0..<height {
                            memcpy(startOfRowDst, startOfRowSrc, min(bytesPerRowSrc, bytesPerRowDst))
                            startOfRowSrc = startOfRowSrc?.advanced(by: bytesPerRowSrc)
                            startOfRowDst = startOfRowDst?.advanced(by: bytesPerRowDst)
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    func lockBaseAddress(_ lockFlags: CVPixelBufferLockFlags = CVPixelBufferLockFlags.readOnly) throws {
        let status = CVPixelBufferLockBaseAddress(self, lockFlags)
        guard status == kCVReturnSuccess else {
            throw Error.failedToLock(status)
        }
    }

    @inline(__always)
    func unlockBaseAddress(_ lockFlags: CVPixelBufferLockFlags = CVPixelBufferLockFlags.readOnly) throws {
        let status = CVPixelBufferUnlockBaseAddress(self, lockFlags)
        guard status == kCVReturnSuccess else {
            throw Error.failedToUnlock(status)
        }
    }

    func makeCIImage() throws -> CIImage {
        try lockBaseAddress(.readOnly)
        let result = CIImage(cvPixelBuffer: self)
        try unlockBaseAddress(.readOnly)
        return result
    }

    @inline(__always)
    func mutate(_ lockFlags: CVPixelBufferLockFlags, lambda: (CVPixelBuffer) throws -> Void) throws {
        let status = CVPixelBufferLockBaseAddress(self, lockFlags)
        guard status == kCVReturnSuccess else {
            throw Error.failedToLock(status)
        }
        defer {
            CVPixelBufferUnlockBaseAddress(self, lockFlags)
        }
        try lambda(self)
    }

    @inlinable
    @inline(__always)
    package func baseAddress(ofPlane index: Int) -> UnsafeMutableRawPointer? {
        CVPixelBufferGetBaseAddressOfPlane(self, index)
    }

    @inlinable
    @inline(__always)
    package func height(ofPlane index: Int) -> Int {
        CVPixelBufferGetHeightOfPlane(self, index)
    }

    @inlinable
    @inline(__always)
    package func bytesPerRow(ofPlane index: Int) -> Int {
        CVPixelBufferGetBytesPerRowOfPlane(self, index)
    }

    @inlinable
    @inline(__always)
    package func width(ofPlane index: Int) -> Int {
        CVPixelBufferGetWidthOfPlane(self, index)
    }
}
