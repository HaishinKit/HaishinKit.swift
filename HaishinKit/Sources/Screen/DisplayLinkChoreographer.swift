import Foundation

#if os(macOS)
import CoreVideo

// swiftlint:disable attributes
// CADisplayLink is deprecated, I've given up on making it conform to Sendable.
final class DisplayLink: NSObject, @unchecked Sendable {
    private static let preferredFramesPerSecond = 0

    var isPaused = false {
        didSet {
            guard let displayLink, oldValue != isPaused else {
                return
            }
            if isPaused {
                CVDisplayLinkStop(displayLink)
            } else {
                CVDisplayLinkStart(displayLink)
            }
        }
    }
    var preferredFramesPerSecond = DisplayLink.preferredFramesPerSecond {
        didSet {
            guard preferredFramesPerSecond != oldValue else {
                return
            }
            frameInterval = preferredFramesPerSecond > 0 ? 1.0 / Double(preferredFramesPerSecond) : 0
        }
    }
    private(set) var duration = 0.0
    private(set) var timestamp: CFTimeInterval = 0
    private(set) var targetTimestamp: CFTimeInterval = 0
    private var selector: Selector?
    private var displayLink: CVDisplayLink?
    private var frameInterval = 0.0
    private weak var delegate: NSObject?

    deinit {
        selector = nil
    }

    init(target: NSObject, selector sel: Selector) {
        super.init()
        CVDisplayLinkCreateWithActiveCGDisplays(&displayLink)
        guard let displayLink = displayLink else {
            return
        }
        self.delegate = target
        self.selector = sel
        CVDisplayLinkSetOutputHandler(displayLink) { [weak self] _, inNow, _, _, _ -> CVReturn in
            guard let self else {
                return kCVReturnSuccess
            }
            if frameInterval == 0 || frameInterval <= inNow.pointee.timestamp - self.timestamp {
                self.timestamp = Double(inNow.pointee.timestamp)
                let refreshPeriod = inNow.pointee.videoRefreshPeriod
                let timeScale = inNow.pointee.videoTimeScale
                let interval = refreshPeriod > 0 && timeScale > 0 ? Double(refreshPeriod) / Double(timeScale) : 1.0 / 60.0
                self.targetTimestamp = self.timestamp + (frameInterval > 0 ? frameInterval : interval)
                _ = self.delegate?.perform(self.selector, with: self)
            }
            return kCVReturnSuccess
        }
    }

    func add(to runloop: RunLoop, forMode mode: RunLoop.Mode) {
        guard let displayLink, !isPaused else {
            return
        }
        CVDisplayLinkStart(displayLink)
    }

    func invalidate() {
        guard let displayLink, CVDisplayLinkIsRunning(displayLink) else {
            return
        }
        CVDisplayLinkStop(displayLink)
    }
}

extension CVTimeStamp {
    @inlinable @inline(__always)
    var timestamp: Double {
        Double(self.hostTime) / Double(self.videoTimeScale)
    }
}

// swiftlint:enable attributes

#else
import QuartzCore
typealias DisplayLink = CADisplayLink
#endif

struct DisplayLinkTime {
    let timestamp: TimeInterval
    let targetTimestamp: TimeInterval
    // Sum of preceding display intervals, including updates replaced in the stream.
    var elapsed: TimeInterval = 0
    var previousTargetTimestamp: TimeInterval?
}

final class DisplayLinkChoreographer: NSObject {
    private static let preferredFramesPerSecond = 0

    var updateFrames: AsyncStream<DisplayLinkTime> {
        let frames = AsyncStream<DisplayLinkTime>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let previous = lock.withLock {
            defer {
                continuation = frames.continuation
                elapsed = 0
                previousTargetTimestamp = nil
            }
            return continuation
        }
        previous?.finish()
        return frames.stream
    }
    var preferredFramesPerSecond = DisplayLinkChoreographer.preferredFramesPerSecond {
        didSet {
            guard preferredFramesPerSecond != oldValue else {
                return
            }
            displayLink?.preferredFramesPerSecond = preferredFramesPerSecond
        }
    }
    private(set) var isRunning = false
    // CVDisplayLink can publish from a different thread than the subscriber.
    private let lock = NSLock()
    private var displayLink: DisplayLink?
    private var continuation: AsyncStream<DisplayLinkTime>.Continuation?
    private var elapsed: TimeInterval = 0
    private var previousTargetTimestamp: TimeInterval?

    @objc
    private func update(displayLink: DisplayLink) {
        update(timestamp: displayLink.timestamp, targetTimestamp: displayLink.targetTimestamp, from: displayLink)
    }

    func update(timestamp: TimeInterval, targetTimestamp: TimeInterval, from source: DisplayLink? = nil) {
        lock.withLock {
            // A callback already in flight at stop must not advance the next run.
            guard source === displayLink else { return }
            continuation?.yield(.init(
                timestamp: timestamp,
                targetTimestamp: targetTimestamp,
                elapsed: elapsed,
                previousTargetTimestamp: previousTargetTimestamp
            ))
            previousTargetTimestamp = targetTimestamp
            elapsed += targetTimestamp - timestamp
        }
    }
}

extension DisplayLinkChoreographer: Runner {
    func startRunning() {
        guard !isRunning else {
            return
        }
        let link = DisplayLink(target: self, selector: #selector(self.update(displayLink:)))
        lock.withLock { displayLink = link }
        link.preferredFramesPerSecond = preferredFramesPerSecond
        link.isPaused = false
        link.add(to: .main, forMode: .common)
        isRunning = true
    }

    func stopRunning() {
        guard isRunning else {
            return
        }
        isRunning = false
        let (link, previous) = lock.withLock {
            defer {
                displayLink = nil
                continuation = nil
            }
            return (displayLink, continuation)
        }
        link?.invalidate()
        previous?.finish()
    }
}
