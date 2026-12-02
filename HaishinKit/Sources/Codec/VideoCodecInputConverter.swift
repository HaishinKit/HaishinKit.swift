import CoreMedia
import CoreVideo
import VideoToolbox

/// Serial-executor helper for optional 8-bit SDR software codecs.
/// Converts/scales BGRA, NV12 or I420 into video-range I420; HDR is rejected.
///
/// M1 Pro, macOS 27.2.1, Xcode 27.2, optimized build, December 3, 2026.
/// Video-range NV12 1080p to I420 720p, 480 frames per backend.
/// VideoToolbox median/p95: 1.315/1.487 ms. vImage: 1.670/1.858 ms.
/// Software preview + H.264 recording + VP9 took 1.000 s with VideoToolbox
/// and 1.031 s with vImage (median of three 150-frame runs with shared NV12).
/// Reproduce with scripts/VideoCodecPixelTransferBenchmark.swift. Its fan-out
/// mode uses FFmpeg for preview and recording.
///
/// Once iOS/tvOS 15 support ends, simplify `Strategy.automatic` to return
/// `.videoToolbox` and keep these measurements as the rationale for the default.
public final class VideoCodecInputConverter {
    /// Selects the implementation for pixel format conversion and scaling.
    public enum Strategy: Sendable {
        /// Uses VideoToolbox pixel transfer on iOS/tvOS 16 and later.
        case videoToolbox
        /// Uses Accelerate vImage for 8-bit SDR input with even image dimensions.
        case vImage

        /// Uses VideoToolbox on supported OS versions and vImage on iOS/tvOS 15.
        public static var automatic: Self {
            if #available(iOS 16, tvOS 16, *) {
                return .videoToolbox
            }
            return .vImage
        }
    }

    private let transfer: (any VideoCodecPixelTransfer)?
    private let pool: CVPixelBufferPool
    private let size: CGSize

    /// Prepares an I420 pixel pool and selects the pixel-transfer implementation for the current OS.
    /// - Parameters:
    ///   - videoSize: Positive, even integer dimensions, at most 65,535 per axis and 16,777,216 pixels in total.
    ///   - scalingMode: How conversion fits the input; defaults to trim.
    /// - Throws: `VideoCodecError.invalidConfiguration` for invalid dimensions or failed native setup.
    /// Uses vImage for even-sized input on iOS/tvOS 15 and VideoToolbox on newer versions.
    public convenience init(videoSize: CGSize, scalingMode: VideoCodecSettings.ScalingMode = .trim) throws {
        try self.init(videoSize: videoSize, scalingMode: scalingMode, strategy: .automatic)
    }

    /// Prepares an I420 pixel pool and the selected transfer strategy.
    /// - Parameters:
    ///   - videoSize: Positive, even integer dimensions, at most 65,535 per axis and 16,777,216 pixels in total.
    ///   - scalingMode: How conversion fits the input. Defaults to trim.
    ///   - strategy: Backend for conversion and scaling. Both backends pass through matching I420.
    /// - Throws: `VideoCodecError.invalidConfiguration` for invalid dimensions or failed backend setup.
    /// On iOS/tvOS 15, explicit `.videoToolbox` selection accepts only matching I420. Use the converter on a serial executor.
    public init(videoSize: CGSize, scalingMode: VideoCodecSettings.ScalingMode = .trim, strategy: Strategy) throws {
        guard videoSize.width.isFinite, videoSize.height.isFinite,
              videoSize.width >= 2, videoSize.height >= 2,
              videoSize.width <= 65535, videoSize.height <= 65535,
              videoSize.width.rounded() == videoSize.width, videoSize.height.rounded() == videoSize.height,
              Int(videoSize.width).isMultiple(of: 2), Int(videoSize.height).isMultiple(of: 2),
              videoSize.width * videoSize.height <= 16_777_216 else { throw VideoCodecError.invalidConfiguration }
        size = videoSize
        switch strategy {
        case .videoToolbox:
            if #available(iOS 16, tvOS 16, *) {
                transfer = try NativeVideoCodecPixelTransfer(scalingMode: scalingMode)
            } else {
                transfer = nil
            }
        case .vImage:
            transfer = VImageVideoCodecPixelTransfer(scalingMode: scalingMode)
        }
        var result: CVPixelBufferPool?
        let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: Int(videoSize.width), kCVPixelBufferHeightKey: Int(videoSize.height),
                                         kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8Planar]
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &result) == kCVReturnSuccess, let result else {
            throw VideoCodecError.invalidConfiguration
        }
        pool = result
    }

    /// Converts or scales an 8-bit SDR image into video-range I420 while retaining its timing.
    /// - Parameter sample: I420, NV12 or BGRA input with a video format description. HDR is rejected.
    /// - Returns: The original sample for matching I420, or a sample owning the converted pixel buffer.
    /// - Throws: `VideoCodecError.invalidInput` for unsupported input, unavailable pixel transfer, or conversion failure.
    /// Calls on this instance must be serialized. No HDR tone mapping or high-bit-depth conversion is performed.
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
