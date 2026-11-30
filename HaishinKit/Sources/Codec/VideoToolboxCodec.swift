import AVFoundation
import CoreFoundation
import VideoToolbox
#if canImport(UIKit)
import UIKit
#endif

final class VideoToolboxCodec {
    private var registeredCodec: VideoCodecType?
    private var registeredOperation: VideoCodecOperation?
    init() {}
    deinit { session?.invalidate() }

    static let frameInterval: Double = 0.0

    private let pendingLifecycleInvalidation = PendingVideoToolboxInvalidation()
    private var applyingRegisteredConfiguration = false
    var usesStrictConfiguration: Bool { registeredOperation != nil }

    var settings: VideoCodecSettings = .default {
        didSet {
            guard !applyingRegisteredConfiguration else { return }
            let invalidateSession = settings.invalidateSession(oldValue)
            if invalidateSession {
                self.invalidateSession = invalidateSession
            } else {
                settings.apply(self, rhs: oldValue)
            }
        }
    }
    var passthrough = true
    var outputStream: AsyncStream<CMSampleBuffer> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }
    var frameInterval = VideoToolboxCodec.frameInterval
    private var startedAt: CMTime = .zero
    private var externalOutput: VideoCodecOutputHandler?
    private var reorderBuffer: VideoFrameReorderBuffer?
    private var decoderOutput: VideoCodecOutputHandler?
    private var continuation: AsyncStream<CMSampleBuffer>.Continuation?
    private var invalidateSession = true
    private var presentationTimeStamp: CMTime = .zero
    private(set) var isRunning = false
    private(set) var inputFormat: CMFormatDescription? {
        didSet {
            guard inputFormat != oldValue else {
                return
            }
            invalidateSession = true
            outputFormat = nil
        }
    }
    private(set) var session: (any VTSessionConvertible)? {
        didSet {
            oldValue?.invalidate()
            invalidateSession = false
        }
    }
    private(set) var outputFormat: CMFormatDescription?

    func setOutput(_ output: @escaping VideoCodecOutputHandler) { externalOutput = output }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard isRunning else {
            return
        }
        do {
            guard let output = currentOutput else {
                return
            }
            try prepareSession(sampleBuffer)
            guard let session else { return }
            if sampleBuffer.formatDescription?.isCompressed == true {
                try decode(sampleBuffer, session: session, output: output)
            } else {
                if useFrame(sampleBuffer.presentationTimeStamp) {
                    try session.convert(sampleBuffer, output: output)
                    presentationTimeStamp = sampleBuffer.presentationTimeStamp
                }
            }
        } catch {
            logger.warn(error)
        }
    }

    private var currentOutput: VideoCodecOutputHandler? {
        if let externalOutput { return externalOutput }
        guard let continuation else { return nil }
        return { continuation.yield($0) }
    }

    private func prepareSession(_ sample: CMSampleBuffer) throws {
        inputFormat = sample.formatDescription
        guard invalidateSession else { return }
        // A format change drains the previous format in presentation order.
        if reorderBuffer != nil { try drainDecoder() }
        let decoding = sample.formatDescription?.isCompressed == true
        session = try (decoding ? VTSessionMode.decompression : .compression).makeSession(self)
        reorderBuffer?.invalidate()
        reorderBuffer = decoding ? try VideoFrameReorderBuffer(depth: inputFormat.map(VideoReorderDepth.value) ?? 16) : nil
        decoderOutput = nil
    }

    private func decode(_ sample: CMSampleBuffer, session: any VTSessionConvertible, output: @escaping VideoCodecOutputHandler) throws {
        decoderOutput = output
        guard let reorderBuffer, reorderBuffer.depth > 0 else {
            try session.convertForPresentation(sample, output: output)
            return
        }
        let receiver: VideoCodecOutputHandler = { frame in
            do { for ready in try reorderBuffer.append(frame) { output(ready) } }
            catch { logger.error("Decoded video could not enter the presentation reorder queue:", error) }
        }
        // The SPS bound applies to decode order, not arbitrarily delayed
        // asynchronous completions. A zero bound adds no reorder buffering.
        try session.convertForPresentation(sample, output: receiver)
    }

    private func drainDecoder() throws {
        let status = session?.completeFrames() ?? noErr
        guard status == noErr else { throw VTSessionError.failedToConvert(status: status) }
        if let reorderBuffer, let decoderOutput {
            for frame in reorderBuffer.finish() { decoderOutput(frame) }
        }
    }

    func makeImageBufferAttributes(_ mode: VTSessionMode) -> [NSString: AnyObject]? {
        switch mode {
        case .compression:
            var attributes: [NSString: AnyObject] = [:]
            if let inputFormat {
                // Specify the pixel format of the uncompressed video.
                attributes[kCVPixelBufferPixelFormatTypeKey] = inputFormat.mediaSubType.rawValue as CFNumber
            }
            return attributes.isEmpty ? nil : attributes
        case .decompression:
            var attributes: [NSString: AnyObject] = [
                kCVPixelBufferIOSurfacePropertiesKey: NSDictionary(),
                kCVPixelBufferMetalCompatibilityKey: kCFBooleanTrue
            ]
            if inputFormat?.isHDR == true {
                attributes[kCVPixelBufferPixelFormatTypeKey] = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange as CFNumber
            }
            return attributes
        }
    }

    func makeCompressionOptions() -> Set<VTSessionOption> {
        var options = settings.makeOptions()
        // Preserve the source colorimetry in the encoded bitstream and format description.
        for (extensionKey, optionKey) in [
            (kCMFormatDescriptionExtension_ColorPrimaries, VTSessionOptionKey.colorPrimaries),
            (kCMFormatDescriptionExtension_TransferFunction, VTSessionOptionKey.transferFunction),
            (kCMFormatDescriptionExtension_YCbCrMatrix, VTSessionOptionKey.YCbCrMatrix)
        ] {
            if let inputFormat, let value = CMFormatDescriptionGetExtension(inputFormat, extensionKey: extensionKey) {
                options.insert(.init(key: optionKey, value: value))
            }
        }
        return options
    }

    private func useFrame(_ presentationTimeStamp: CMTime) -> Bool {
        guard startedAt <= presentationTimeStamp else {
            return false
        }
        guard self.presentationTimeStamp < presentationTimeStamp else {
            return false
        }
        guard Self.frameInterval < frameInterval else {
            return true
        }
        return frameInterval <= presentationTimeStamp.seconds - self.presentationTimeStamp.seconds
    }

    /// Registered-mode notifications only touch synchronized pending state. Its operation is immutable after init.
    /// Legacy notification behavior is retained for a separate existing-bug change.
    func requestSessionRecreation() {
        if usesStrictConfiguration { pendingLifecycleInvalidation.request() }
        else { invalidateSession = true }
    }

    private func consumeLifecycleInvalidation() {
        if usesStrictConfiguration, pendingLifecycleInvalidation.consume() { invalidateSession = true }
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    @objc
    private func applicationWillEnterForeground(_ notification: Notification) {
        requestSessionRecreation()
    }

    @objc
    private func didAudioSessionInterruption(_ notification: Notification) {
        guard
            let userInfo: [AnyHashable: Any] = notification.userInfo,
            let value: NSNumber = userInfo[AVAudioSessionInterruptionTypeKey] as? NSNumber,
            let type = AVAudioSession.InterruptionType(rawValue: value.uintValue) else {
            return
        }
        switch type {
        case .ended:
            requestSessionRecreation()
        default:
            break
        }
    }
    #endif
}

