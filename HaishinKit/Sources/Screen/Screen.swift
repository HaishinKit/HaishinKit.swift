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
    var hasPendingMainInput: Bool {
        pendingCapture?.track == videoTrackScreenObject.track
    }
    private(set) var root: ScreenObjectContainer = .init()
    private var outputFormat: CMFormatDescription?
    private let pixelBufferPool = PixelBufferPool()
    let renderQueue = DispatchQueue(label: "com.haishinkit.screen.render", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var renderGeneration: UInt64 = 0
    private var isRendering = false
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
        renderGeneration &+= 1
        outputFormat = nil
        try? pixelBufferPool.setAttributes(dynamicRangeMode.makePixelBufferAttributes(size))
    }

    func makeSampleBuffer(presentationTimeStamp: CMTime, duration: CMTime) async -> CMSampleBuffer? {
        guard !isRendering, !Task.isCancelled else { return nil }
        // Consume this capture before suspending. Input for the next layout can
        // arrive while Core Image is still rendering the current frame.
        let capture = pendingCapture
        pendingCapture = nil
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
        guard let sampleBuffer else { return nil }
        return await render(sampleBuffer, capture: capture)
    }

    func render(_ sampleBuffer: CMSampleBuffer, capture: (track: UInt8, time: CMTime)? = nil) async -> CMSampleBuffer? {
        guard !isRendering, !Task.isCancelled, let pixelBuffer = sampleBuffer.imageBuffer else { return nil }
        isRendering = true
        defer { isRendering = false }
        let generation = renderGeneration
        let track = videoTrackScreenObject.track
        let renderer = self.renderer
        renderer.videoCapture = capture?.track == track ? capture : nil
        renderer.presentationTimeStamp = sampleBuffer.presentationTimeStamp
        renderer.setTarget(pixelBuffer)
        if let dimensions = sampleBuffer.formatDescription?.dimensions {
            root.size = dimensions.size
        }
        delegate?.screen(self, willLayout: sampleBuffer.presentationTimeStamp)
        root.layout(renderer)
        root.draw(renderer)
        renderer.videoCapture = nil
        guard await renderer.render(to: pixelBuffer, on: renderQueue),
              !Task.isCancelled, generation == renderGeneration, track == videoTrackScreenObject.track else {
            return nil
        }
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
        renderGeneration &+= 1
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
