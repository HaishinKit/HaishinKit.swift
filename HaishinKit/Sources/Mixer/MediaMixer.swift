@preconcurrency import AVFoundation

#if canImport(UIKit)
import UIKit
#endif

/// Mixes captured and manually supplied audio and video for streaming.
public final actor MediaMixer {
    static let defaultFrameRate: Float64 = 30

    /// The error domain codes.
    public enum Error: Swift.Error {
        /// The mixer failed to failed to attach device.
        case failedToAttach(_ error: any Swift.Error)
        /// The mixer missing a device of track.
        case deviceNotFound
        /// The requested rate cannot be expressed as a positive frame duration.
        case invalidFrameRate
    }

    /// An enumeration defines the capture session mode used for video/audio input.
    public enum CaptureSessionMode: String, Codable, Sendable {
        /// Uses a standard `AVCaptureSession`
        case single
        /// Uses an `AVCaptureMultiCamSession`
        case multi
        /// Does not use a `AVCaptureSession`. Set this when using ReplayKit, as AVCaptureSession is not required.
        case manual

        func makeSession() -> (any CaptureSessionConvertible) {
            switch self {
            case .single:
                let session = CaptureSession()
                session.isMultiCamSessionEnabled = false
                return session
            case .multi:
                let session = CaptureSession()
                session.isMultiCamSessionEnabled = true
                return session
            case .manual:
                return NullCaptureSession()
            }
        }
    }

    /// The offscreen rendering object.
    @ScreenActor
    public private(set) lazy var screen = Screen()

    /// The capture session mode.
    public let captureSessionMode: CaptureSessionMode

    /// Indicates whether the mixer combines multiple audio tracks, such as ReplayKit app and microphone audio.
    ///
    /// The main track drives rendering. When a secondary track has a gap, the mixer pads
    /// at most one second or 16,384 input frames, whichever is longer, per submission.
    /// This bounds the silence queued ahead of the submitted PCM while the main track waits.
    public let isMultiTrackAudioMixingEnabled: Bool

    /// The dynamic range mode.
    public private(set) var dynamicRangeMode: DynamicRangeMode = .sdr

    #if os(iOS) || os(tvOS)
    /// The AVCaptureMultiCamSession enabled.
    @available(tvOS 17.0, *)
    public var isMultiCamSessionEnabled: Bool {
        session.isMultiCamSessionEnabled
    }
    #endif

    #if os(iOS) || os(macOS) || os(tvOS)
    /// The device torch indicating wheter the turn on(TRUE) or not(FALSE).
    public var isTorchEnabled: Bool {
        videoIO.isTorchEnabled
    }

    /// The sessionPreset for the AVCaptureSession.
    @available(tvOS 17.0, *)
    public var sessionPreset: AVCaptureSession.Preset {
        session.sessionPreset
    }
    #endif

    /// The audio monitoring enabled or not.
    public var isMonitoringEnabled: Bool {
        audioInput.isMonitoringEnabled
    }

    /// The audio mixer settings.
    public var audioMixerSettings: AudioMixerSettings {
        audioInput.settings
    }

    /// The video mixer settings.
    public var videoMixerSettings: VideoMixerSettings {
        videoInput.settings
    }

    /// The audio input formats.
    public var audioInputFormats: [UInt8: AVAudioFormat] {
        audioInput.inputFormats
    }

    /// The video input formats.
    public var videoInputFormats: [UInt8: CMFormatDescription] {
        videoInput.inputFormats
    }

    /// The requested frame rate in frames per second. Defaults to 30.
    /// Offscreen composition runs independently of the display refresh rate.
    public private(set) var frameRate = MediaMixer.defaultFrameRate

    /// The AVCaptureSession is in a running state or not.
    @available(tvOS 17.0, *)
    public var isCapturing: Bool {
        session.isCapturing
    }

    /// The interrupts events is occured or not.
    public var isInterputted: AsyncStream<Bool> {
        session.isInturreped
    }

    #if os(iOS) || os(macOS)
    /// The video orientation for stream.
    public var videoOrientation: AVCaptureVideoOrientation {
        videoIO.videoOrientation
    }
    #endif

    /// Whether the mixer is accepting captured and manually supplied samples.
    public private(set) var isRunning = false

    /// AVFoundation camera callbacks across attached cameras, before mixing/encoding.
    /// Manual/test-signal sources return nil; dropped callbacks are not encoder drops.
    /// - Parameter resetInterval: Start a new measurement interval after this read.
    /// - Returns: A fresh snapshot, or nil if unavailable.
    public func getCaptureStatistics(resetInterval: Bool) -> StreamCaptureStatistics? {
        videoIO.getCaptureStatistics(resetInterval: resetInterval)
    }

    private var outputs: [any MediaMixerOutput] = []
    private nonisolated let renderOutputs = RenderOutputs()
    #if os(iOS) || os(tvOS) || os(visionOS)
    private let applicationState = MixerApplicationState(
        background: UIApplication.didEnterBackgroundNotification,
        foreground: UIApplication.willEnterForegroundNotification
    )
    private var applicationUpdates: Task<Void, Never>?
    #endif
    private var audioInterruption: Task<Void, Never>?
    private var isInBackground = false
    private var backgroundUpdate: Task<Void, Never>?
    private var allowsBackgroundCapture: Bool {
        if #available(tvOS 17.0, *) {
            return session.isMultitaskingCameraAccessEnabled
        }
        return false
    }
    private var renderingTask: Task<Void, Never>?
    private var videoModeGeneration: UInt64 = 0
    private var screenReset: Task<Void, Never>?
    private var screenTrackUpdate: Task<Void, Never>?
    private var runtimeErrors: Task<Void, Never>?
    private nonisolated let audioInput: AudioMixerInput
    private nonisolated let videoInput = VideoMixer()
    private lazy var audioIO = AudioCaptureUnit(session, input: audioInput)
    private lazy var videoIO = VideoCaptureUnit(session, input: videoInput)
    private lazy var session: (any CaptureSessionConvertible) = captureSessionMode.makeSession()
    @ScreenActor
    private var frameClock: FrameClock?
    @ScreenActor
    private lazy var cameraGate = FrameClock.CameraGate()

    /// Creates a new instance.
    ///
    /// - Parameters:
    ///   - captureSessionMode: Specifies the capture session mode.
    ///   - multiTrackAudioMixingEnabled: Specifies the feature to mix multiple audio tracks. For example, it is possible to mix .appAudio and .micAudio from ReplayKit.
    public init(
        captureSessionMode: CaptureSessionMode = .single,
        multiTrackAudioMixingEnabled: Bool = false
    ) {
        audioInput = AudioMixerInput(multiTrack: multiTrackAudioMixingEnabled)
        self.captureSessionMode = captureSessionMode
        self.isMultiTrackAudioMixingEnabled = multiTrackAudioMixingEnabled
    }

    deinit {
        #if os(iOS) || os(tvOS) || os(visionOS)
        applicationUpdates?.cancel()
        #endif
        renderingTask?.cancel()
    }

    /// Attaches a video device.
    ///
    /// If you want to use the multi-camera feature, please make create a MediaMixer with a multiCamSession mode for iOS.
    /// ```swift
    /// let mixer = MediaMixer(captureSessionMode: .multi)
    /// ```
    @available(tvOS 17.0, *)
    public func attachVideo(_ device: AVCaptureDevice?, track: UInt8 = 0, configuration: VideoDeviceConfigurationBlock? = nil) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try videoIO.attachVideo(track, device: device, configuration: configuration)
                continuation.resume()
            } catch {
                continuation.resume(throwing: Error.failedToAttach(error))
            }
        }
    }

    /// Configurations for a video device.
    @available(tvOS 17.0, *)
    public func configuration(video track: UInt8, configuration: VideoDeviceConfigurationBlock) throws {
        guard let unit = videoIO.devices[track] else {
            throw Error.deviceNotFound
        }
        try configuration(unit)
    }

    #if os(iOS) || os(macOS) || os(tvOS)
    /// Attaches an audio device.
    ///
    /// - Attention: You can perform multi-microphone capture by specifying as follows on macOS. Unfortunately, it seems that only one microphone is available on iOS.
    ///
    /// ```swift
    /// let mixer = MediaMixer(multiTrackAudioMixingEnabled: true)
    ///
    /// var audios = AVCaptureDevice.devices(for: .audio)
    /// if let device = audios.removeFirst() {
    ///    mixer.attachAudio(device, track: 0)
    /// }
    /// if let device = audios.removeFirst() {
    ///    mixer.attachAudio(device, track: 1)
    /// }
    /// ```
    @available(tvOS 17.0, *)
    public func attachAudio(_ device: AVCaptureDevice?, track: UInt8 = 0, configuration: AudioDeviceConfigurationBlock? = nil) async throws {
        return try await withCheckedThrowingContinuation { continuation in
            do {
                try audioIO.attachAudio(track, device: device, configuration: configuration)
                continuation.resume()
            } catch {
                continuation.resume(throwing: Error.failedToAttach(error))
            }
        }
    }

    /// Configurations for an audio device.
    @available(tvOS 17.0, *)
    public func configuration(audio track: UInt8, configuration: AudioDeviceConfigurationBlock) throws {
        guard let unit = audioIO.devices[track] else {
            throw Error.deviceNotFound
        }
        try configuration(unit)
    }

    /// Sets the device torch indicating wheter the turn on(TRUE) or not(FALSE).
    public func setTorchEnabled(_ torchEnabled: Bool) {
        videoIO.isTorchEnabled = torchEnabled
    }

    /// Sets the sessionPreset for the AVCaptureSession.
    @available(tvOS 17.0, *)
    public func setSessionPreset(_ sessionPreset: AVCaptureSession.Preset) {
        session.sessionPreset = sessionPreset
    }
    #endif

    #if os(iOS) || os(macOS)
    /// Sets the video orientation for stream.
    public func setVideoOrientation(_ videoOrientation: AVCaptureVideoOrientation) {
        videoIO.videoOrientation = videoOrientation
        // https://github.com/shogo4405/HaishinKit.swift/issues/190
        if videoIO.isTorchEnabled {
            videoIO.isTorchEnabled = true
        }
    }
    #endif

    /// Supplies an image or PCM sample to the running mixer.
    ///
    /// Call directly from a synchronous producer after ``startRunning()`` returns.
    /// Each call synchronously joins the capture queue for its media type and
    /// can block behind earlier input. Submit each track in order. Delivery to
    /// outputs is asynchronous and input submitted while stopped is ignored.
    ///
    /// Audio is consumed before returning. The mixer and its outputs can retain
    /// video without copying pixels. Do not modify or invalidate a submitted
    /// video sample or reuse its image storage while it is in use.
    /// When switching between PCM sample buffers and `AVAudioTime`, the mixer compares
    /// the presentation timestamp with the host time if available. Differences of more
    /// than 16,384 input frames from the expected time start a new clock reference.
    /// - Parameters:
    ///   - sampleBuffer: The sample and its original timing.
    ///   - track: The input track number. The default is zero.
    nonisolated public func append(_ sampleBuffer: CMSampleBuffer, track: UInt8 = 0) {
        switch sampleBuffer.formatDescription?.mediaType {
        case .audio:
            audioInput.append(track, buffer: sampleBuffer)
        case .video:
            videoInput.append(track, buffer: sampleBuffer)
        default:
            break
        }
    }

    /// Changes the video mixer configuration. Changing rendering modes discards
    /// pending mixed frames from the previous mode. Source tracks stay live.
    /// - Parameter settings: The configuration to apply to subsequent input.
    public func setVideoMixerSettings(_ settings: VideoMixerSettings) {
        let generation = videoInput.setSettings(settings)
        if generation != videoModeGeneration {
            videoModeGeneration = generation
            setVideoRenderingMode(settings.mode)
        }
        screenTrackUpdate?.cancel()
        screenTrackUpdate = Task { @ScreenActor in
            guard !Task.isCancelled else { return }
            if screen.videoTrackScreenObject.track != settings.mainTrack {
                frameClock?.resetInput()
                cameraGate.resumeMainInput()
                screen.videoTrackScreenObject.track = settings.mainTrack
            }
        }
    }

    /// Sets the output frame rate of the mixer.
    ///
    /// Foreground offscreen composition continues without a camera. Frames have a fixed
    /// duration and a slow render skips missed intervals. Configure the capture
    /// rate separately for this mode. Passthrough applies the rate to the first
    /// attached camera and preserves the input timestamps.
    /// ```swift
    /// try? await mixer.configuration(video: 0) { video in
    ///     try? video.setFrameRate(fps)
    /// }
    /// ```
    /// - Parameter frameRate: A finite, positive rate in frames per second.
    ///   Offscreen composition preserves common NTSC fractions and rounds other
    ///   rates down to six decimal places. Integer rates up to 2147 fps are
    ///   representable. Actual throughput depends on the device and render cost.
    /// - Throws: ``Error/invalidFrameRate`` for an invalid rate, or a camera configuration error in passthrough mode.
    public func setFrameRate(_ frameRate: Float64) throws {
        guard FrameClock.frameDuration(frameRate) != nil else {
            throw Error.invalidFrameRate
        }
        let mode = videoMixerSettings.mode
        if mode == .passthrough, #available(tvOS 17.0, *) {
            try videoIO.devices.first?.value.setFrameRate(frameRate)
        }
        guard self.frameRate != frameRate else { return }
        self.frameRate = frameRate
        if mode == .offscreen {
            setVideoRenderingMode(mode, preserveTimeline: true)
        }
    }

    /// Sets the dynamic range mode.
    ///
    /// Warnings: It takes some time for changes to be applied to the camera device, so it’s better not to modify it dynamically during a live stream.
    public func setDynamicRangeMode(_ dynamicRangeMode: DynamicRangeMode) throws {
        guard self.dynamicRangeMode != dynamicRangeMode else {
            return
        }
        Task { @ScreenActor in
            screen.dynamicRangeMode = dynamicRangeMode
        }
        videoIO.dynamicRangeMode = dynamicRangeMode
        self.dynamicRangeMode = dynamicRangeMode
    }

    /// Sets the audio mixer settings.
    public func setAudioMixerSettings(_ settings: AudioMixerSettings) {
        audioInput.settings = settings
    }

    /// Sets the audio monitoring enabled or not.
    public func setMonitoringEnabled(_ monitoringEnabled: Bool) {
        audioInput.isMonitoringEnabled = monitoringEnabled
    }

    /// Starts capturing from input devices.
    ///
    /// Internally, it is called either when the view is attached or just before publishing. In other cases, please call this method if you want to manually start the capture.
    @available(tvOS 17.0, *)
    public func startCapturing() {
        guard !session.isRunning else {
            session.startRunningIfNeeded()
            return
        }
        session.startRunning()
        let synchronizationClock = session.synchronizationClock
        Task { @ScreenActor in
            frameClock?.resetInput()
            cameraGate.resumeMainInput()
            screen.synchronizationClock = synchronizationClock
        }
        let errors = session.runtimeError
        runtimeErrors?.cancel()
        runtimeErrors = Task { [weak self] in
            for await runtimeError in errors {
                guard !Task.isCancelled else { return }
                await self?.sessionRuntimeErrorOccured(runtimeError)
            }
        }
    }

    /// Stops capturing from input devices.
    @available(tvOS 17.0, *)
    public func stopCapturing() {
        runtimeErrors?.cancel()
        runtimeErrors = nil
        guard session.isRunning else {
            return
        }
        session.stopRunning()
        Task { @ScreenActor in
            frameClock?.resetInput()
            cameraGate.resumeMainInput()
            screen.synchronizationClock = nil
        }
    }

    /// Submits PCM audio to the running mixer and consumes the frames before returning.
    ///
    /// Call directly from a synchronous producer after ``startRunning()`` returns.
    /// Submit each track in order. The call can block on the audio capture queue
    /// during mixing and conversion. Delivery to outputs is asynchronous and
    /// input submitted while stopped is ignored.
    ///
    /// - Parameters:
    ///   - audioBuffer: PCM frames that remain valid for this call. Compressed audio is ignored.
    ///   - when: The time of the first frame. Use one clock per track. If consecutive inputs
    ///     share only a host clock, including a switch to or from a Core Media timestamp,
    ///     a jump of more than 16,384 input frames from the expected time starts a new
    ///     clock reference. The output timeline continues without padding the jump.
    ///     If a device's sample counter jumps beyond that window while host time stays
    ///     within it, the mixer measures the gap on the host clock and adopts the new counter.
    ///   - track: The audio track number. The default is zero.
    nonisolated public func append(_ audioBuffer: AVAudioBuffer, when: AVAudioTime, track: UInt8 = 0) {
        guard let pcm = audioBuffer as? AVAudioPCMBuffer else { return }
        audioInput.append(track, buffer: pcm, when: when)
    }

    /// Configurations for the AVCaptureSession.
    /// - Attention: Internally, there is no need for developers to call beginConfiguration() and func commitConfiguration() as they are called automatically.
    @available(tvOS 17.0, *)
    public func configuration(_ lambda: @Sendable (_ session: AVCaptureSession) throws -> Void) rethrows {
        try session.configuration(lambda)
    }

    /// Adds an output observer.
    public func addOutput(_ output: some MediaMixerOutput) {
        guard !outputs.contains(where: { $0 === output }) else {
            return
        }
        outputs.append(output)
        renderOutputs.add(output)
    }

    /// Removes an output observer.
    ///
    /// Removing an output invalidates its pending offscreen notifications.
    /// A delivery already in progress can finish after this method returns.
    /// Adding the same output again creates a new registration.
    /// - Parameter output: The observer to remove. Removing an unregistered observer has no effect.
    public func removeOutput(_ output: some MediaMixerOutput) {
        if let index = outputs.firstIndex(where: { $0 === output }) {
            renderOutputs.remove(output)
            outputs.remove(at: index)
        }
    }

    private func setVideoRenderingMode(_ mode: VideoMixerSettings.Mode, preserveTimeline: Bool = false) {
        guard isRunning else { return }
        // Cancellation cannot interrupt Core Image. Keep the task until stop
        // or the next render loop has waited for its in-flight frame.
        let previous = renderingTask
        previous?.cancel()
        guard mode == .offscreen, !isInBackground || allowsBackgroundCapture,
              let duration = FrameClock.frameDuration(frameRate) else { return }
        let generation = videoModeGeneration
        let update = backgroundUpdate
        renderingTask = Task { @ScreenActor [weak self] in
            await previous?.value
            await update?.value
            guard !Task.isCancelled, let screen = self?.screen, let gate = self?.cameraGate,
                  screen.prepareVideo(generation: generation) else { return }
            self?.frameClock = FrameClock(
                duration: duration,
                now: CMClock.hostTimeClock.time.seconds,
                previous: preserveTimeline ? self?.frameClock : nil
            )
            while !Task.isCancelled, let deadline = self?.frameClock?.deadline {
                do {
                    try await FrameClock.sleep(until: deadline)
                    if gate.requiresCamera {
                        await gate.waitForCamera()
                    }
                } catch {
                    return
                }
                let now = CMClock.hostTimeClock.time.seconds
                guard !Task.isCancelled, let self, let time = frameClock?.advance(at: now) else { return }
                let outputs = renderOutputs.snapshot()
                if !screen.hasPendingMainInput, let limit = frameClock?.cameraWait(at: now) {
                    await gate.waitForMainInput(for: limit)
                    guard !Task.isCancelled else { return }
                }
                guard let buffer = await screen.makeSampleBuffer(presentationTimeStamp: time, duration: duration) else { continue }
                renderOutputs.forEachSelected(in: outputs) { output in
                    output.mixer(self, didOutput: buffer)
                }
            }
        }
    }

    @ScreenActor
    private func appendToScreen(_ frame: VideoMixer.Frame) {
        guard !Task.isCancelled, screen.prepareVideo(generation: frame.modeGeneration) else { return }
        if let arrival = frame.cameraArrival {
            cameraGate.observe(arrival: arrival, duration: frame.input.duration)
        }
        let isMainTrack = frame.isMainTrack && frame.track == screen.videoTrackScreenObject.track
        screen.append(frame.track, buffer: frame.input, isMainTrack: isMainTrack)
        if isMainTrack {
            let capture = frame.input.presentationTimeStamp.convertTime(from: screen.synchronizationClock)
            frameClock?.observe(capture: capture.seconds, arrival: CMClock.hostTimeClock.time.seconds, isCamera: frame.cameraArrival != nil)
            cameraGate.resumeMainInput()
        }
    }

    private func deliver(_ frame: VideoMixer.Frame) async {
        guard !Task.isCancelled else { return }
        // The track update runs on ScreenActor after any in-flight render
        // callback. Cross that boundary once before sending a new mode's video.
        if frame.modeGeneration == videoModeGeneration, let update = screenTrackUpdate {
            await update.value
            if screenTrackUpdate == update { screenTrackUpdate = nil }
        }
        if frame.isOffscreen, frame.modeGeneration == videoModeGeneration {
            await appendToScreen(frame)
        }
        for output in outputs {
            guard !Task.isCancelled else { return }
            let track = output.videoTrackId
            if track == UInt8.max {
                if frame.modeGeneration == videoModeGeneration, let mixed = frame.output {
                    output.mixer(self, didOutput: mixed)
                }
            } else if track == frame.track {
                output.mixer(self, didOutput: frame.input)
            }
        }
    }

    private func deliver(_ frame: AudioMixerInput.Frame) {
        for output in outputs where output.audioTrackId == .max {
            guard !Task.isCancelled else { return }
            output.mixer(self, didOutput: frame.buffer, when: frame.when)
        }
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    // Read the latest state before starting the render task, including changes
    // during asynchronous setup and between runs.
    private func observeApplicationState() {
        if applicationUpdates == nil {
            let changes = applicationState.changes
            applicationUpdates = Task { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else { return }
                    await self?.updateApplicationState()
                }
            }
        }
        updateApplicationState()
    }

    private func updateApplicationState() {
        let isInBackground = applicationState.isInBackground
        guard self.isInBackground != isInBackground else { return }
        self.isInBackground = isInBackground
        backgroundUpdate?.cancel()
        backgroundUpdate = Task { @ScreenActor in
            guard !Task.isCancelled else { return }
            cameraGate.requiresCamera = isInBackground
        }
        let multitasking = allowsBackgroundCapture
        let needsRenderTask = renderingTask?.isCancelled ?? true
        if isRunning && (!multitasking || needsRenderTask) {
            setVideoRenderingMode(videoMixerSettings.mode)
        }
        guard #available(tvOS 17.0, *), !multitasking, isRunning || session.isRunning else {
            return
        }
        if isInBackground {
            videoIO.suspend()
        } else {
            videoIO.resume()
            session.startRunningIfNeeded()
        }
    }

    @available(tvOS 17.0, *)
    private func didAudioSessionInterruption(_ notification: Notification) {
        guard
            let userInfo = notification.userInfo,
            let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }
        switch type {
        case .began:
            // video capture continues even while an incoming call is ringing.
            audioIO.suspend()
            session.startRunningIfNeeded()
            logger.info("Audio suspended due to system interruption.")
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
            if options.contains(.shouldResume) {
                audioIO.resume()
            }
            logger.info("Audio resumed after system interruption")
        default: ()
        }
    }
    #endif

    @available(tvOS 17.0, *)
    private func sessionRuntimeErrorOccured(_ error: AVError) async {
        switch error.code {
        #if os(iOS) || os(tvOS) || os(visionOS)
        case .mediaServicesWereReset:
            session.startRunningIfNeeded()
        #endif
        #if os(iOS) || os(tvOS) || os(macOS)
        case .unsupportedDeviceActiveFormat:
            guard let device = error.device, let format = device.videoFormat(
                width: session.sessionPreset.width ?? Int32.max,
                height: session.sessionPreset.height ?? Int32.max,
                frameRate: frameRate,
                isMultiCamSupported: session.isMultiCamSessionEnabled
            ), device.activeFormat != format else {
                return
            }
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                if format.isFrameRateSupported(frameRate) {
                    device.activeVideoMinFrameDuration = CMTime(value: 100, timescale: CMTimeScale(100 * frameRate))
                    device.activeVideoMaxFrameDuration = CMTime(value: 100, timescale: CMTimeScale(100 * frameRate))
                }
                device.unlockForConfiguration()
                session.startRunningIfNeeded()
            } catch {
                logger.warn(error)
            }
        #endif
        case .unknown:
            // AVFoundationErrorDomain Code=-11800 "The operation could not be completed"
            if error.errorCode == -11800 && !isInBackground {
                session.startRunningIfNeeded()
            }
        default:
            break
        }
    }
}

