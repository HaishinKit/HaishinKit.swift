import Accelerate
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

final class ScreenRendererByGPU: ScreenRenderer {
    var bounds: CGRect = .init(origin: .zero, size: Screen.size)
    let imageOptions: [CIImageOption: Any]?
    var synchronizationClock: CMClock?
    var presentationTimeStamp: CMTime = .zero
    var videoCapture: (track: UInt8, time: CMTime)?

    let context: CIContext

    var backgroundColor = CGColor(red: 0x00, green: 0x00, blue: 0x00, alpha: 0x00) {
        didSet {
            guard backgroundColor != oldValue else {
                return
            }
            backgroundCIColor = CIColor(cgColor: backgroundColor)
        }
    }

    private var canvas: CIImage = .init()
    private var images: [ScreenObject: CIImage] = [:]
    private var pixelBuffer: CVPixelBuffer?
    private let dynamicRangeMode: DynamicRangeMode
    private var backgroundCIColor = CIColor()
    private var roundedRectangleFactory = RoundedRectangleFactory()

    init(dynamicRangeMode: DynamicRangeMode) {
        self.dynamicRangeMode = dynamicRangeMode
        context = dynamicRangeMode.makeCIContext()
        // HDR scenes can contain SDR and HLG inputs; preserve each source's colorimetry.
        if dynamicRangeMode == .sdr, let colorSpace = dynamicRangeMode.colorSpace {
            imageOptions = [.colorSpace: colorSpace]
        } else {
            imageOptions = nil
        }
    }

    func setTarget(_ pixelBuffer: CVPixelBuffer?) {
        guard let pixelBuffer else {
            return
        }
        self.pixelBuffer = pixelBuffer
        canvas = CIImage(color: backgroundCIColor).cropped(to: bounds)
    }

    func layout(_ screenObject: ScreenObject) {
        guard let image: CIImage = screenObject.makeImage(self) else {
            // Video sources can return nil between frames and should keep their previous image.
            if screenObject is ImageScreenObject {
                images.removeValue(forKey: screenObject)
            }
            return
        }
        if 0 < screenObject.cornerRadius {
            if let mask = roundedRectangleFactory.cornerRadius(screenObject.bounds.size, cornerRadius: screenObject.cornerRadius) {
                images[screenObject] = image.applyingFilter("CIBlendWithAlphaMask", parameters: [
                    "inputMaskImage": mask
                ])
            } else {
                images[screenObject] = image
            }
        } else {
            images[screenObject] = image
        }
    }

    func draw(_ screenObject: ScreenObject) {
        guard let image = images[screenObject] else {
            return
        }
        let origin = screenObject.bounds.origin
        canvas = image
            .transformed(by: .init(translationX: origin.x, y: bounds.maxY - origin.y - screenObject.bounds.height))
            .composited(over: canvas)
    }

    func removeImages(for screenObject: ScreenObject) {
        images.removeValue(forKey: screenObject)
        if let container = screenObject as? ScreenObjectContainer {
            for child in container.children {
                removeImages(for: child)
            }
        }
    }

    // Detach the destination before yielding ScreenActor. The queued job must
    // never read the renderer's mutable canvas or a later frame's target.
    func render(to pixelBuffer: CVPixelBuffer, on queue: DispatchQueue) async -> Bool {
        let matchesTarget = self.pixelBuffer === pixelBuffer
        self.pixelBuffer = nil
        guard matchesTarget else { return false }
        let job = RenderJob(context: context, image: canvas, pixelBuffer: pixelBuffer, colorSpace: dynamicRangeMode.colorSpace)
        let completed = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: job.run())
            }
        }
        if completed {
            dynamicRangeMode.attach(pixelBuffer)
        }
        return completed
    }

    func render() {
        guard let pixelBuffer else {
            return
        }
        context.render(canvas, to: pixelBuffer, bounds: canvas.extent, colorSpace: dynamicRangeMode.colorSpace)
        dynamicRangeMode.attach(pixelBuffer)
    }
}

// CIImage is immutable and CIContext supports concurrent use. The destination
// has a single writer and is not delivered until the render task completes.
private struct RenderJob: @unchecked Sendable {
    let context: CIContext
    let image: CIImage
    let pixelBuffer: CVPixelBuffer
    let colorSpace: CGColorSpace?

    func run() -> Bool {
        let destination = CIRenderDestination(pixelBuffer: pixelBuffer)
        destination.colorSpace = colorSpace
        // Effects can return an infinite extent. Only render the output pixels.
        let bounds = CGRect(origin: .zero, size: pixelBuffer.size)
        do {
            let task = try context.startTask(toRender: image, from: bounds, to: destination, at: .zero)
            _ = try task.waitUntilCompleted()
            return true
        } catch {
            logger.error(error)
            return false
        }
    }
}
