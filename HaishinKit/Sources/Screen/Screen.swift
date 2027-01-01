import AVFoundation
import Foundation

#if canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
import UIKit
#endif

/// An interface a screen uses to inform its delegate.
public protocol ScreenDelegate: AnyObject {
    /// Tells the receiver to screen object layout phase.
    func screen(_ screen: Screen, willLayout time: CMTime)
}

/// An object that manages offscreen rendering a foundation.
public final class Screen: ScreenObjectContainerConvertible {
    /// The default screen size.
    public static let size = CGSize(width: 1280, height: 720)

    private static let lockFlags = CVPixelBufferLockFlags(rawValue: 0)
    private static let preferredTimescale: CMTimeScale = 1000000000

    /// The total of child counts.
    public var childCounts: Int {
        return root.childCounts
    }

    /// Specifies the delegate object.
    public weak var delegate: (any ScreenDelegate)?

    /// Specifies the video size to use when output a video.
    public var size: CGSize = Screen.size {
        didSet {
            guard size != oldValue else {
                return
            }
            renderer.bounds = .init(origin: .zero, size: size)
            updatePixelBufferPool()
        }
    }

    #if os(macOS)
    /// Specifies the background color.
    public var backgroundColor: CGColor = NSColor.black.cgColor {
        didSet {
            guard backgroundColor != oldValue else {
                return
            }
            renderer.backgroundColor = backgroundColor
        }
    }
    #else
    /// Specifies the background color.
    public var backgroundColor: CGColor = UIColor.black.cgColor {
        didSet {
            guard backgroundColor != oldValue else {
                return
            }
            renderer.backgroundColor = backgroundColor
        }
    }
    #endif

    var synchronizationClock: CMClock? {
        get {
            return renderer.synchronizationClock
        }
        set {
            if renderer.synchronizationClock !== newValue {
                pendingCapture = nil
            }
            renderer.synchronizationClock = newValue
        }
    }
    var dynamicRangeMode: DynamicRangeMode = .sdr {
        didSet {
            guard dynamicRangeMode != oldValue else {
                return
            }
            renderer = ScreenRendererByGPU(dynamicRangeMode: dynamicRangeMode)
            updatePixelBufferPool()
        }
    }
    private(set) var renderer = ScreenRendererByGPU(dynamicRangeMode: .sdr) {
        didSet {
            renderer.bounds = oldValue.bounds
            renderer.backgroundColor = oldValue.backgroundColor
            renderer.synchronizationClock = oldValue.synchronizationClock
            // A new renderer has no cached images, including those in nested containers.
            root.invalidateLayout()
            let objects: [ScreenObject] = root.getScreenObjects()
            objects.forEach { $0.invalidateLayout() }
        }
    }
    private(set) var targetTimestamp: TimeInterval = 0.0
    private(set) var videoTrackScreenObject = VideoScreenObject()
    private var videoModeGeneration: UInt64?
    private var videoCaptureLatency: TimeInterval = 0.0
    private var pendingCapture: (track: UInt8, time: CMTime, hostTime: TimeInterval)?
    private(set) var root: ScreenObjectContainer = .init()
    private var outputFormat: CMFormatDescription?
    private let pixelBufferPool = PixelBufferPool()
    private var presentationTimeStamp: CMTime = .zero

    /// Creates a screen object.
    public init() {
        try? addChild(videoTrackScreenObject)
        updatePixelBufferPool()
    }

    /// Adds the specified screen object as a child of the current screen object container.
    public func addChild(_ child: ScreenObject?) throws {
        try root.addChild(child)
    }

    /// Removes the specified screen object as a child of the current screen object container.
    public func removeChild(_ child: ScreenObject?) {
        guard let child, child.parent === root else { return }
        root.removeChild(child)
        renderer.removeImages(for: child)
    }

    /// Registers a video effect.
    public func registerVideoEffect(_ effect: some VideoEffect) -> Bool {
        return videoTrackScreenObject.registerVideoEffect(effect)
    }

    /// Unregisters a video effect.
    public func unregisterVideoEffect(_ effect: some VideoEffect) -> Bool {
        return videoTrackScreenObject.unregisterVideoEffect(effect)
    }

    public func findById(_ id: String) -> ScreenObject? {
        return root.findById(id)
    }