extension MediaMixer: AsyncRunner {
    // MARK: AsyncRunner
    /// Starts mixing and installs the audio and video consumers before returning.
    /// Calling this method again while running has no effect.
    ///
    /// In the background, offscreen rendering requires multitasking camera
    /// access and recent capture callbacks. Manual input alone does not keep it
    /// active. The system controls camera, GPU and background execution access.
    /// On UIKit platforms, create the mixer in the foreground. The mixer tracks
    /// transitions from initialization and cannot detect an earlier background entry.
    public func startRunning() async {
        while let reset = screenReset {
            await reset.value
            if screenReset == reset { screenReset = nil }
        }
        guard !isRunning else { return }
        #if os(iOS) || os(tvOS) || os(visionOS)
        observeApplicationState()
        #endif
        isRunning = true
        videoInput.start { queue in
            queue.startBatched(on: self) { mixer, frame in
                await mixer.deliver(frame)
            }
        }
        audioInput.start { queue in
            queue.startBatched(on: self) { mixer, frame in
                mixer.deliver(frame)
            }
        }
        #if os(iOS) || os(tvOS) || os(visionOS)
        if #available(tvOS 17.0, *) {
            if isInBackground && !allowsBackgroundCapture {
                videoIO.suspend()
            } else if videoIO.isSuspended {
                videoIO.resume()
            }
        }
        #endif
        setVideoRenderingMode(videoMixerSettings.mode)
        if #available(tvOS 17.0, *) {
            startCapturing()
        }
        #if os(iOS) || os(tvOS) || os(visionOS)
        if #available(tvOS 17.0, *) {
            audioInterruption = Task {
                for await notification in NotificationCenter.default.notifications(
                    named: AVAudioSession.interruptionNotification,
                    object: AVAudioSession.sharedInstance()
                ) {
                    didAudioSessionInterruption(notification)
                }
            }
        }
        #endif
    }

    /// Ends capture, cancels pending deliveries, and resets offscreen rendering.
    /// Input submitted while stopped is ignored. A subsequent start uses fresh audio timing.
    public func stopRunning() async {
        guard isRunning else {
            await screenReset?.value
            return
        }
        isRunning = false
        let renderingTask = self.renderingTask
        renderingTask?.cancel()
        self.renderingTask = nil
        audioInterruption?.cancel()
        audioInterruption = nil
        audioInput.finish()
        videoInput.finish()
        if #available(tvOS 17.0, *) {
            stopCapturing()
        }
        let reset = Task { @ScreenActor in
            await renderingTask?.value
            frameClock = nil
            cameraGate.reset()
            screen.reset()
        }
        screenReset = reset
        await reset.value
        if screenReset == reset { screenReset = nil }
    }
}

// Notifications are delivered synchronously. Capture state even before the
// first start, without accessing UIApplication.shared in a broadcast extension.
final class MixerApplicationState: NSObject {
    private let lock = NSLock()
    private var background = false
    private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let center: NotificationCenter

    var isInBackground: Bool { lock.withLock { background } }
    var changes: AsyncStream<Void> { events.stream }

    init(center: NotificationCenter = .default, background: Notification.Name, foreground: Notification.Name) {
        self.center = center
        super.init()
        center.addObserver(self, selector: #selector(enterBackground), name: background, object: nil)
        center.addObserver(self, selector: #selector(enterForeground), name: foreground, object: nil)
    }

    deinit {
        center.removeObserver(self)
        events.continuation.finish()
    }

    @objc private func enterBackground(_ notification: Notification) {
        update(true)
    }

    @objc private func enterForeground(_ notification: Notification) {
        update(false)
    }

    private func update(_ value: Bool) {
        lock.withLock { background = value }
        events.continuation.yield()
    }
}
