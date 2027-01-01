import CoreMedia
import Dispatch
import Foundation

final actor MediaLink {
    static let capacity = 90

    var dequeue: AsyncStream<CMSampleBuffer> {
        AsyncStream { continutation in
            self.continutation = continutation
        }
    }
    private(set) var isRunning = false
    private var storage: TypedBlockQueue<CMSampleBuffer>?
    private var continutation: AsyncStream<CMSampleBuffer>.Continuation? {
        didSet {
            oldValue?.finish()
        }
    }
    private var bufferTime: TimeInterval = 0
    private var arrivals: [ObjectIdentifier: DispatchTime] = [:]
    private var playbackOrigin: TimeInterval?
    private var presentationTimeStampOrigin: CMTime = .invalid
    private let displayLink: DisplayLinkChoreographer?
    private var displayTask: Task<Void, Never>?
    private weak var audioPlayer: AudioPlayerNode?

    init(displayLink: DisplayLinkChoreographer? = DisplayLinkChoreographer()) {
        self.displayLink = displayLink
        do {
            storage = try .init(capacity: Self.capacity, handlers: .outputPTSSortedSampleBuffers)
        } catch {
            logger.error(error)
        }
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        guard isRunning, !Task.isCancelled, let storage else {
            return
        }
        if presentationTimeStampOrigin == .invalid {
            presentationTimeStampOrigin = sampleBuffer.presentationTimeStamp
        }
        do {
            try storage.enqueue(sampleBuffer)
            if bufferTime > 0 { arrivals[ObjectIdentifier(sampleBuffer)] = .now() }
        } catch {
            logger.error(error)
        }
    }

    func setBufferTime(_ seconds: TimeInterval) {
        bufferTime = seconds
    }

    func setAudioPlayer(_ audioPlayer: AudioPlayerNode?) {
        self.audioPlayer = audioPlayer
    }

    private func getCurrentTime(_ elapsed: TimeInterval) async -> TimeInterval {
        // The video-only clock is relative to the first decoded frame. Startup
        // time must not make later B frames overdue before their references arrive.
        guard audioPlayer != nil || presentationTimeStampOrigin.isValid else { return 0 }
        let origin = playbackOrigin ?? elapsed
        playbackOrigin = origin
        if let time = await audioPlayer?.currentTime { return time }
        return elapsed - origin - bufferTime
    }

    // One display tick, kept separate from the platform display-link driver.
    func advanceFrame(at elapsed: TimeInterval) async {
        guard isRunning, !Task.isCancelled, let storage else { return }
        let currentTime = await getCurrentTime(elapsed)
        guard isRunning, !Task.isCancelled else { return }
        var frameCount = 0
        while !storage.isEmpty {
            guard let first = storage.head else { break }
            if bufferTime > 0, let arrival = arrivals[ObjectIdentifier(first)],
               Double(DispatchTime.now().uptimeNanoseconds - arrival.uptimeNanoseconds) / 1_000_000_000 < bufferTime { break }
            if first.presentationTimeStamp.seconds - presentationTimeStampOrigin.seconds <= currentTime {
                continutation?.yield(first)
                frameCount += 1
                _ = storage.dequeue()
                arrivals[ObjectIdentifier(first)] = nil
            } else {
                if 2 < frameCount { logger.info("Multiple video frames delivered in one display tick: \(frameCount).") }
                break
            }
        }
    }
}

extension MediaLink: AsyncRunner {
    // MARK: AsyncRunner
    func startRunning() {
        guard !isRunning else {
            return
        }
        isRunning = true
        playbackOrigin = nil
        guard let displayLink else { return }
        let frames = displayLink.updateFrames
        displayLink.startRunning()
        displayTask = Task { [weak self] in
            for await frame in frames {
                guard let self, !Task.isCancelled else { return }
                await self.advanceFrame(at: frame.elapsed)
            }
        }
    }

    func stopRunning() {
        guard isRunning else {
            return
        }
        continutation = nil
        displayTask?.cancel()
        displayTask = nil
        displayLink?.stopRunning()
        presentationTimeStampOrigin = .invalid
        try? storage?.reset()
        arrivals.removeAll(keepingCapacity: true)
        isRunning = false
    }
}
