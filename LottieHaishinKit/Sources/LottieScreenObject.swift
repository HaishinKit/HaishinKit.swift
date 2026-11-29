import CoreImage
import Foundation
import HaishinKit
import Lottie

/// Composites a Lottie animation over a screen's video.
///
/// Playback follows the screen's presentation timestamps. Rasterization runs on
/// the main actor, with at most one frame in flight. A busy main thread causes
/// the previous image to be reused instead of blocking video composition.
public final class LottieScreenObject: ScreenObject {
    override public class var type: String { "lottie" }

    /// Errors encountered when configuring an animation.
    public enum Error: Swift.Error {
        /// Animation dimensions, frame rate, or frame range are invalid.
        case invalidAnimation
    }

    /// Restarts the animation when playback reaches its end. Defaults to false.
    public var isLooping = false {
        didSet { invalidateAnimationLayout() }
    }

    /// Whether the animation's timeline is advancing.
    public private(set) var isPlaying = false

    /// The most recently requested position, in seconds relative to the animation's start.
    public private(set) var currentTime: TimeInterval = 0

    /// The animation's duration in seconds.
    public private(set) var duration: TimeInterval = 0

    private var animationSize: CGSize = .zero
    private var frameRenderer: LottieFrameRenderer?
    private var image: CIImage?
    private var imageSize: CGSize = .zero
    private var previousTimestamp: TimeInterval?
    private var animationRevision = 0
    private var revision = 0
    private var needsFrame = true
    private var pendingFrame: Task<Void, Never>?

    /// Creates a paused animation at its first frame.
    ///
    /// The image provider is created and used on the main actor. By default,
    /// Lottie loads embedded images and images from the app's main bundle.
    public init(
        animation: LottieAnimation,
        id: String? = nil,
        imageProvider: @MainActor @Sendable () -> any AnimationImageProvider = {
            BundleImageProvider(bundle: .main, searchPath: nil)
        }
    ) async throws {
        super.init(id: id)
        try await setAnimation(animation, imageProvider: imageProvider)
    }

    /// Replaces the animation and resets playback to its first frame, paused.
    /// Pass nil to clear the overlay.
    public func setAnimation(
        _ animation: LottieAnimation?,
        imageProvider: @MainActor @Sendable () -> any AnimationImageProvider = {
            BundleImageProvider(bundle: .main, searchPath: nil)
        }
    ) async throws {
        if let animation {
            guard animation.size.width.isFinite, animation.size.height.isFinite,
                  animation.size.width > 0, animation.size.height > 0,
                  animation.framerate.isFinite, animation.framerate > 0,
                  animation.startFrame.isFinite, animation.endFrame.isFinite,
                  animation.endFrame > animation.startFrame,
                  animation.duration.isFinite, animation.duration > 0 else {
                throw Error.invalidAnimation
            }
        }
        revision += 1
        animationRevision += 1
        let requestedAnimationRevision = animationRevision
        frameRenderer = nil
        image = nil
        imageSize = .zero
        animationSize = animation?.size ?? .zero
        duration = animation?.duration ?? 0
        currentTime = 0
        previousTimestamp = nil
        isPlaying = false
        needsFrame = true
        invalidateAnimationLayout()
        guard let animation else { return }
        let renderer = await MainActor.run {
            LottieFrameRenderer(animation: animation, imageProvider: imageProvider())
        }
        // A later load or clear can supersede this call while it awaits the main actor.
        guard animationRevision == requestedAnimationRevision else { return }
        frameRenderer = renderer
        invalidateAnimationLayout()
    }

    /// Starts or resumes playback. A completed, non-looping animation restarts.
    public func play() {
        guard frameRenderer != nil, !isPlaying else { return }
        if currentTime >= duration {
            currentTime = 0
        }
        isPlaying = true
        previousTimestamp = nil
        invalidateFrame()
    }

    /// Pauses at the most recently requested position.
    public func pause() {
        isPlaying = false
        previousTimestamp = nil
        invalidateFrame()
    }

    /// Stops playback and returns to the first frame.
    public func stop() {
        isPlaying = false
        seek(to: 0)
    }

    /// Moves to a position in seconds, clamped to the animation's duration.
    /// Non-finite values are ignored. Seeking preserves the playback state.
    public func seek(to time: TimeInterval) {
        guard time.isFinite else { return }
        currentTime = min(max(0, time), duration)
        previousTimestamp = nil
        invalidateFrame()
    }

    override public func makeBounds(_ size: CGSize) -> CGRect {
        let resolvedSize = size == .zero ? animationSize : size
        guard resolvedSize != .zero else { return .zero }
        guard parent != nil else { return CGRect(origin: .zero, size: resolvedSize) }
        return super.makeBounds(resolvedSize)
    }

    override public func makeImage(_ renderer: some ScreenRenderer) -> CIImage? {
        let visible = bounds.intersection(renderer.bounds)
        guard !bounds.isEmpty, !visible.isEmpty, bounds.width.isFinite, bounds.height.isFinite else {
            return CIImage()
        }
        advance(to: renderer.presentationTimeStamp.seconds)
        if imageSize != bounds.size {
            needsFrame = true
        }
        requestFrame(size: bounds.size)
        // Return an empty image when cleared so the compositor discards its cached overlay.
        guard let image else { return CIImage() }
        return image
            .transformed(by: .init(scaleX: bounds.width / image.extent.width, y: bounds.height / image.extent.height))
            .cropped(to: CGRect(
                x: visible.minX - bounds.minX,
                y: bounds.maxY - visible.maxY,
                width: visible.width,
                height: visible.height
            ))
    }

    private func invalidateFrame() {
        revision += 1
        needsFrame = true
        invalidateAnimationLayout()
    }

    private func invalidateAnimationLayout() {
        invalidateLayout()
        // Screen always visits its root, but clean nested containers are skipped.
        // Leave the root clean so unrelated top-level objects need not be laid out.
        var container = parent
        while let ancestor = container, ancestor.parent != nil {
            ancestor.invalidateLayout()
            container = ancestor.parent
        }
    }

    private func advance(to timestamp: TimeInterval) {
        guard isPlaying, timestamp.isFinite else { return }
        let oldTime = currentTime
        if let previousTimestamp, timestamp >= previousTimestamp {
            currentTime += timestamp - previousTimestamp
        }
        previousTimestamp = timestamp
        if currentTime >= duration {
            if isLooping {
                currentTime.formTruncatingRemainder(dividingBy: duration)
            } else {
                currentTime = duration
                isPlaying = false
            }
        }
        if oldTime != currentTime {
            needsFrame = true
        }
    }

    private func requestFrame(size: CGSize) {
        guard pendingFrame == nil, let frameRenderer, needsFrame || isPlaying else { return }
        let requestedRevision = revision
        let time = currentTime
        needsFrame = false
        pendingFrame = Task { @ScreenActor [weak self] in
            let cgImage = await frameRenderer.render(time: time, size: size)
            guard let self else { return }
            self.pendingFrame = nil
            if self.revision == requestedRevision {
                self.image = cgImage.map { CIImage(cgImage: $0) }
                self.imageSize = size
            }
            self.invalidateAnimationLayout()
        }
    }

    // Lets integration tests wait for the same asynchronous path used during composition.
    func waitForPendingFrame() async {
        await pendingFrame?.value
    }
}
