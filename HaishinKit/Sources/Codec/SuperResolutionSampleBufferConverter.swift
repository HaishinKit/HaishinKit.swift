import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// A low-latency VideoToolbox processor that doubles the dimensions of decoded video for display.
///
/// The converter uses the pixel formats required by the processor and preserves sample timing.
/// Keep at most one conversion in flight and use the original sample when preparation or conversion fails.
@available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, *)
public actor SuperResolutionSampleBufferConverter {
    /// Errors specific to preparing and using the super-resolution processor.
    public enum Failure: Swift.Error {
        /// The current device or input dimensions do not support 2× processing.
        case unsupported
        /// A previous conversion is still in progress.
        case busy
        /// The converter has no active session or was closed during conversion.
        case notPrepared
        /// The input has no image buffer or its dimensions do not match the prepared session.
        case invalidInput
        /// A processor frame could not be created or its output dimensions were unexpected.
        case frame
        /// Core Media could not wrap the output image in a sample buffer.
        case sample
    }

    private final class Session {
        let processor: VTFrameProcessor
        let transfer: VideoToolboxPixelTransfer
        let sourcePool: CVPixelBufferPool
        let destinationPool: CVPixelBufferPool
        let width: Int
        let height: Int

        init(width: Int, height: Int) throws {
            let configuration = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: 2)
            self.width = width
            self.height = height
            sourcePool = try Self.makePool(configuration.sourcePixelBufferAttributes, width: width, height: height)
            destinationPool = try Self.makePool(configuration.destinationPixelBufferAttributes, width: width * 2, height: height * 2)
            transfer = try VideoToolboxPixelTransfer(scalingMode: .normal)
            let processor = VTFrameProcessor()
            try processor.startSession(configuration: configuration)
            self.processor = processor
        }

        deinit { processor.endSession() }

        private static func makePool(_ required: [String: any Sendable], width: Int, height: Int) throws -> CVPixelBufferPool {
            var attributes = required
            attributes[kCVPixelBufferWidthKey as String] = width
            attributes[kCVPixelBufferHeightKey as String] = height
            attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: String]
            var pool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            guard status == kCVReturnSuccess else { throw PixelBufferPool.Failure.coreVideo(status) }
            guard let pool else { throw PixelBufferPool.Failure.missingResult }
            return pool
        }
    }

    private var session: Session?
    private var isProcessing = false

    /// Creates an unconfigured converter. Call ``prepare(width:height:)`` before converting samples.
    public init() {}

    /// Reports the scale factors the current device supports for the given input size.
    /// - Parameters:
    ///   - width: Input image width in pixels, from 1 through half of `Int32.max`.
    ///   - height: Input image height in pixels, from 1 through half of `Int32.max`.
    /// - Returns: Supported scale factors, or an empty array for unavailable processing or invalid dimensions.
    ///   The converter requires the returned factors to include 2.
    public static func supportedScaleFactors(width: Int, height: Int) -> [Float] {
        let validDimensions = 1...(Int(Int32.max) / 2)
        guard validDimensions.contains(width), validDimensions.contains(height),
              VTLowLatencySuperResolutionScalerConfiguration.isSupported else { return [] }
        return VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: width, frameHeight: height)
    }

    /// Prepares a 2× session on this actor. VideoToolbox may load a model during preparation.
    /// - Parameters:
    ///   - width: Input image width in pixels, from 1 through half of `Int32.max`.
    ///   - height: Input image height in pixels, from 1 through half of `Int32.max`.
    /// - Throws: ``Failure/busy`` while a conversion is in flight, ``Failure/unsupported`` if 2× is unavailable,
    ///   or an error from pool allocation or VideoToolbox. A failed preparation leaves any existing session active.
    public func prepare(width: Int, height: Int) throws {
        guard !isProcessing else { throw Failure.busy }
        guard Self.supportedScaleFactors(width: width, height: height).contains(2) else { throw Failure.unsupported }
        session = try Session(width: width, height: height)
    }

    /// Converts one decoded frame through the active 2× session.
    /// - Parameter sample: A decoded video sample with the prepared dimensions and a presentation timestamp.
    ///   Keep the input image immutable until this call returns.
    /// - Returns: A sample owning the doubled image and preserving presentation timestamp, decode timestamp, and duration.
    /// - Throws: ``Failure`` for invalid input, an unavailable session, concurrent conversion, or invalid output,
    ///   or an error from buffer allocation or VideoToolbox.
    public func convert(_ sample: CMSampleBuffer) async throws -> CMSampleBuffer {
        guard !isProcessing else { throw Failure.busy }
        guard let session else { throw Failure.notPrepared }
        guard let image = sample.imageBuffer, image.width == session.width, image.height == session.height else {
            throw Failure.invalidInput
        }
        isProcessing = true
        defer { isProcessing = false }
        let source = try makePixelBuffer(from: session.sourcePool)
        let destination = try makePixelBuffer(from: session.destinationPool)
        try session.transfer.convert(image, to: source)
        CVBufferPropagateAttachments(image, source)
        CVBufferPropagateAttachments(source, destination)
        // The source clean aperture is measured in source pixels.
        CVBufferRemoveAttachment(destination, kCVImageBufferCleanApertureKey)
        let pts = sample.presentationTimeStamp
        guard let input = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: pts),
              let output = VTFrameProcessorFrame(buffer: destination, presentationTimeStamp: pts) else { throw Failure.frame }
        let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: input, destinationFrame: output)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            session.processor.process(parameters: parameters) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        // Keep the native session alive until its completion, even when close() ran while suspended.
        guard self.session === session else { throw Failure.notPrepared }
        guard destination.width == session.width * 2, destination.height == session.height * 2 else { throw Failure.frame }
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: destination, formatDescriptionOut: &description) == noErr,
              let description else { throw Failure.sample }
        var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: pts, decodeTimeStamp: sample.decodeTimeStamp)
        var result: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: destination, formatDescription: description,
                                                       sampleTiming: &timing, sampleBufferOut: &result) == noErr,
              let result else { throw Failure.sample }
        return result
    }

    /// Discards the active session. A conversion already in flight finishes natively before that session is released.
    /// Call ``prepare(width:height:)`` again after any in-flight conversion returns to reuse the converter.
    public func close() {
        session = nil
    }

    private func makePixelBuffer(from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        let attributes = [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, attributes, &pixelBuffer)
        guard status == kCVReturnSuccess else { throw PixelBufferPool.Failure.coreVideo(status) }
        guard let pixelBuffer else { throw PixelBufferPool.Failure.missingResult }
        return pixelBuffer
    }
}
