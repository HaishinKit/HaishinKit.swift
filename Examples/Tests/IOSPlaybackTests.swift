import AVKit
import HaishinKit
import Logboard
import RTMPHaishinKit
import Testing

let logger = LBLogger.with("com.haishinkit.PlaybackTests")

@MainActor @Suite(.serialized)
struct IOSPlaybackTests {
    @Test func invalidReplacementCannotReconnectThePreviousEndpoint() async throws {
        await StreamSessionBuilderFactory.shared.register(PlaybackTestFactory())
        let model = PlaybackViewModel()
        for invalid in [URL(string: "unsupported://localhost/live"), nil] {
            await model.makeSession(URL(string: "playback-test://localhost/valid"))
            let previous = try #require(model.testedSession as? PlaybackTestSession)
            await model.makeSession(invalid)
            #expect(model.testedSession == nil)
            #expect(model.readyState == .closed)
            #expect(model.hasError)
            #expect(await previous.testStream.hasAudioPlayer == false)
            let retry = Task { await model.start() }
            for _ in 0..<10 { await Task.yield() }
            if await previous.connectCount > 0 { await previous.finishConnection(failure: true) }
            await retry.value
            #expect(await previous.connectCount == 0)
        }
        await model.makeSession(URL(string: "playback-test://localhost/valid"))
        #expect(model.testedSession != nil)
        #expect(!model.hasError)
        await model.makeSession(nil)
    }

    @Test(arguments: [false, true])
    func lateConnectionCannotAffectTheNewEndpoint(failure: Bool) async throws {
        await StreamSessionBuilderFactory.shared.register(PlaybackTestFactory())
        let model = PlaybackViewModel()
        await model.makeSession(URL(string: "playback-test://localhost/first"))
        let previous = try #require(model.testedSession as? PlaybackTestSession)
        let start = Task { await model.start() }
        try await waitUntil { await previous.connectCount == 1 }
        await model.makeSession(URL(string: "playback-test://localhost/second"))
        let current = try #require(model.testedSession as? PlaybackTestSession)
        #expect(previous !== current)
        #expect(await previous.testStream.hasAudioPlayer == false)
        await previous.finishConnection(failure: failure)
        await start.value
        await previous.notifyDisconnected()
        for _ in 0..<10 { await Task.yield() }
        #expect(!model.hasError)
        #expect(await previous.connected == false)
        #expect(await current.connectCount == 0)
        #expect(await current.testStream.hasAudioPlayer)
        await model.makeSession(nil)
    }

