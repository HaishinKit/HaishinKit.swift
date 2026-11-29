import CoreImage
import CoreMedia
import Foundation
import ImageIO

@main struct ScreenCaptureFrameConverterTests {
    static func main() throws {
        var source: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 4, 2, kCVPixelFormatType_32BGRA, nil, &source) == kCVReturnSuccess)
        let pixels = source!
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        // First row red/green, second row blue/white.
        for y in 0..<2 { for x in 0..<4 {
            let colors: [[UInt8]] = [[0, 0, 255, 255],[0, 255, 0,255],[255,0, 0, 255],[255, 255, 255, 255]]
            let color = colors[y * 2 + x / 2]
            for c in 0..<4 { base[y * stride + x * 4 + c] = color[c] }
        } }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        var time = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(value: 1234, timescale: 600), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format!, sampleTiming: &time, sampleBufferOut: &sample)
        let converter = ScreenCaptureFrameConverter()
        precondition(converter.convert(sample!, orientation: .up) === sample!)
        // Expected quadrants in CoreVideo row order: top-left, top-right, bottom-left, bottom-right.
        let expectations: [(CGImagePropertyOrientation, [Int])] = [
            (.right, [2, 0, 3, 1]), (.left, [1, 3, 0, 2]), (.down, [3, 2, 1, 0]),
            (.upMirrored, [1, 0, 3, 2]), (.downMirrored, [2, 3, 0, 1]),
            (.leftMirrored, [0, 2, 1, 3]), (.rightMirrored, [3, 1, 2, 0])
        ]
        for (orientation, colors) in expectations {
            check(converter, sample: sample!, orientation: orientation, colors: colors)
        }
        let bounded = ScreenCaptureFrameConverter()
        var held = (0..<3).map { _ in bounded.convert(sample!, orientation: .right)! }
        precondition(bounded.convert(sample!, orientation: .right) == nil, "Pool must not grow beyond three buffers")
        held.removeLast()
        precondition(bounded.convert(sample!, orientation: .right) != nil, "Released buffers should be reusable")
        precondition(held.count == 2)
        print("All eight orientation paths, output dimensions, and sample timestamps passed.")
    }
    private static func check(_ converter: ScreenCaptureFrameConverter, sample: CMSampleBuffer,
                              orientation: CGImagePropertyOrientation, colors: [Int]) {
        let result = converter.convert(sample, orientation: orientation)!
        precondition(result.presentationTimeStamp == sample.presentationTimeStamp)
        precondition(result.duration == sample.duration && result.decodeTimeStamp.isValid == sample.decodeTimeStamp.isValid)
        let rotated = result.imageBuffer!
        precondition(CVPixelBufferGetWidth(rotated) == 720 && CVPixelBufferGetHeight(rotated) == 1280)
        let sideways = [CGImagePropertyOrientation.right, .left, .leftMirrored, .rightMirrored].contains(orientation)
        let imageWidth = sideways ? 640 : 720
        let imageHeight = sideways ? 1280 : 360
        let left = (720 - imageWidth) / 2
        let top = (1280 - imageHeight) / 2
        CVPixelBufferLockBaseAddress(rotated, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(rotated, .readOnly) }
        let bytes = CVPixelBufferGetBaseAddress(rotated)!.assumingMemoryBound(to: UInt8.self)
        let palette: [[UInt8]] = [[0, 0, 255], [0, 255, 0], [255, 0, 0], [255, 255, 255]]
        for quadrant in 0..<4 {
            let x = left + imageWidth * (quadrant % 2 == 0 ? 1 : 3) / 4
            let y = top + imageHeight * (quadrant < 2 ? 1 : 3) / 4
            let index = y * CVPixelBufferGetBytesPerRow(rotated) + x * 4
            for channel in 0..<3 {
                precondition(abs(Int(bytes[index + channel]) - Int(palette[colors[quadrant]][channel])) < 10,
                             "Wrong quadrant for orientation \(orientation.rawValue)")
            }
        }
        let black = (sideways ? 10 * CVPixelBufferGetBytesPerRow(rotated) : 10 * 4)
        precondition(bytes[black] < 10 && bytes[black+1] < 10 && bytes[black+2] < 10, "Letterbox should be black: \(orientation.rawValue) \(bytes[black]),\(bytes[black+1]),\(bytes[black+2])")
    }

}
