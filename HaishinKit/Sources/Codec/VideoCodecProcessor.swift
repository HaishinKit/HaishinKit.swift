import AVFoundation

/// Owns a strategy on the stream's serial executor. Legacy settings retain their VT path.
final class VideoCodecProcessor {
    private let legacy = VideoToolboxCodec()
    private var strategy: (any VideoCodec)?
    private var decodingCodec: VideoCodecType?
    private var continuation: AsyncStream<CMSampleBuffer>.Continuation?
    private var running = false
    private var lastPresentationTime: CMTime?
    deinit { strategy?.invalidate() }
    private(set) var settings: VideoCodecSettings = .default
    var outputStream: AsyncStream<CMSampleBuffer> {
        AsyncStream { continuation in self.continuation?.finish(); self.continuation = continuation }
    }

    func configure(_ settings: VideoCodecSettings) throws {
        if let codec = settings.codec {
            let factory = try VideoCodecRegistry.shared.resolve(codec, operation: .encode, identifier: settings.codecFactoryIdentifier)
            let configuration = try settings.codecConfiguration
            if self.settings.codec == codec, self.settings.codecFactoryIdentifier == settings.codecFactoryIdentifier,
               self.settings.videoSize == settings.videoSize,
               self.settings.maxKeyFrameIntervalDuration == settings.maxKeyFrameIntervalDuration,
               self.settings.scalingMode == settings.scalingMode,
               self.settings.bitRateMode == settings.bitRateMode, let strategy {
                try strategy.update(configuration)
            } else {
                let replacement = try factory.make(codec, operation: .encode, configuration: configuration)
                strategy?.invalidate()
                strategy = replacement
                lastPresentationTime = nil
            }
        } else {
            guard settings.codecFactoryIdentifier == nil else { throw VideoCodecError.invalidConfiguration }
            strategy?.invalidate()
            strategy = nil
            legacy.settings = settings
        }
        decodingCodec = nil
        self.settings = settings
    }

    func append(_ sample: CMSampleBuffer) {
        guard running, let output = continuation else { return }
        do {
            if sample.formatDescription?.isCompressed == true {
                guard let format = sample.formatDescription else { throw VideoCodecError.invalidInput }
                let type = VideoCodecType(rawValue: format.mediaSubType.rawValue)
                if decodingCodec != type {
                    let factory = try VideoCodecRegistry.shared.resolve(type, operation: .decode)
                    let replacement = try factory.make(type, operation: .decode, configuration: .init())
                    strategy?.invalidate()
                    strategy = replacement
                    decodingCodec = type
                }
                try strategy?.convert(sample, output: output)
            } else if settings.codec != nil {
                if strategy == nil || decodingCodec != nil { try configure(settings) }
                guard let strategy else { throw VideoCodecError.notRegistered }
                if settings.frameInterval > 0, let lastPresentationTime,
                   sample.presentationTimeStamp.seconds - lastPresentationTime.seconds < settings.frameInterval { return }
                try strategy.convert(sample, output: output)
                lastPresentationTime = sample.presentationTimeStamp
            } else {
                legacy.setOutput(output)
                legacy.append(sample)
            }
        } catch { logger.warn("Video codec conversion failed:", error) }
    }

    func startRunning() { guard !running else { return }; running = true; legacy.startRunning() }
    func stopRunning() {
        guard running else { return }
        running = false
        // Transport teardown cancels buffered media; explicit VideoCodecSession.finish drains output.
        strategy?.invalidate(); strategy = nil; decodingCodec = nil; lastPresentationTime = nil
        legacy.stopRunning()
        continuation?.finish(); continuation = nil
    }
}

extension VideoCodecSettings {
    package var codecConfiguration: VideoCodecConfiguration {
        get throws {
            if bitRateMode != .average {
                guard #available(iOS 16, tvOS 16, macOS 13, *), bitRateMode == .constant else { throw VideoCodecError.invalidConfiguration }
            }
            return .init(videoSize: videoSize, bitRate: bitRate, expectedFrameRate: expectedFrameRate ?? 30,
              maxKeyFrameIntervalDuration: maxKeyFrameIntervalDuration,
              bitRateMode: bitRateMode == .average ? .average : .constant, scalingMode: scalingMode)
        }
    }
}
