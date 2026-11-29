import CoreGraphics
import Lottie
import QuartzCore

/// Owns Lottie's layer tree exclusively on the main actor.
@MainActor
final class LottieFrameRenderer {
    private let layer: LottieAnimationLayer
    private let animation: LottieAnimation

    init(animation: LottieAnimation, imageProvider: any AnimationImageProvider) {
        self.animation = animation
        layer = LottieAnimationLayer(
            animation: animation,
            imageProvider: imageProvider,
            configuration: .init(renderingEngine: .mainThread)
        )
        // LottieAnimationView normally positions this root composition layer.
        // With no view, place it explicitly in the animation's own coordinate space.
        for sublayer in layer.sublayers ?? [] {
            sublayer.frame = animation.bounds
        }
    }

    func render(time: TimeInterval, size: CGSize) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return nil
        }
        // Limit bitmap allocations while allowing the compositor to scale larger overlays.
        let scale = min(1, 4096 / max(size.width, size.height))
        let width = max(1, Int(ceil(size.width * scale)))
        let height = max(1, Int(ceil(size.height * scale)))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.currentFrame = min(animation.endFrame, animation.startFrame + CGFloat(time * animation.framerate))
        layer.forceDisplayUpdate()

        // Lottie uses top-left coordinates; bitmap contexts use bottom-left coordinates.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let fit = min(CGFloat(width) / animation.size.width, CGFloat(height) / animation.size.height)
        context.translateBy(
            x: (CGFloat(width) - animation.size.width * fit) / 2,
            y: (CGFloat(height) - animation.size.height * fit) / 2
        )
        context.scaleBy(x: fit, y: fit)
        layer.render(in: context)
        return context.makeImage()
    }
}
