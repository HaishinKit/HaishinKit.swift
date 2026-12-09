import CoreVideo

/// Selects and owns the synchronous backend used for ordinary pixel transfer.
final class PixelTransfer {
    private let operation: (CVPixelBuffer, CVPixelBuffer) throws -> Void

    init?(strategy: I420SampleBufferConverter.Strategy, scalingMode: VideoCodecSettings.ScalingMode) throws {
        switch strategy {
        case .videoToolbox:
            guard #available(iOS 16, tvOS 16, *) else { return nil }
            operation = try VideoToolboxPixelTransfer(scalingMode: scalingMode).convert
        case .accelerate:
            operation = AcceleratePixelTransfer(scalingMode: scalingMode).convert
        }
    }

    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws {
        try operation(source, destination)
    }
}
