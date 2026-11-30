import CoreMedia
import Foundation

final actor MediaLink {
    static let capacity = 90
    static let duration: TimeInterval = 0.0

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
    private var duration: TimeInterval = MediaLink.duration
    private var presentationTimeStampOrigin: CMTime = .invalid
    private var decodedEpoch: Int64?
    private var minimumDecodedEpoch: Int64 = 0
    private var audioClockOffset: TimeInterval = 0
    private var needsAudioRebase = false
    private lazy var displayLink = DisplayLinkChoreographer()
    private weak var audioPlayer: AudioPlayerNode?

    init() {
        do {
            storage = try .init(capacity: Self.capacity, handlers: .outputPTSSortedSampleBuffers)
        } catch {
            logger.error(error)
        }
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        guard isRunning else {
            return
        }
        if let epoch = VideoPlaybackTimeline.decoded(of: sampleBuffer) {
            guard epoch >= minimumDecodedEpoch, decodedEpoch.map({ epoch >= $0 }) ?? true else { return }
            if let previous = decodedEpoch, previous != epoch {
                try? storage?.reset()
                duration = 0
                presentationTimeStampOrigin = .invalid
                audioClockOffset = 0
                needsAudioRebase = true
            }
            decodedEpoch = epoch
        }
        if presentationTimeStampOrigin == .invalid {
            presentationTimeStampOrigin = sampleBuffer.presentationTimeStamp
        }
        do {
            try storage?.enqueue(sampleBuffer)
        } catch {
            logger.error(error)
        }
    }

    func setAudioPlayer(_ audioPlayer: AudioPlayerNode?) {
        self.audioPlayer = audioPlayer
        audioClockOffset = 0
        needsAudioRebase = false
    }

    private func getCurrentTime(_ timestamp: TimeInterval) async -> TimeInterval? {
        // The video-only clock is relative to the first decoded frame. Startup
        // time must not make later B frames overdue before their references arrive.
        guard audioPlayer != nil || presentationTimeStampOrigin.isValid else { return 0 }
        let epoch = decodedEpoch
        let audioTime = await audioPlayer?.currentTime
        guard isRunning, epoch == decodedEpoch else { return nil }
        var current = duration
        if let audioTime {
            if needsAudioRebase {
                audioClockOffset = audioTime - duration
                needsAudioRebase = false
            }
            current = audioTime - audioClockOffset
        }
        duration += timestamp
        return current
    }

    // One display tick, kept separate from the platform display-link driver.
    func advanceFrame(_ elapsed: TimeInterval) async {
        guard isRunning, let storage else { return }
        let epoch = decodedEpoch
        guard let currentTime = await getCurrentTime(elapsed), epoch == decodedEpoch, isRunning else { return }
        var frameCount = 0
        while !storage.isEmpty {
            guard let first = storage.head else { break }
            if first.presentationTimeStamp.seconds - presentationTimeStampOrigin.seconds <= currentTime {
                continutation?.yield(first)
                frameCount += 1
                _ = storage.dequeue()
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
        duration = 0.0
        displayLink.startRunning()
        Task {
            for await currentTime in displayLink.updateFrames {
                await advanceFrame(currentTime.targetTimestamp - currentTime.timestamp)
            }
        }
    }

    func stopRunning() {
        guard isRunning else {
            return
        }
        continutation = nil
        displayLink.stopRunning()
        presentationTimeStampOrigin = .invalid
        if let epoch = decodedEpoch { minimumDecodedEpoch = epoch + 1 }
        decodedEpoch = nil
        audioClockOffset = 0
        needsAudioRebase = false
        try? storage?.reset()
        isRunning = false
    }
}
