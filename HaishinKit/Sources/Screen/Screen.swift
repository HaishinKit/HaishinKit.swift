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
    private(set) var videoTrackScreenObject = VideoScreenObject()
    private var videoModeGeneration: UInt64?
    private var pendingCapture: (track: UInt8, time: CMTime)?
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

    func append(_ track: UInt8, buffer: CMSampleBuffer, isMainTrack: Bool = false) {
        // Only the next layout may use this track's exact input time for selection.
        if isMainTrack, buffer.presentationTimeStamp.isNumeric {
            pendingCapture = (track, buffer.presentationTimeStamp)
        }
        let screens: [VideoScreenObject] = root.getScreenObjects()
        for screen in screens where screen.track == track {
            screen.enqueue(buffer)
        }
    }

    private func updatePixelBufferPool() {
        outputFormat = nil
        try? pixelBufferPool.setAttributes(dynamicRangeMode.makePixelBufferAttributes(size))
    }

    func makeSampleBuffer(presentationTimeStamp: CMTime, duration: CMTime) -> CMSampleBuffer? {
        defer { pendingCapture = nil }
        guard self.presentationTimeStamp <= presentationTimeStamp else {
            return nil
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
        self.presentationTimeStamp = presentationTimeStamp
        var timingInfo = CMSampleTimingInfo(
            duration: duration,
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
            renderer.videoCapture = pendingCapture?.track == videoTrackScreenObject.track ? pendingCapture : nil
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
        pendingCapture = nil
        presentationTimeStamp = .zero
        let screens: [VideoScreenObject] = root.getScreenObjects()
        for screen in screens {
            screen.reset()
            renderer.removeImages(for: screen)
        }
    }
}
