import AVFoundation

/// Selects a strategy and owns its output measurements on the stream's serial executor.
final class VideoCodec {
    private let legacy = VideoToolboxCodec()
    private var strategy: (any VideoCodecConvertible)?
    private var decodingCodec: VideoCodecType?
    private var decodeSourceEpoch: Int64?
    private var lastDecodeTime: CMTime?
    private var continuation: AsyncStream<CMSampleBuffer>.Continuation?
    private var running = false
    private var lastPresentationTime: CMTime?
    private var outputContext: VideoCodecOutputContext?
    private var currentOutput: VideoCodecOutputHandler?
    private var nextGeneration: Int64 = 0
    private(set) var settings: VideoCodecSettings = .default

    /// Atomic counters for the active encoding context; nil before input, during decoding, or after stop.
    var encodingStatistics: VideoCodecOutputStatistics? { outputContext?.snapshot }
    /// Compressed sample bytes emitted by the active context, before muxing/network submission.
    var totalBytes: Int64? { encodingStatistics?.totalBytes }
    /// Number of nonempty compressed video sample buffers emitted by the active context.
    var totalOutputBuffers: Int64? { encodingStatistics?.totalOutputBuffers }

    deinit { outputContext?.invalidate(); continuation?.finish(); strategy?.invalidate() }

    var outputStream: AsyncStream<CMSampleBuffer> {
        AsyncStream { continuation in
            self.continuation?.finish()
            self.continuation = continuation
            resetOutputContext()
        }
    }

    func configure(_ settings: VideoCodecSettings) throws {
        if let codec = settings.codec {
            let factory = try VideoCodecRegistry.shared.resolve(codec, operation: .encode, identifier: settings.codecFactoryIdentifier)
            let configuration = try settings.codecConfiguration
            if self.settings.codec == codec, self.settings.codecFactoryIdentifier == settings.codecFactoryIdentifier,
               self.settings.videoSize == settings.videoSize,
               self.settings.maxKeyFrameIntervalDuration == settings.maxKeyFrameIntervalDuration,
               self.settings.scalingMode == settings.scalingMode,
               self.settings.bitRateMode == settings.bitRateMode, decodingCodec == nil, let strategy {
                try strategy.update(configuration)
            } else {
                let replacement = try factory.make(codec, operation: .encode, configuration: configuration)
                resetOutputContext()
                strategy?.invalidate()
                legacy.stopRunning()
                strategy = replacement
                lastPresentationTime = nil
            }
        } else {
            guard settings.codecFactoryIdentifier == nil else { throw VideoCodecError.invalidConfiguration }
            if self.settings.codec != nil || decodingCodec != nil || settings.invalidateSession(self.settings) {
                resetOutputContext()
                legacy.stopRunning()
            }
            strategy?.invalidate()
            strategy = nil
            legacy.settings = settings
        }
        decodingCodec = nil
        decodeSourceEpoch = nil
        lastDecodeTime = nil
        self.settings = settings
    }

    func append(_ sample: CMSampleBuffer) {
        guard running, let continuation else { return }
        do {
            if sample.formatDescription?.isCompressed == true {
                guard let format = sample.formatDescription else { throw VideoCodecError.invalidInput }
                let epoch = VideoPlaybackTimeline.source(of: sample)
                if let epoch, let current = decodeSourceEpoch, epoch < current { return }
                let time = sample.decodeTimeStamp
                let sourceChanged = epoch != nil && decodeSourceEpoch != nil && epoch != decodeSourceEpoch
                let rewound = time.isNumeric && lastDecodeTime.map { $0.isNumeric && time < $0 } == true
                if sourceChanged || rewound {
                    // Cancel only the previous video timeline. Invalidated callback
                    // contexts cannot enqueue old native output into the new one.
                    resetOutputContext()
                    strategy?.invalidate(); strategy = nil; decodingCodec = nil
                }
                decodeSourceEpoch = epoch
                if time.isNumeric { lastDecodeTime = time }
                let type = VideoCodecType(rawValue: format.mediaSubType.rawValue)
                if decodingCodec != type {
                    let factory = try VideoCodecRegistry.shared.resolve(type, operation: .decode, preferBuiltin: true)
                    let replacement = try factory.make(type, operation: .decode, configuration: .init())
                    resetOutputContext()
                    strategy?.invalidate()
                    legacy.stopRunning()
                    strategy = replacement
                    decodingCodec = type
                }
                try strategy?.convert(sample, output: outputHandler(for: .decode, continuation))
            } else if settings.codec != nil {
                if strategy == nil || decodingCodec != nil { try configure(settings) }
                guard let strategy else { throw VideoCodecError.notRegistered }
                if settings.frameInterval > 0, let lastPresentationTime,
                   sample.presentationTimeStamp.seconds - lastPresentationTime.seconds < settings.frameInterval { return }
                try strategy.convert(sample, output: outputHandler(for: .encode, continuation))
                lastPresentationTime = sample.presentationTimeStamp
            } else {
                if decodingCodec != nil {
                    resetOutputContext()
                    strategy?.invalidate(); strategy = nil; decodingCodec = nil
                }
                legacy.startRunning()
                legacy.setOutput(outputHandler(for: .encode, continuation))
                legacy.append(sample)
            }
        } catch { logger.warn("Video codec conversion failed:", error) }
    }

    func startRunning() { guard !running else { return }; running = true }
    func stopRunning() {
        guard running else { return }
        running = false
        resetOutputContext()
        strategy?.invalidate(); strategy = nil; decodingCodec = nil; lastPresentationTime = nil
        decodeSourceEpoch = nil; lastDecodeTime = nil
        legacy.stopRunning()
        continuation?.finish(); continuation = nil
    }

    func finishDecoding(sourceEpoch: Int64) {
        guard running, decodingCodec != nil, decodeSourceEpoch == sourceEpoch, let continuation else { return }
        do { try strategy?.finish(output: outputHandler(for: .decode, continuation)) }
        catch { logger.warn("Video decoder could not drain the completed timeline:", error) }
        strategy?.invalidate(); strategy = nil; decodingCodec = nil
        // Do not invalidate the context until drained output has been enqueued.
    }

    private func outputHandler(for operation: VideoCodecOperation, _ output: AsyncStream<CMSampleBuffer>.Continuation) -> VideoCodecOutputHandler {
        if let currentOutput { return currentOutput }
        nextGeneration += 1
        let counter = VideoCodecOutputContext(generation: nextGeneration, operation: operation)
        outputContext = counter
        let handler: VideoCodecOutputHandler = { sample in
            counter.emit(sample, to: output)
        }
        currentOutput = handler
        return handler
    }

    private func resetOutputContext() {
        outputContext?.invalidate()
        outputContext = nil
        currentOutput = nil
    }
}
