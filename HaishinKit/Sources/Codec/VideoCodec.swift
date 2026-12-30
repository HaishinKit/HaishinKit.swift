import AVFoundation

/// Receives owned samples serially, possibly on a native callback thread.
/// Return promptly and do not submit new input to the codec from this callback.
protocol VideoCodecDelegate: AnyObject, Sendable {
    func videoCodec(didOutput sampleBuffer: CMSampleBuffer)
}

/// Selects a strategy and owns its output measurements on the stream's serial executor.
final class VideoCodec {
    private let legacy = VideoToolboxCodec()
    private var strategy: (any VideoCodecConvertible)?
    private var decodingCodec: VideoCodecType?
    private var running = false
    private var frameRateController = VideoFrameRateController()
    private let outputContext = VideoCodecOutputContext()
    private var currentOutput: VideoCodecOutputHandler?
    private var nextGeneration: Int64 = 0
    private(set) var settings: VideoCodecSettings = .default

    weak var delegate: (any VideoCodecDelegate)? {
        didSet {
            if oldValue !== delegate {
                resetOutputContext()
            }
        }
    }

    /// Atomic counters for the active encoding context; nil before input, during decoding, or after stop.
    var encodingStatistics: VideoCodecOutputStatistics? { outputContext.snapshot }
    /// Compressed sample bytes emitted by the active context, before muxing/network submission.
    var totalBytes: Int64? { encodingStatistics?.totalBytes }
    /// Number of nonempty compressed video sample buffers emitted by the active context.
    var totalOutputBuffers: Int64? { encodingStatistics?.totalOutputBuffers }

    deinit {
        outputContext.invalidate()
        strategy?.invalidate()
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
                frameRateController = .init()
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
        self.settings = settings
    }

    func append(_ sample: CMSampleBuffer) {
        guard running, let delegate else { return }
        do {
            if sample.formatDescription?.isCompressed == true {
                guard let format = sample.formatDescription else { throw VideoCodecError.invalidInput }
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
                try strategy?.convert(sample, output: outputHandler(for: .decode, delegate))
            } else if settings.codec != nil {
                if strategy == nil || decodingCodec != nil { try configure(settings) }
                guard let strategy else { throw VideoCodecError.notRegistered }
                let time = sample.presentationTimeStamp
                // Unthrottled registered codecs own their timestamp validation.
                if settings.frameInterval > 0,
                   !frameRateController.shouldEncode(time, minimumInterval: settings.frameInterval) { return }
                let output = outputHandler(for: .encode, delegate)
                let generation = nextGeneration
                try strategy.convert(sample, output: output)
                // A synchronous callback may have stopped or replaced the encoder.
                if currentOutput != nil, generation == nextGeneration {
                    frameRateController.didSubmit(time)
                }
            } else {
                if decodingCodec != nil {
                    resetOutputContext()
                    strategy?.invalidate(); strategy = nil; decodingCodec = nil
                }
                legacy.startRunning()
                legacy.setOutput(outputHandler(for: .encode, delegate))
                legacy.append(sample)
            }
        } catch { logger.warn("Video codec conversion failed:", error) }
    }

    func startRunning() { guard !running else { return }; running = true }
    func stopRunning() {
        guard running else { return }
        running = false
        resetOutputContext()
        strategy?.invalidate()
        strategy = nil
        decodingCodec = nil
        frameRateController = .init()
        legacy.stopRunning()
    }

    private func outputHandler(for operation: VideoCodecOperation, _ delegate: any VideoCodecDelegate) -> VideoCodecOutputHandler {
        if let currentOutput { return currentOutput }
        nextGeneration += 1
        let handler = outputContext.makeHandler(generation: nextGeneration, operation: operation, delegate: delegate)
        currentOutput = handler
        return handler
    }

    private func resetOutputContext() {
        outputContext.invalidate()
        currentOutput = nil
    }
}
