import AVFoundation
import VideoToolbox

/// Display-only worker. Admission is bounded by PreviewController; this actor never runs on MainActor.
@available(macOS 26.0, *)
actor PlaybackSuperResolution {
    private var processor: VTFrameProcessor?
    private var sourcePool: CVPixelBufferPool?
    private var destinationPool: CVPixelBufferPool?
    private var transfer: VTPixelTransferSession?

    enum Failure: Error { case unsupported, allocation, transfer, frame, sample }

    func prepare(width: Int, height: Int) throws -> String {
        guard VTLowLatencySuperResolutionScalerConfiguration.isSupported else { throw Failure.unsupported }
        let factors = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: width, frameHeight: height)
        guard factors.contains(2) else { throw Failure.unsupported }
        let configuration = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: 2)
        sourcePool = try pool(configuration.sourcePixelBufferAttributes, width: width, height: height)
        destinationPool = try pool(configuration.destinationPixelBufferAttributes, width: width * 2, height: height * 2)
        var session: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr else { throw Failure.transfer }
        transfer = session
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: configuration)
        self.processor = processor
        return "\(width)×\(height) → \(width * 2)×\(height * 2) · 2×"
    }

    func process(_ sample: CMSampleBuffer) async throws -> CMSampleBuffer {
        guard let processor, let transfer, let sourcePool, let destinationPool,
              let image = sample.imageBuffer else { throw Failure.frame }
        let source = try buffer(sourcePool)
        let destination = try buffer(destinationPool)
        guard VTPixelTransferSessionTransferImage(transfer, from: image, to: source) == noErr else { throw Failure.transfer }
        CVBufferPropagateAttachments(image, source)
        CVBufferPropagateAttachments(source, destination)
        // Source clean aperture is in source pixels; the scaled buffer uses its full raster.
        CVBufferRemoveAttachment(destination, kCVImageBufferCleanApertureKey)
        let pts = sample.presentationTimeStamp
        guard let input = VTFrameProcessorFrame(buffer: source, presentationTimeStamp: pts),
              let output = VTFrameProcessorFrame(buffer: destination, presentationTimeStamp: pts) else { throw Failure.frame }
        let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: input, destinationFrame: output)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            processor.process(parameters: parameters) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        guard CVPixelBufferGetWidth(destination) == CVPixelBufferGetWidth(image) * 2,
              CVPixelBufferGetHeight(destination) == CVPixelBufferGetHeight(image) * 2 else { throw Failure.frame }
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

    func close() {
        processor?.endSession()
        processor = nil
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        transfer = nil
        sourcePool = nil
        destinationPool = nil
    }

    private func pool(_ required: [String: any Sendable], width: Int, height: Int) throws -> CVPixelBufferPool {
        var attributes = required
        attributes[kCVPixelBufferWidthKey as String] = width
        attributes[kCVPixelBufferHeightKey as String] = height
        attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: String]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess, let pool else { throw Failure.allocation }
        return pool
    }

    private func buffer(_ pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool,
                [kCVPixelBufferPoolAllocationThresholdKey: 4] as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { throw Failure.allocation }
        return buffer
    }
}