extension VideoToolboxCodec: Runner {
    // MARK: Running
    func startRunning() {
        guard !isRunning else {
            return
        }
        #if os(iOS) || os(tvOS) || os(visionOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.didAudioSessionInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(self.applicationWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        #endif
        startedAt = passthrough ? .zero : CMClockGetTime(CMClockGetHostTimeClock())
        isRunning = true
    }

    func stopRunning() {
        guard isRunning else {
            return
        }
        isRunning = false
        reorderBuffer?.invalidate()
        reorderBuffer = nil
        decoderOutput = nil
        session = nil
        invalidateSession = true
        inputFormat = nil
        outputFormat = nil
        presentationTimeStamp = .zero
        externalOutput = nil
        continuation?.finish()
        startedAt = .zero
        #if os(iOS) || os(tvOS) || os(visionOS)
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)
        #endif
    }
}

extension VideoToolboxCodec: VideoCodecConvertible {
    convenience init(codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration, initialSession: (any VTSessionConvertible)? = nil) throws {
        self.init()
        registeredCodec = codec
        registeredOperation = operation
        if operation == .encode { try update(configuration) }
        if let initialSession { session = initialSession; invalidateSession = false }
    }

    func update(_ configuration: VideoCodecConfiguration) throws {
        consumeLifecycleInvalidation()
        guard registeredOperation == .encode else { throw VideoCodecError.invalidState }
        let size = configuration.videoSize
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 2, size.height >= 2, size.width <= 65535, size.height <= 65535,
              size.width.rounded() == size.width, size.height.rounded() == size.height,
              size.width * size.height <= 16_777_216, configuration.bitRate > 0,
              configuration.expectedFrameRate.isFinite, configuration.expectedFrameRate >= 0.001,
              configuration.expectedFrameRate <= 1_000_000,
              configuration.maxKeyFrameIntervalDuration > 0, configuration.maxKeyFrameIntervalDuration <= 3600 else {
            throw VideoCodecError.invalidConfiguration
        }
        var next = settings
        next.scalingMode = configuration.scalingMode
        next.videoSize = size
        next.bitRate = configuration.bitRate
        next.expectedFrameRate = configuration.expectedFrameRate
        next.maxKeyFrameIntervalDuration = configuration.maxKeyFrameIntervalDuration
        next.profileLevel = registeredCodec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel as String : kVTProfileLevel_H264_Baseline_AutoLevel as String
        switch configuration.bitRateMode {
        case .average: next.bitRateMode = .average
        case .constant:
            guard #available(iOS 16, tvOS 16, macOS 13, *) else { throw VideoCodecError.invalidConfiguration }
            next.bitRateMode = .constant
        }
        let requiresRecreation = next.invalidateSession(settings)
        if let session, !invalidateSession, !requiresRecreation {
            var options: Set<VTSessionOption> = []
            if next.bitRate != settings.bitRate {
                options.insert(.init(key: next.bitRateMode.key, value: NSNumber(value: next.bitRate)))
                if let limits = next.makeOptions().first(where: { $0.key == .dataRateLimits }) { options.insert(limits) }
            }
            if next.expectedFrameRate != settings.expectedFrameRate {
                options.insert(.init(key: .expectedFrameRate, value: NSNumber(value: configuration.expectedFrameRate)))
            }
            if !options.isEmpty {
                let status = session.setOptions(options)
                guard status == noErr else {
                    // A batch can partially apply. Discard it and rebuild from the last accepted settings.
                    self.session = nil
                    invalidateSession = true
                    throw VTSessionError.failedToPrepare(status: status)
                }
            }
        }
        applyingRegisteredConfiguration = true
        settings = next
        applyingRegisteredConfiguration = false
        invalidateSession = invalidateSession || requiresRecreation
        frameInterval = next.frameInterval
    }

    func convert(_ sampleBuffer: CMSampleBuffer, output: @escaping VideoCodecOutputHandler) throws {
        consumeLifecycleInvalidation()
        guard let registeredCodec, let registeredOperation, let format = sampleBuffer.formatDescription,
              format.mediaType == .video else { throw VideoCodecError.invalidInput }
        if registeredOperation == .decode {
            guard sampleBuffer.imageBuffer == nil, format.mediaSubType.rawValue == registeredCodec.rawValue else { throw VideoCodecError.invalidInput }
        } else if sampleBuffer.imageBuffer == nil || format.isHDR { throw VideoCodecError.invalidInput }
        if !isRunning { startRunning() }
        try prepareSession(sampleBuffer)
        guard let session else { throw VideoCodecError.invalidState }
        if registeredOperation == .decode {
            try decode(sampleBuffer, session: session, output: output)
        } else { try session.convert(sampleBuffer, output: output) }
    }

    func finish(output: VideoCodecOutputHandler) throws {
        try drainDecoder()
    }

    func invalidate() { stopRunning() }
}
