import CoreImage
import CoreMedia
import ImageIO

/// ScreenCaptureKit reports display rotation separately from the pixel buffer.
/// Software rendering keeps rotated capture usable while the app is backgrounded.
final class ScreenCaptureFrameConverter {
    private let context = CIContext(options: [.useSoftwareRenderer: true])
    private let bounds = CGRect(x: 0, y: 0, width: 720, height: 1280)
    private var pool: CVPixelBufferPool?

    func convert(_ sample: CMSampleBuffer, orientation: CGImagePropertyOrientation) -> CMSampleBuffer? {
        guard orientation != .up else { return sample }
        guard let pixels = sample.imageBuffer else { return nil }
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferWidthKey: 720,
                kCVPixelBufferHeightKey: 1280,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:]
            ] as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var destination: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool,
            [kCVPixelBufferPoolAllocationThresholdKey: 3] as CFDictionary, &destination)
        guard status == kCVReturnSuccess, let destination else { return nil }
        let image = CIImage(cvPixelBuffer: pixels).oriented(orientation)
        let scale = min(bounds.width / image.extent.width, bounds.height / image.extent.height)
        let fitted = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
            .transformed(by: .init(scaleX: scale, y: scale))
            .transformed(by: .init(translationX: (bounds.width - image.extent.width * scale) / 2,
                                  y: (bounds.height - image.extent.height * scale) / 2))
        let letterboxed = fitted.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .black).cropped(to: bounds),
            kCIInputMaskImageKey: CIImage(color: .white).cropped(to: fitted.extent)
        ])
        context.render(letterboxed, to: destination,
                       bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: destination,
                formatDescriptionOut: &description) == noErr, let description else { return nil }
        var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp,
                                       decodeTimeStamp: sample.decodeTimeStamp)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: destination,
                formatDescription: description, sampleTiming: &timing, sampleBufferOut: &result) == noErr else { return nil }
        return result
    }
}