    @Test func rendererSwitchesReplaceTheOutputAndPiPLayer() async throws {
        await StreamSessionBuilderFactory.shared.register(PlaybackTestFactory())
        let model = PlaybackViewModel()
        await model.makeSession(URL(string: "playback-test://localhost/renderers"))
        let session = try #require(model.testedSession as? PlaybackTestSession)
        let first = PiPHKView(frame: .zero)
        model.connect(to: first)
        try await waitUntil {
            guard let output = model.testedOutput(for: first) else { return false }
            return await session.testStream.contains(output)
        }
        let firstOutput = try #require(model.testedOutput(for: first))
        if AVPictureInPictureController.isPictureInPictureSupported() {
            #expect(model.testedPiPLayer === first.layer)
            #expect(model.testedPiPDelegate === model.testedPlaybackDelegate)
        }
        let metal = MTHKView(frame: .zero)
        model.connect(to: metal)
        try await waitUntil {
            guard let output = model.testedOutput(for: metal) else { return false }
            return await session.testStream.contains(output)
        }
        let metalOutput = try #require(model.testedOutput(for: metal))
        #expect(await session.testStream.contains(firstOutput) == false)
        #expect(model.testedPiPLayer == nil)
        let second = PiPHKView(frame: .zero)
        model.connect(to: second)
        try await waitUntil {
            guard let output = model.testedOutput(for: second) else { return false }
            return await session.testStream.contains(output)
        }
        let secondOutput = try #require(model.testedOutput(for: second))
        #expect(await session.testStream.contains(metalOutput) == false)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            #expect(model.testedPiPLayer === second.layer)
            #expect(model.testedPiPDelegate === model.testedPlaybackDelegate)
        }
        await model.makeSession(nil)
        #expect(await session.testStream.contains(secondOutput) == false)
    }

    @Test func rtmpsIncludesTheSeparateStreamName() {
        let preferences = PreferenceViewModel()
        let savedURI = preferences.uri
        let savedName = preferences.streamName
        defer {
            preferences.uri = savedURI
            preferences.streamName = savedName
        }
        preferences.streamName = "camera"
        for scheme in ["rtmp", "rtmps"] {
            preferences.uri = "\(scheme)://localhost/live"
            #expect(preferences.makeURL()?.absoluteString == "\(scheme)://localhost/live/camera")
            preferences.uri = "\(scheme)://localhost/live?token=t"
            #expect(preferences.makeURL()?.absoluteString == "\(scheme)://localhost/live/camera?token=t")
            preferences.streamName = "camera?quality=hd"
            #expect(preferences.makeURL()?.absoluteString == "\(scheme)://localhost/live/camera?token=t&quality=hd")
            preferences.uri = "\(scheme)://localhost/live"
            #expect(preferences.makeURL()?.absoluteString == "\(scheme)://localhost/live/camera?quality=hd")
            preferences.uri = "\(scheme)://localhost/live/camera?token=t#position"
            preferences.streamName = ""
            #expect(preferences.makeURL()?.absoluteString == preferences.uri)
            preferences.streamName = "camera"
        }
        preferences.uri = "https://localhost/whep?token=test"
        #expect(preferences.makeURL()?.absoluteString == preferences.uri)
    }

    @Test func preferencesSurviveLanguageChangeRelaunch() {
        let defaults = UserDefaults.standard
        let keys = ["pref_stream_uri", "pref_stream_name", "pref_audio_format", "pref_bitrate_mode",
                    "pref_low_latency", "pref_view_type", "pref_audio_capture_mode", "pref_dual_camera", "pref_hdr_enabled", "pref_software_video_codec"]
        let original = keys.reduce(into: [String: Any]()) { result, key in result[key] = defaults.object(forKey: key) }
        defer {
            for key in keys {
                if let value = original[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.set(SampleSoftwareVideoCodec.system.rawValue, forKey: "pref_software_video_codec")
        let preferences = PreferenceViewModel()
        preferences.uri = "rtmps://localhost/relaunch"
        preferences.streamName = "saved-stream"
        preferences.audioFormat = .opus
        preferences.isLowLatencyRateControlEnabled = true
        preferences.viewType = .pip
        preferences.audioCaptureMode = .audioSourceWithStereo
        preferences.isDualCameraEnabled = false
        preferences.isHDREnabled = true
        for mode in preferences.bitRateModes {
            preferences.bitRateMode = mode
            // A system language change recreates the model in a fresh app process.
            let restored = PreferenceViewModel()
            #expect(restored.bitRateMode == mode)
            #expect(restored.makeVideoCodecSettings(.default).bitRateMode == mode)
            #expect(restored.uri == preferences.uri)
            #expect(restored.streamName == preferences.streamName)
            #expect(restored.audioFormat == .opus)
            #expect(restored.isLowLatencyRateControlEnabled)
            #expect(restored.viewType == .pip)
            #expect(restored.audioCaptureMode == .audioSourceWithStereo)
            #expect(!restored.isDualCameraEnabled)
            #expect(restored.isHDREnabled)
        }
        for codec in SampleSoftwareVideoCodec.allCases {
            preferences.softwareVideoCodec = codec
            let restored = PreferenceViewModel()
            #expect(restored.softwareVideoCodec == codec)
            #expect(restored.makeVideoCodecSettings(.default).codec == codec.codec)
            #expect(restored.uri == preferences.uri)
            #expect(restored.streamName == preferences.streamName)
        }
        defaults.set("unknown-future-codec", forKey: "pref_software_video_codec")
        #expect(PreferenceViewModel().softwareVideoCodec == .system)

    }

    @Test func softwarePublishingPreflightRejectsFallbackAndHDR() async throws {
        let keys = ["pref_hdr_enabled", "pref_low_latency", "pref_bitrate_mode", "pref_software_video_codec"]
        let defaults = UserDefaults.standard
        let original = keys.reduce(into: [String: Any]()) { $0[$1] = defaults.object(forKey: $1) }
        defer {
            for key in keys {
                if let value = original[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        try await SampleCodecs.ready.value
        let preferences = PreferenceViewModel()
        for selection in [SampleSoftwareVideoCodec.av1, .vp8, .vp9] {
            preferences.softwareVideoCodec = selection
            let unsupported = PlaybackTestStream()
            await #expect(throws: SampleCodecError.rtmpRequired) {
                try await preferences.prepareSoftwareVideoForPublishing(unsupported, dynamicRange: .sdr)
            }
            #expect(await unsupported.videoSettings.codec == nil)
            let rtmp = RTMPStream(connection: RTMPConnection())
            await #expect(throws: SampleCodecError.sdrRequired) {
                try await preferences.prepareSoftwareVideoForPublishing(rtmp, dynamicRange: .hdr)
            }
            #expect(await rtmp.videoSettings.codec == nil)
            try await preferences.prepareSoftwareVideoForPublishing(rtmp, dynamicRange: .sdr)
            #expect(await rtmp.videoSettings.codec == selection.codec)
            #expect(await rtmp.videoSettings.isHardwareAcceleratedEnabled == false)
            preferences.softwareVideoCodec = .system
            try await preferences.prepareSoftwareVideoForPublishing(rtmp, dynamicRange: .sdr)
            #expect(await rtmp.videoSettings.codec == nil)
        }
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await condition())
    }
}

private struct PlaybackTestFactory: StreamSessionFactory, Sendable {
    let supportedProtocols: Set<String> = ["playback-test"]
    func make(_ uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) -> any StreamSession {
        PlaybackTestSession(uri: uri, mode: mode, configuration: configuration)
    }
}

private actor PlaybackTestSession: StreamSession {
    enum Failure: Error { case connection }
    let testStream = PlaybackTestStream()
    var stream: any StreamConvertible { testStream }
    let readyState: AsyncStream<StreamSessionReadyState>
    private let states: AsyncStream<StreamSessionReadyState>.Continuation
    private var pendingConnection: CheckedContinuation<Void, Error>?
    private var disconnected: (@Sendable () -> Void)?
    private(set) var connected = false
    private(set) var connectCount = 0

    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {
        (readyState, states) = AsyncStream.makeStream()
        states.yield(.closed)
    }

    func setMaxRetryCount(_ maxRetryCount: Int) {}

    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {
        connectCount += 1
        self.disconnected = disconnected
        states.yield(.connecting)
        try await withCheckedThrowingContinuation { pendingConnection = $0 }
        connected = true
        states.yield(.open)
    }

    func finishConnection(failure: Bool) {
        if failure { pendingConnection?.resume(throwing: Failure.connection) } else { pendingConnection?.resume() }
        pendingConnection = nil
    }

    func notifyDisconnected() { disconnected?() }

    func close() {
        // Reproduce RTMPSession's early return during a pending handshake.
        guard connected else { return }
        connected = false
        states.yield(.closed)
    }
}

private actor PlaybackTestStream: StreamConvertible {
    let readyState: StreamReadyState = .idle
    let audioSettings = AudioCodecSettings.default
    let videoSettings = VideoCodecSettings.default
    let soundTransform: SoundTransform? = nil
    let videoTrackId: UInt8? = nil
    let audioTrackId: UInt8? = nil
    private(set) var hasAudioPlayer = false
    private var outputs: [any StreamOutput] = []
    func contains(_ output: some StreamOutput) -> Bool { outputs.contains { $0 === output } }
    func attachAudioPlayer(_ player: AudioPlayer?) { hasAudioPlayer = player != nil }
    func addOutput(_ output: some StreamOutput) { outputs.append(output) }
    func removeOutput(_ output: some StreamOutput) { outputs.removeAll { $0 === output } }
    func setBitRateStrategy(_ strategy: (some StreamBitRateStrategy)?) {}
    func setAudioSettings(_ settings: AudioCodecSettings) {}
    func setVideoSettings(_ settings: VideoCodecSettings) {}
    func setSoundTransform(_ transform: SoundTransform) {}
    func setVideoInputBufferCounts(_ counts: Int) {}
    func append(_ sample: CMSampleBuffer) {}
    func append(_ buffer: AVAudioBuffer, when: AVAudioTime) {}
    func dispatch(_ event: NetworkMonitorEvent) {}
    nonisolated func mixer(_ mixer: MediaMixer, didOutput sample: CMSampleBuffer) {}
    nonisolated func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}
    func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) {}
}
