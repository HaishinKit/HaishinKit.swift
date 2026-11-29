import AVFoundation

/// Owns a strategy on the stream's serial executor. Legacy settings retain their VT path.
final class VideoCodecProcessor {
    private let legacy = VideoToolboxCodec()
    private var strategy: (any VideoCodec)?
    private var decodingCodec: VideoCodecType?
    private var continuation: AsyncStream<CMSampleBuffer>.Continuation?
    private var running = false
    private(set) var settings: VideoCodecSettings = .default
    var outputStream: AsyncStream<CMSampleBuffer> {
        AsyncStream { continuation in self.continuation?.finish(); self.continuation = continuation }
    }

    func configure(_ settings: VideoCodecSettings) throws {
        if let codec = settings.codec {
            let factory = try VideoCodecRegistry.shared.resolve(codec, operation: .encode, identifier: settings.codecFactoryIdentifier)
            let configuration = settings.codecConfiguration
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
                let type = VideoCodecType(rawValue: sample.formatDescription!.mediaSubType.rawValue)
                if decodingCodec != type {
                    let factory = try VideoCodecRegistry.shared.resolve(type, operation: .decode)
                    let replacement = try factory.make(type, operation: .decode, configuration: .init())
                    strategy?.invalidate()
                    strategy = replacement
                    decodingCodec = type
                }
                try strategy?.convert(sample, output: output)
            } else if let codec = settings.codec {
                if strategy == nil || decodingCodec != nil { try configure(settings) }
                guard let strategy else { throw VideoCodecError.notRegistered }
                _ = codec
                try strategy.convert(sample, output: output)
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
        strategy?.invalidate(); strategy = nil; decodingCodec = nil
        legacy.stopRunning()
        continuation?.finish(); continuation = nil
    }
}

extension VideoCodecSettings {
    package var codecConfiguration: VideoCodecConfiguration {
        .init(videoSize: videoSize, bitRate: bitRate, expectedFrameRate: expectedFrameRate ?? 30,
              maxKeyFrameIntervalDuration: maxKeyFrameIntervalDuration,
              bitRateMode: bitRateMode == .average ? .average : .constant, scalingMode: scalingMode)
    }
}