    func append(_ track: UInt8, buffer: CMSampleBuffer) {
        let screens: [VideoScreenObject] = root.getScreenObjects()
        for screen in screens where screen.track == track {
            screen.enqueue(buffer)
        }
    }

    private func updatePixelBufferPool() {
        outputFormat = nil
        try? pixelBufferPool.setAttributes(dynamicRangeMode.makePixelBufferAttributes(size))
    }

    func makeSampleBuffer(_ updateFrame: DisplayLinkTime) -> CMSampleBuffer? {
        defer {
            targetTimestamp = updateFrame.targetTimestamp
            pendingCapture = nil
        }
        if let pendingCapture {
            // The preceding display tick may have been replaced before layout.
            // Using the last rendered target would add the skipped time to the PTS.
            let target = updateFrame.previousTargetTimestamp ?? targetTimestamp
            videoCaptureLatency = ceil((target - pendingCapture.hostTime) * 10000) / 10000
        }
        guard let pixelBuffer = try? pixelBufferPool.makePixelBuffer() else {
            return nil
        }
        dynamicRangeMode.attach(pixelBuffer)
        if outputFormat == nil {
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescriptionOut: &outputFormat
            )
        }
        guard let outputFormat else {
            return nil
        }
        if let dictionary = CVBufferCopyAttachments(pixelBuffer, .shouldNotPropagate) {
            CVBufferSetAttachments(pixelBuffer, dictionary, .shouldPropagate)
        }
        let presentationTimeStamp = CMTime(seconds: updateFrame.timestamp - videoCaptureLatency, preferredTimescale: Self.preferredTimescale)
        guard self.presentationTimeStamp <= presentationTimeStamp else {
            return nil
        }
        self.presentationTimeStamp = presentationTimeStamp
        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(seconds: updateFrame.targetTimestamp - updateFrame.timestamp, preferredTimescale: Self.preferredTimescale),
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: outputFormat,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        ) == noErr else {
            return nil
        }
        if let sampleBuffer {
            renderer.videoCapture = pendingCapture.map { ($0.track, $0.time) }
            defer { renderer.videoCapture = nil }
            return render(sampleBuffer)
        } else {
            return nil
        }
    }

    func render(_ sampleBuffer: CMSampleBuffer) -> CMSampleBuffer {
        try? sampleBuffer.imageBuffer?.lockBaseAddress(Self.lockFlags)
        defer {
            try? sampleBuffer.imageBuffer?.unlockBaseAddress(Self.lockFlags)
        }
        renderer.presentationTimeStamp = sampleBuffer.presentationTimeStamp
        renderer.setTarget(sampleBuffer.imageBuffer)
        if let dimensions = sampleBuffer.formatDescription?.dimensions {
            root.size = dimensions.size
        }
        delegate?.screen(self, willLayout: sampleBuffer.presentationTimeStamp)
        root.layout(renderer)
        root.draw(renderer)
        renderer.render()
        return sampleBuffer
    }

    func setVideoCaptureLatency(_ presentationTimeStamp: CMTime, track: UInt8 = 0) {
        guard 0 < targetTimestamp, presentationTimeStamp.isNumeric else {
            return
        }
        let hostPresentationTimeStamp = presentationTimeStamp.convertTime(from: synchronizationClock)
        guard hostPresentationTimeStamp.isNumeric else { return }
        // Rounding the latency can put the composite PTS just before this
        // input. Keep its exact capture-clock time for the next layout only.
        pendingCapture = (track, presentationTimeStamp, hostPresentationTimeStamp.seconds)
    }

    // Rendering and the first queued frame can reach ScreenActor in either order.
    // Preserve preloaded frames on first use and reject late work from an old mode.
    func prepareVideo(generation: UInt64) -> Bool {
        if let videoModeGeneration {
            guard generation >= videoModeGeneration else { return false }
            if generation == videoModeGeneration { return true }
            reset()
        }
        videoModeGeneration = generation
        return true
    }

    func reset() {
        videoModeGeneration = nil
        // Capture may resume before the first display tick of the new run.
        targetTimestamp = 0
        videoCaptureLatency = 0
        pendingCapture = nil
        presentationTimeStamp = .zero
        let screens: [VideoScreenObject] = root.getScreenObjects()
        for screen in screens {
            screen.reset()
            renderer.removeImages(for: screen)
        }
    }
}
