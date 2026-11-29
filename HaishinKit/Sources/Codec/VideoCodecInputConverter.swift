import CoreMedia
import CoreVideo
import VideoToolbox

/// Serial-executor helper for optional 8-bit SDR software codecs.
/// Converts/scales BGRA, NV12 or I420 into video-range I420; HDR is rejected.
public final class VideoCodecInputConverter {
    private let transfer: (any VideoCodecPixelTransfer)?
    private let pool: CVPixelBufferPool
    private let size: CGSize

    public init(videoSize: CGSize, scalingMode: VideoCodecSettings.ScalingMode = .trim) throws {
        guard videoSize.width.isFinite, videoSize.height.isFinite,
              videoSize.width >= 2, videoSize.height >= 2,
              videoSize.width <= 65535, videoSize.height <= 65535,
              videoSize.width.rounded() == videoSize.width, videoSize.height.rounded() == videoSize.height,
              Int(videoSize.width).isMultiple(of: 2), Int(videoSize.height).isMultiple(of: 2),
              videoSize.width * videoSize.height <= 16_777_216 else { throw VideoCodecError.invalidConfiguration }
        size = videoSize
        if #available(iOS 16, tvOS 16, *) { transfer = try NativeVideoCodecPixelTransfer(scalingMode: scalingMode) }
        else { transfer = nil }
        var result: CVPixelBufferPool?
        let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: Int(videoSize.width), kCVPixelBufferHeightKey: Int(videoSize.height),
                                         kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8Planar]
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result) == kCVReturnSuccess, let result else {
            throw VideoCodecError.invalidConfiguration
        }
        pool = result
    }

    public func convert(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
        guard let source = sample.imageBuffer, let description = sample.formatDescription, !description.isHDR else { throw VideoCodecError.invalidInput }
        let format = CVPixelBufferGetPixelFormatType(source)
        guard [kCVPixelFormatType_420YpCbCr8Planar, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
               kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA].contains(format) else { throw VideoCodecError.invalidInput }
        if format == kCVPixelFormatType_420YpCbCr8Planar,
           CVPixelBufferGetWidth(source) == Int(size.width), CVPixelBufferGetHeight(source) == Int(size.height) { return sample }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess, let destination else { throw VideoCodecError.invalidInput }
        guard let transfer else { throw VideoCodecError.invalidInput }
        try transfer.convert(source, to: destination)
        var outputFormat: CMFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: destination, formatDescriptionOut: &outputFormat) == noErr,
              let outputFormat else { throw VideoCodecError.invalidInput }
        var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp, decodeTimeStamp: sample.decodeTimeStamp)
        var output: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: destination, formatDescription: outputFormat,
                                                       sampleTiming: &timing, sampleBufferOut: &output) == noErr, let output else { throw VideoCodecError.invalidInput }
        return output
    }
}

private protocol VideoCodecPixelTransfer: AnyObject {
    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws
}

@available(iOS 16, tvOS 16, *)
private final class NativeVideoCodecPixelTransfer: VideoCodecPixelTransfer {
    private let session: VTPixelTransferSession
    init(scalingMode: VideoCodecSettings.ScalingMode) throws {
        var result: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &result) == noErr, let result else {
            throw VideoCodecError.invalidConfiguration
        }
        session = result
        guard VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode,
                                   value: scalingMode.rawValue as CFString) == noErr else { throw VideoCodecError.invalidConfiguration }
    }
    deinit { VTPixelTransferSessionInvalidate(session) }
    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws {
        guard VTPixelTransferSessionTransferImage(session, from: source, to: destination) == noErr else { throw VideoCodecError.invalidInput }
    }
}
