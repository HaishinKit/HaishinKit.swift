import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

/// Renders stream video in an offscreen composition.
///
/// While the screen actor is busy, a new image replaces the previous waiting image.
///
/// ## Usage
/// ```swift
/// Task { @ScreenActor in
///     let video = StreamScreenObject()
///     video.size = .init(width: 320, height: 180)
///     try await mixer.screen.addChild(video)
///     await stream.addOutput(video)
/// }
/// ```
public final class StreamScreenObject: ScreenObject, ChromaKeyProcessable {
    /// The optional color to remove from the image during composition.
    public var chromaKeyColor: CGColor?

    /// The video is displayed within a player layer’s bounds.
    public var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet {
            guard videoGravity != oldValue else {
                return
            }
            invalidateLayout()
        }
    }

    private nonisolated let frames = MediaQueue<CMSampleBuffer>.preview()
    private var sampleBuffer: CMSampleBuffer? {
        didSet {
            guard sampleBuffer != oldValue else {
                return
            }
            if sampleBuffer == nil {
                return
            }
            invalidateLayout()
        }
    }

    override var blendMode: ScreenObject.BlendMode {
        if 0.0 < cornerRadius || chromaKeyColor != nil {
            return .alpha
        }
        return .normal
    }

    /// Creates a stream video object and starts receiving frames on the screen actor.
    /// - Parameter id: A unique scene identifier. Pass `nil` to generate one.
    override public init(id: String? = nil) {
        super.init(id: id)
        frames.startIsolated { [weak self] video in
            self?.sampleBuffer = video
        }
    }

    override public func makeBounds(_ size: CGSize) -> CGRect {
        guard parent != nil, let image = sampleBuffer?.formatDescription?.dimensions.size else {
            return super.makeBounds(size)
        }
        let bounds = super.makeBounds(size)
        switch videoGravity {
        case .resizeAspect:
            let scale = min(bounds.size.width / image.width, bounds.size.height / image.height)
            let scaleSize = CGSize(width: image.width * scale, height: image.height * scale)
            return super.makeBounds(scaleSize)
        case .resizeAspectFill:
            return bounds
        default:
            return bounds
        }
    }

    override public func makeImage(_ renderer: some ScreenRenderer) -> CIImage? {
        guard let sampleBuffer, let pixelBuffer = sampleBuffer.imageBuffer else {
            return nil
        }
        return CIImage(cvPixelBuffer: pixelBuffer).transformed(by: videoGravity.scale(
            bounds.size,
            image: pixelBuffer.size
        ))
    }
}

extension StreamScreenObject: StreamOutput {
    // MARK: StreamOutput
    /// Ignores audio from the stream.
    nonisolated public func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
    }

    /// Queues a read-only video frame for the next screen update.
    nonisolated public func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
        frames.append(video)
    }
}
