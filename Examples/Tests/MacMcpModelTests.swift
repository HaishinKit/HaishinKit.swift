import AppKit
@preconcurrency import AVFoundation
import Foundation
import CoreImage
import HaishinKit
import RTCHaishinKit
import RTMPHaishinKit
import SRTHaishinKit
@preconcurrency import ScreenCaptureKit
import Testing

struct ModelTestLogger: Sendable { func error<T>(_ value: T) {} }
let logger = ModelTestLogger()

@MainActor enum SampleMcpModelHooks {
    static var root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static var defaults = UserDefaults(suiteName: UUID().uuidString)!
    static var cameraWaiting = false, recordWaiting = false, shutdownWaiting = false
    static var holdCamera = false, holdRecord = false, holdStop = false
    static var camera: CheckedContinuation<Void,Never>?, record: CheckedContinuation<Void,Never>?, shutdown: CheckedContinuation<Void,Never>?
    static var holdInputs = false, inputsWaiting = false, holdCanvas = false, canvasWaiting = false
    static var inputs: CheckedContinuation<Void, Never>?, canvas: CheckedContinuation<Void, Never>?
    static func beforeInputConfiguration() async {
        if holdInputs { inputsWaiting = true; await withCheckedContinuation { inputs = $0 }; inputsWaiting = false }
    }
    static func beforePreviewCanvas() async {
        if holdCanvas { canvasWaiting = true; await withCheckedContinuation { canvas = $0 }; canvasWaiting = false }
    }
    static func makeEditor(_ mixer: MediaMixer) -> SceneEditorModel {
        SceneEditorModel(mixer:mixer,defaults:defaults,sceneDirectory:root.appendingPathComponent("Scenes"),mediaDirectory:root.appendingPathComponent("Media"))
    }
    static func activateCamera() async -> String? {
        if holdCamera { cameraWaiting = true; await withCheckedContinuation { camera = $0 }; cameraWaiting = false }
        return nil
    }
    static func beforeRecording() async {
        if holdRecord { recordWaiting = true; await withCheckedContinuation { record = $0 }; recordWaiting = false }
    }
    static func holdShutdown() async {
        if holdStop { shutdownWaiting = true; await withCheckedContinuation { shutdown = $0 }; shutdownWaiting = false }
    }
    static func wait(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<500 { if predicate() { return }; try await Task.sleep(for:.milliseconds(10)) }
        throw CocoaError(.coderInvalidValue)
    }
}

actor DelayedOutputCloseSession: StreamSession {
    let stream: any StreamConvertible = RTMPStream(connection: RTMPConnection())
    var connected = true
    var closeStarted = false
    private let delaysClose: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    var readyState: AsyncStream<StreamSessionReadyState> { AsyncStream { $0.yield(.open); $0.finish() } }
    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) { delaysClose = uri.path == "/slow" }
    func setMaxRetryCount(_ maxRetryCount: Int) {}
    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws { connected = true }
    func close() async throws {
        closeStarted = true
        if delaysClose { await withCheckedContinuation { continuation = $0 } }
        connected = false
    }
    func releaseClose() { continuation?.resume(); continuation = nil }
}

@Suite(.serialized) @MainActor struct MacMcpModelTests {
    @Test func oldStopConfirmationCannotStopRestartedOutput() async throws {
        let model = PublishViewModel()
        let destination = model.destinations[0]
        let url = URL(string: "http://localhost/fast")!
        await model.installTestSession(DelayedOutputCloseSession(uri: url, mode: .publish, configuration: nil), in: destination)
        let oldConfirmation = PublishStopTarget(destination)
        model.stopPublishing(destination)
        try await SampleMcpModelHooks.wait { destination.state == .closed }
        await model.installTestSession(DelayedOutputCloseSession(uri: url, mode: .publish, configuration: nil), in: destination)
        oldConfirmation.stop(using: model)
        #expect(destination.state == .open)
        PublishStopTarget(destination).stop(using: model)
        try await SampleMcpModelHooks.wait { destination.state == .closed }
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

    @Test func outputProtocolUsesActiveOverrideAndTrimsSavedSettings() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        try await model.setSource(.testSignal, preference: preference)
        let destination = model.destinations[0]
        destination.server = "  RTMP://127.0.0.1/live  "
        #expect(destination.protocolScheme == "rtmp")
        model.startPublishing(destination, endpoint: URL(string: "https://127.0.0.1:1/test/whip")!)
        #expect(destination.state == .connecting)
        #expect(destination.protocolScheme == "https")
        model.stopRunning()
        await model.awaitTestedShutdown()
        #expect(destination.protocolScheme == "rtmp")
        destination.server = "  SRT://127.0.0.1:19356  "
        #expect(destination.protocolScheme == "srt")
    }

    @Test func queryCompositionDoesNotSavePreferences() {
        for scheme in ["rtmp","rtmps"] {
            #expect(PreferenceViewModel.makeURL(uri:"\(scheme)://localhost/live?token=t",streamName:"camera?quality=hd")?.absoluteString == "\(scheme)://localhost/live/camera?token=t&quality=hd")
        }
    }
    @Test func publishingEndpointsRespectProtocolRequirements() {
        #expect(PublishViewModel.additionalPublishingURL(server: " RTMPS://localhost/live?token=t ", key: "second?quality=hd")?.absoluteString == "rtmps://localhost/live/second?token=t&quality=hd")
        #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost:9000?streamid=publish:second", key: "ignored")?.absoluteString == "srt://localhost:9000?streamid=publish:second")
        #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost:9000?mode=listener", key: "") == nil)
        #expect(PublishViewModel.additionalPublishingURL(server: "https://localhost/second/whip", key: "ignored")?.path == "/second/whip")
        #expect(PublishViewModel.additionalPublishingURL(server: "https://localhost", key: "") != nil)
        #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost?mode=client", key: "") != nil)
        #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost?", key: "")?.query == nil)
        for query in ["?", "??", "???"] {
            #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost" + query, key: "")?.query == nil)
            #expect(!PublishViewModel.validPublishingEndpoint(URL(string: "srt://localhost" + query)!))
        }
        for query in ["??mode=listener", "???mode=server", "?mode=caller&mode=listener", "?%6dode=caller&adapter=127.0.0.1", "?mode=%63aller&adapter=127.0.0.1", "?adapter=127.0.0.1"] {
            #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost:19356" + query, key: "") == nil)
        }
        for query in ["?mode=caller", "?mode=client", "??mode=caller", "?mode=caller&adapter=127.0.0.1"] {
            #expect(PublishViewModel.additionalPublishingURL(server: "srt://localhost:19356" + query, key: "") != nil)
        }
        for port in [0, 65536, 99999] {
            #expect(PublishViewModel.additionalPublishingURL(server: "rtmp://localhost:\(port)/live", key: "test") == nil)
        }
        #expect(PublishViewModel.additionalPublishingURL(server: "rtmp://localhost/live/", key: "test") == PublishViewModel.additionalPublishingURL(server: "rtmp://localhost/live", key: "test"))
        #expect(PublishViewModel.samePublishingEndpoint(URL(string: "rtmp://localhost/live//test"), URL(string: "rtmp://localhost/live/test")))
        for equivalent in ["rtmp://LOCALHOST/live/test", "rtmp://localhost:1935/live/test", "rtmp://localhost/live/test/"] {
            #expect(PublishViewModel.samePublishingEndpoint(URL(string: "rtmp://localhost/live/test"), URL(string: equivalent)))
        }
        #expect(PublishViewModel.samePublishingEndpoint(URL(string: "rtmps://localhost/live/test"), URL(string: "rtmps://localhost:443/live/test")))
        #expect(!PublishViewModel.samePublishingEndpoint(URL(string: "rtmp://localhost/live/test"), URL(string: "rtmp://localhost/live/other")))
        #expect(PublishViewModel.usesStreamKey(" RTMPS://localhost/live "))
        for pair in [("https://LOCALHOST/room/whip", "https://localhost:443/room/whip"), ("http://localhost/room/whip", "http://localhost:80/room/whip"), ("srt://LOCALHOST?streamid=publish:r", "srt://localhost:9710?streamid=publish:r")] {
            #expect(PublishViewModel.samePublishingEndpoint(URL(string: pair.0), URL(string: pair.1)))
        }
        #expect(!PublishViewModel.samePublishingEndpoint(URL(string: "http://localhost/a/whip"), URL(string: "http://localhost/b/whip")))
        #expect(!PublishViewModel.samePublishingEndpoint(URL(string: "srt://localhost?streamid=publish:a"), URL(string: "srt://localhost?streamid=publish:b")))
        for equivalent in ["srt://localhost:9000/?streamid=publish:live/x", "srt://localhost:9000/ignored?mode=caller&streamid=publish:live/x", "srt://localhost:9000?streamid=publish:live/x&mode=client&latency=100"] {
            #expect(PublishViewModel.samePublishingEndpoint(URL(string: "srt://localhost:9000?streamid=publish:live/x"), URL(string: equivalent)))
        }
        #expect(!PublishViewModel.validPublishingEndpoint(URL(string: "srt://localhost?")!))
        #expect(PublishViewModel.additionalPublishingURL(server: "rtmp:///live", key: "second") == nil)
        #expect(PublishViewModel.additionalPublishingURL(server: "rtmp://localhost/live", key: "/") == nil)
    }

    @Test func protocolAudioSettingsDoNotMutatePreferences() async throws {
        await StreamSessionBuilderFactory.shared.register(RTMPSessionFactory())
        await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
        await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
        let preference = PreferenceViewModel()
        let previous = preference.audioFormat
        defer { preference.audioFormat = previous }
        for (endpoint, expected) in [("rtmp://127.0.0.1/live/test", AudioCodecSettings.Format.opus), ("rtmp://127.0.0.1/live/pcm", .aac), ("srt://127.0.0.1:19356?streamid=publish:test", AudioCodecSettings.Format.aac), ("http://127.0.0.1:19357/test/whip", .opus)] {
            let model = PublishViewModel()
            preference.audioFormat = endpoint.hasSuffix("/pcm") ? .pcm : (endpoint.hasPrefix("rtmp") ? expected : (expected == .aac ? .opus : .aac))
            let saved = preference.audioFormat
            model.destinations[0].encoding.audioFormat = saved
            #expect(await model.makeTestSession(endpoint: URL(string: endpoint)!))
            #expect(await model.testedAudioSettings?.format == expected)
            #expect(preference.audioFormat == saved)
            if endpoint.hasPrefix("http") {
                #expect(await model.testedVideoSettings?.profileLevel == AVVideoProfileLevelH264BaselineAutoLevel)
                #expect(await model.testedVideoSettings?.allowFrameReordering == false)
            }
            model.stopRunning()
            await model.awaitTestedShutdown()
        }
    }

    @Test func srtDeclaresOnlyTheAvailableSourceTracks() async {
        await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
        let preference = PreferenceViewModel()
        for hasAudio in [false, true] {
            let model = PublishViewModel()
            if hasAudio { model.prepareMcpTestSource() }
            #expect(await model.makeTestSession(endpoint: URL(string: "srt://127.0.0.1:19356?streamid=publish:test")!))
            #expect(await model.testedExpectedMedias == (hasAudio ? [.video, .audio] : [.video]))
            model.stopRunning()
            await model.awaitTestedShutdown()
        }
    }

    @Test func rejectsIncompatibleVideoAndPrematurePrimaryStart() async {
        await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
        await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
        let preference = PreferenceViewModel(), model = PublishViewModel()
        model.startPublishing(preference, endpoint: URL(string: "rtmp://127.0.0.1/live/test"))
        #expect(model.readyState == .closed)
        #expect(!model.isBusy)
        model.destinations[0].encoding.codec = .hevc
        #expect(await !model.makeTestSession(endpoint: URL(string: "http://127.0.0.1/test/whip")!))
        model.destinations[0].encoding.codec = .vp9
        #expect(await !model.makeTestSession(endpoint: URL(string: "srt://127.0.0.1:19356")!))
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

    @Test func leavingStopsSharedSourceAndOtherOutputsBeforeSlowCloseReturns() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        try await model.setSource(.testSignal, preference: preference)
        let first = model.destinations[0], second = model.addDestination()
        let slow = DelayedOutputCloseSession(uri: URL(string: "http://localhost/slow")!, mode: .publish, configuration: nil)
        let fast = DelayedOutputCloseSession(uri: URL(string: "http://localhost/fast")!, mode: .publish, configuration: nil)
        await model.installTestSession(slow, in: first)
        await model.installTestSession(fast, in: second)
        model.stopRunning()
        do {
            try await SampleMcpModelHooks.wait { second.state == .closed }
            #expect(await slow.closeStarted)
            #expect(await fast.closeStarted)
            for _ in 0..<500 {
            if await !model.mixer.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await !model.mixer.isRunning)
            #expect(first.state == .closing)
            await slow.releaseClose()
            await model.awaitTestedShutdown()
            #expect(!model.hasActiveDestinations)
        } catch {
            await slow.releaseClose()
            await model.awaitTestedShutdown()
            throw error
        }
    }

    @Test func deletingTheFirstOutputDoesNotTransferItsMcpEndpointToAnotherRow() {
        let model = PublishViewModel()
        let first = model.destinations[0], second = model.addDestination(), third = model.addDestination()
        second.server = "http://localhost/second/whip"
        second.encoding.videoBitRate = 900_000
        let endpoint = URL(string: "http://localhost/first/whip")!
        model.mcpURL = endpoint
        model.mcpConfiguration = HTTPSessionConfiguration()
        model.removeDestination(third)
        #expect(model.mcpURL == endpoint && model.mcpConfiguration != nil)
        model.removeDestination(first)
        #expect(model.destinations[0] === second)
        #expect(model.mcpURL == nil && model.mcpConfiguration == nil)
        #expect(second.server == "http://localhost/second/whip" && second.encoding.videoBitRate == 900_000)
        model.mcpURL = endpoint
        model.removeDestination(second) // The final row is retained, with its override intact.
        #expect(model.destinations.count == 1 && model.mcpURL == endpoint)
    }

    @Test func explicitPublishPresetUpdatesTheFirstRowWithoutChangingEncoders() {
        let model = PublishViewModel()
        let first = model.destinations[0], second = model.addDestination()
        first.encoding.videoBitRate = 700_000
        first.encoding.resolution = .sd480
        second.server = "srt://localhost:9000?streamid=publish:second"
        model.mcpURL = URL(string: "http://localhost/old/whip")
        model.mcpConfiguration = HTTPSessionConfiguration()
        let preset = URL(string: "http://localhost/new/whip")!
        #expect(model.applyPublishingPreset(preset))
        #expect(first.server == preset.absoluteString)
        #expect(first.encoding.videoBitRate == 700_000 && first.encoding.resolution == .sd480)
        #expect(second.server == "srt://localhost:9000?streamid=publish:second")
        #expect(model.mcpURL == nil && model.mcpConfiguration == nil)
    }

    @Test func arbitraryOutputsOwnIndependentSettingsAndStableIdentity() {
        let model = PublishViewModel()
        for _ in 0..<15 { model.addDestination() }
        #expect(model.destinations.count == 16)
        let retained = model.destinations[9]
        retained.encoding.videoBitRate = 800_000
        retained.encoding.resolution = .sd480
        retained.encoding.frameRate = .fps15
        retained.encoding.audioFormat = .opus
        #expect(model.destinations[0].encoding.videoBitRate == 2_500_000)
        #expect(model.destinations[0].encoding.resolution == .hd720)
        model.removeDestination(model.destinations[2])
        #expect(model.destinations.contains { $0 === retained })
        #expect(retained.encoding.audioFormat == .opus)
        for output in Array(model.destinations.dropFirst()) { model.removeDestination(output) }
        model.removeDestination(model.destinations[0])
        #expect(model.destinations.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAISHINKIT_N_OUTPUTS_TEST"] == "1"))
    func threeProtocolsUseIndependentEncodersAndSurviveRemoval() async throws {
        await StreamSessionBuilderFactory.shared.register(RTMPSessionFactory())
        await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
        await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
        let model = PublishViewModel(), preference = PreferenceViewModel()
        try await model.setSource(.testSignal, preference: preference)
        let rtmp = model.destinations[0], srt = model.addDestination(), whip = model.addDestination()
        let suffix = UUID().uuidString
        rtmp.server = "rtmp://127.0.0.1:19355/live"; rtmp.streamKey = "n-rtmp-\(suffix)"
        rtmp.encoding.resolution = .sd480; rtmp.encoding.frameRate = .fps15
        rtmp.encoding.videoBitRate = 600_000; rtmp.encoding.audioBitRate = 64_000
        srt.server = "srt://127.0.0.1:19356?streamid=publish:live/n-srt-\(suffix)"
        srt.encoding.resolution = .hd720; srt.encoding.frameRate = .fps30
        srt.encoding.videoBitRate = 1_400_000; srt.encoding.audioBitRate = 96_000
        whip.server = "http://127.0.0.1:19357/live/n-whip-\(suffix)/whip"
        whip.encoding.resolution = .sd480; whip.encoding.frameRate = .fps30
        whip.encoding.videoBitRate = 900_000; whip.encoding.audioBitRate = 80_000
        do {
            for output in model.destinations { model.startPublishing(output) }
            try await SampleMcpModelHooks.wait { model.destinations.allSatisfy { $0.state == .open } }
            let rtmpSettings = try #require(await model.testedSettings(rtmp))
            let srtSettings = try #require(await model.testedSettings(srt))
            let whipSettings = try #require(await model.testedSettings(whip))
            #expect(rtmpSettings.1.videoSize == OutputResolution.sd480.size)
            #expect(rtmpSettings.1.expectedFrameRate == 15)
            #expect(srtSettings.1.bitRate == 1_400_000 && srtSettings.0.bitRate == 96_000)
            #expect(whipSettings.0.format == .opus && whipSettings.0.bitRate == 80_000)
            print("N_OUTPUT_PATHS n-rtmp-\(suffix) n-srt-\(suffix) n-whip-\(suffix)")
            model.removeDestination(srt)
            #expect(model.destinations.count == 3)
            let extra = model.addDestination()
            extra.server = "http://127.0.0.1:1/failed/whip"
            model.startPublishing(extra)
            try await SampleMcpModelHooks.wait { extra.state == .closed }
            #expect(extra.issue != nil)
            model.removeDestination(extra)
            try await Task.sleep(for: .seconds(30))
            model.stopPublishing(srt)
            try await SampleMcpModelHooks.wait { srt.state == .closed }
            model.removeDestination(srt)
            #expect(model.destinations.count == 2)
            #expect(rtmp.state == .open && whip.state == .open)
            try await Task.sleep(for: .seconds(10))
            model.stopAllPublishing()
            try await SampleMcpModelHooks.wait { !model.hasActiveDestinations }
            model.stopRunning()
            await model.awaitTestedShutdown()
        } catch {
            model.stopRunning(); await model.awaitTestedShutdown(); throw error
        }
    }

    // Set HAISHINKIT_DUAL_RTMP_TEST=1 with a permissive local MediaMTX on RTMP port 19355.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAISHINKIT_DUAL_RTMP_TEST"] == "1"))
    func stopsEitherDestinationWithoutStoppingTheOther() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        await StreamSessionBuilderFactory.shared.register(RTMPSessionFactory())
        let previousAudioFormat = preference.audioFormat
        defer { preference.audioFormat = previousAudioFormat }
        preference.audioFormat = .aac
        try await model.setSource(.testSignal, preference: preference)
        let second = model.addDestination()
        let suffix = UUID().uuidString
        let base = "rtmp://127.0.0.1:19355/live"
        let secondProtocol = ProcessInfo.processInfo.environment["HAISHINKIT_SECOND_PROTOCOL"] ?? "rtmp"
        let primary = try #require(URL(string: "\(base)/primary-\(suffix)"))
        second.server = secondProtocol == "srt" ? "srt://127.0.0.1:19356?streamid=publish:live/secondary-\(suffix)" : secondProtocol == "whip" ? "http://127.0.0.1:19357/live/secondary-\(suffix)/whip" : base
        await StreamSessionBuilderFactory.shared.register(SRTSessionFactory())
        await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
        second.streamKey = "secondary-\(suffix)"
        do {
            model.startPublishing(preference, endpoint: primary)
            model.startPublishing(second)
            try await SampleMcpModelHooks.wait { model.readyState == .open && second.state == .open && !model.isBusy }
            print("DUAL_RTMP_PATHS primary-\(suffix) secondary-\(suffix)")
            try await Task.sleep(for: .seconds(30))

            model.stopPublishing(second)
            try await SampleMcpModelHooks.wait { second.state == .closed }
            #expect(model.readyState == .open)
            let secondServer = second.server
            second.server = "http://127.0.0.1:1/unavailable/whip"
            model.startPublishing(second)
            try await SampleMcpModelHooks.wait { second.state == .closed }
            #expect(second.issue != nil)
            #expect(model.readyState == .open)
            second.server = base
            second.streamKey = "primary-\(suffix)"
            model.startPublishing(second)
            #expect(second.state == .closed)
            #expect(second.issue != nil)
            second.streamKey = "secondary-\(suffix)"
            second.server = secondServer
            try await Task.sleep(for: .seconds(2))

            model.startPublishing(second)
            try await SampleMcpModelHooks.wait { second.state == .open }
            model.stopPublishing()
            try await SampleMcpModelHooks.wait { model.readyState == .closed && !model.isBusy }
            #expect(second.state == .open)
            #expect(model.overallReadyState == .open)
            #expect(model.destinations[0].networkReport == nil && model.destinations[0].measuredFPS == nil && model.destinations[0].activeEncodingDescription == nil)
            #expect(model.hasActiveDestinations)
            try await Task.sleep(for: .seconds(10))

            model.stopRunning()
            await model.awaitTestedShutdown()
            #expect(!model.hasActiveDestinations)
        } catch {
            model.stopRunning()
            await model.awaitTestedShutdown()
            throw error
        }
    }

    @Test func sceneSurvivesInterruptedReturnFromSignal() async throws {
        _ = NSApplication.shared
        let model = PublishViewModel(), preference = PreferenceViewModel()
        await model.sceneEditor.start()
        model.sceneEditor.addLayer(.text)
        await model.sceneEditor.waitForOperation()
        let expected = model.sceneEditor.scene.layers.map(\.id)
        #expect(!expected.isEmpty)
        try await model.setSource(.testSignal,preference:preference)
        SampleMcpModelHooks.holdCamera = true
        let change = Task { try await model.setSource(.camera,preference:preference) }
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.cameraWaiting }
        model.stopRunning()
        SampleMcpModelHooks.camera?.resume(); SampleMcpModelHooks.camera = nil
        _ = try? await change.value
        await model.awaitTestedShutdown()
        #expect(model.sceneEditor.scene.layers.map(\.id) == expected)
        #expect(!model.testedRunning)
        SampleMcpModelHooks.holdCamera = false
        try? FileManager.default.removeItem(at:SampleMcpModelHooks.root)
    }
    @Test func leavingDuringSourceShutdownCannotRestart() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        SampleMcpModelHooks.holdStop = true
        model.holdTestedShutdown()
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.shutdownWaiting }
        let change = Task { try await model.setSource(.testSignal,preference:preference) }
        try await Task.sleep(for:.milliseconds(20))
        model.stopRunning()
        SampleMcpModelHooks.shutdown?.resume(); SampleMcpModelHooks.shutdown = nil
        _ = try? await change.value
        await model.awaitTestedShutdown()
        #expect(model.source == .camera)
        #expect(!model.testedRunning)
        SampleMcpModelHooks.holdStop = false
    }
    @Test func leavingDuringRecordingStartRollsBackRecorder() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        try await model.setSource(.testSignal,preference:preference)
        SampleMcpModelHooks.holdRecord = true
        let start = Task { try await model.recordSignal(start:true) }
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.recordWaiting }
        model.stopRunning()
        SampleMcpModelHooks.record?.resume(); SampleMcpModelHooks.record = nil
        _ = try? await start.value
        await model.awaitTestedShutdown()
        #expect(!model.isRecordingSignal)
        #expect(await !model.testedRecorderRunning)
        #expect(!model.testedRunning)
        SampleMcpModelHooks.holdRecord = false
    }
    @Test func testSignalUsesIndependentStereoChannelsForWHIP() async throws {
        await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
        let model = PublishViewModel(), preference = PreferenceViewModel()
        let previous = preference.audioFormat
        defer { preference.audioFormat = previous }
        preference.audioFormat = .opus
        model.prepareMcpTestSource()
        #expect(await model.makeTestSession(endpoint:URL(string:"http://127.0.0.1:1/unused/whip")!))
        let settings = await model.testedAudioSettings
        #expect(settings?.channelMap == [0,1])
        #expect(settings?.downmix == false)
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

    @Test func previewCannotStartWhileSignalRecorderIsStarting() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        try await model.setSource(.testSignal, preference: preference)
        SampleMcpModelHooks.holdRecord = true
        let start = Task { try await model.recordSignal(start: true) }
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.recordWaiting }
        #expect(!model.canRecordPreview)
        await model.startPreviewRecording(includeAudio: true)
        #expect(!model.recording.isActive)
        SampleMcpModelHooks.record?.resume(); SampleMcpModelHooks.record = nil
        _ = try? await start.value
        SampleMcpModelHooks.holdRecord = false
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

    @Test func noConfiguredAudioStillSavesVideo() async throws {
        _ = NSApplication.shared
        let model = PublishViewModel(), preference = PreferenceViewModel()
        model.startRunning(preference)
        try await SampleMcpModelHooks.wait { model.testedRunning && !model.captureIsStarting }
        #expect(model.configuredAudioTracks.isEmpty && !model.canRecordAudio)
        var settings = await model.mixer.videoMixerSettings; settings.mode = .offscreen
        await model.mixer.setVideoMixerSettings(settings)
        let screen = await model.mixer.screen
        await Task { @ScreenActor in
            screen.size = CGSize(width: 320, height: 180)
            let signal = TestSignalScreenObject(); signal.size = screen.size
            try? screen.addChild(signal)
        }.value
        await model.mixer.startRunning()
        await model.startPreviewRecording(includeAudio: true)
        try await SampleMcpModelHooks.wait { model.recording.state == .recording }
        try await Task.sleep(for: .seconds(1))
        // Requesting camera access while recording must not restart this source.
        model.requestCameraAccess(preference)
        #expect(model.recording.state == .recording && model.testedRunning)
        await model.recording.finish()
        let url = try #require(model.recording.latestFile)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).isEmpty)
        #expect(try await !AVURLAsset(url: url).loadTracks(withMediaType: .video).isEmpty)
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

    @Test func inputChangesDuringRecordingPreparationCannotUseStaleAudioState() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        model.startRunning(preference)
        try await SampleMcpModelHooks.wait { model.testedRunning && !model.captureIsStarting }
        model.setTestedAudioTracks([0])
        #expect(model.canRecordAudio && model.canRecordPreview)
        SampleMcpModelHooks.holdCanvas = true
        let recording = Task { await model.startPreviewRecording(includeAudio: true) }
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.canvasWaiting }
        SampleMcpModelHooks.holdInputs = true
        model.updateCaptureInputs(preference)
        #expect(!model.canRecordPreview && !model.canRecordAudio)
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.inputsWaiting }
        SampleMcpModelHooks.canvas?.resume(); SampleMcpModelHooks.canvas = nil
        await recording.value
        #expect(!model.recording.isActive)
        SampleMcpModelHooks.inputs?.resume(); SampleMcpModelHooks.inputs = nil
        await model.awaitTestedInputs()
        SampleMcpModelHooks.holdInputs = false; SampleMcpModelHooks.holdCanvas = false
        #expect(!model.canRecordAudio && model.canRecordPreview)
        model.stopRunning(); await model.awaitTestedShutdown()
    }

}

@Suite(.serialized) @MainActor struct MacRecordingTests {
    @Test func cancelledStartDoesNotLeaveRecordingActive() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = MacRecordingController(directory: directory)
        recording.start(mixer: MediaMixer(), size: CGSize(width: 320, height: 180), audio: false, dynamicRange: .sdr)
        await recording.finish()
        #expect(!recording.isActive)
        #expect(recording.latestFile == nil)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) ?? true)
    }

    @Test func recordingWithoutFramesReportsFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = MacRecordingController(directory: directory)
        recording.start(mixer: MediaMixer(), size: CGSize(width: 320, height: 180), audio: false, dynamicRange: .sdr)
        try await SampleMcpModelHooks.wait { recording.state == .recording }
        await recording.finish()
        #expect(!recording.isActive)
        #expect(recording.latestFile == nil)
        #expect(recording.issue != nil)
    }

    @Test func recordsCanvasAndStereoAudioThenVideoOnly() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mixer = MediaMixer(multiTrackAudioMixingEnabled: true)
        var video = await mixer.videoMixerSettings; video.mode = .offscreen
        await mixer.setVideoMixerSettings(video)
        await mixer.setAudioMixerSettings(.init(sampleRate: 48_000, channels: 2))
        let screen = await mixer.screen
        await Task { @ScreenActor in
            screen.size = CGSize(width: 320, height: 180)
            let object = TestSignalScreenObject(); object.size = screen.size
            try? screen.addChild(object)
        }.value
        await mixer.startRunning()
        let signal = ExampleTestSignal()
        try signal.start(mixer: mixer)
        // A second, independently clocked mono input exercises resampling and actual summation.
        let secondInput = Task {
            let format = AVAudioFormat(standardFormatWithSampleRate: 96_000, channels: 1)!
            let start = CMClock.hostTimeClock.time.seconds
            let clock = ContinuousClock()
            let started = clock.now
            var frame: Int64 = 0
            while !Task.isCancelled {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960)!
                buffer.frameLength = 960
                for index in 0..<960 {
                    buffer.floatChannelData![0][index] = Float(sin(2 * .pi * 1320 * Double(frame * 960 + Int64(index)) / 96_000) * 0.08)
                }
                await mixer.append(buffer, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start + Double(frame) / 100), sampleTime: frame * 960, atRate: 96_000), track: 3)
                frame += 1
                do { try await clock.sleep(until: started.advanced(by: .milliseconds(frame * 10))) } catch { return }
            }
        }
        defer { secondInput.cancel() }
        let recording = MacRecordingController(directory: directory)
        var previous: URL?
        for audio in [true, false] {
            recording.start(mixer: mixer, size: CGSize(width: 320, height: 180), audio: audio, dynamicRange: .sdr)
            try await SampleMcpModelHooks.wait { recording.state == .recording }
            try await Task.sleep(for: .seconds(2))
            if audio {
                await MacRecordingController.finishActiveRecordings()
            } else {
                signal.stop()
                await mixer.stopRunning()
                try await SampleMcpModelHooks.wait { !recording.isActive }
            }
            let url = try #require(recording.latestFile)
            #expect(url != previous)
            #expect((recording.issue == nil) == audio)
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 180))
            let formats = try await track.load(.formatDescriptions)
            #expect(formats.first?.mediaSubType == .h264)
            let videoReader = try AVAssetReader(asset: asset)
            let decodedVideo = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            videoReader.add(decodedVideo); #expect(videoReader.startReading())
            var firstImage: Data?; var moving = false
            while let sample = decodedVideo.copyNextSampleBuffer(), let image = sample.imageBuffer {
                CVPixelBufferLockBaseAddress(image, .readOnly)
                let pixels = Data(bytes: CVPixelBufferGetBaseAddress(image)!, count: CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image))
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
                if let firstImage, firstImage != pixels { moving = true; break }
                firstImage = pixels
            }
            #expect(moving)
            videoReader.cancelReading()
            let audios = try await asset.loadTracks(withMediaType: .audio)
            #expect(audios.isEmpty == !audio)
            if let audioTrack = audios.first {
                let descriptions = try await audioTrack.load(.formatDescriptions)
                let audioDescription = try #require(descriptions.first)
                let format = try #require(audioDescription.audioStreamBasicDescription)
                #expect(format.mSampleRate == 48_000 && format.mChannelsPerFrame == 2)
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false
                ])
                reader.add(output); #expect(reader.startReading())
                var power: Double = 0; var samples = 0
                var sine: Double = 0; var cosine: Double = 0; var frames = 0
                var secondToneAmplitude: Double = 0
                while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
                    let length = block.dataLength
                    var values = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
                    _ = values.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                    power += values.reduce(0) { $0 + Double($1 * $1) }; samples += values.count
                    for index in stride(from: 0, to: values.count, by: 2) {
                        let phase = 2 * Double.pi * 1320 * Double(frames) / 48_000
                        sine += Double(values[index]) * sin(phase)
                        cosine += Double(values[index]) * cos(phase)
                        frames += 1
                        if frames == 4800 {
                            secondToneAmplitude = max(secondToneAmplitude, 2 * hypot(sine, cosine) / Double(frames))
                            frames = 0; sine = 0; cosine = 0
                        }
                    }
                }
                #expect(samples > 0 && power / Double(max(1, samples)) > 0.00001)
                #expect(secondToneAmplitude > 0.01)
            }
            previous = url
        }
        signal.stop()
        await mixer.stopRunning()
    }

    @Test func deviceChoicesSurviveReopeningWithoutImplicitFallback() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let devices = MacCaptureDevices(defaults: defaults)
        devices.selectAudio("disconnected-usb-audio"); devices.selectVideo("disconnected-usb-video")
        devices.addInput(.video); devices.addInput(.audio)
        devices.setAdditional([.init(id: 1, deviceID: "second-camera"), .init(id: 3, deviceID: "third-camera")], type: .video)
        devices.setAdditional([.init(id: 2, deviceID: "second-microphone")], type: .audio)
        let restored = MacCaptureDevices(defaults: defaults)
        #expect(restored.audioID == "disconnected-usb-audio")
        #expect(restored.videoID == "disconnected-usb-video")
        #expect(restored.videoInputs.map(\.id) == [0, 1, 3])
        #expect(restored.audioInputs.map(\.id) == [0, 2])
        #expect(restored.additionalAudios.first?.deviceID == "second-microphone")
        var layer = StudioLayer(kind: .input, name: "Camera 3")
        layer.captureTrack = 3
        let node = try? SceneSnapshotCodec.node(layer)
        #expect(node?.elements["track"] == "3")
        layer.snapshotData = node.flatMap { try? SceneSnapshotCodec.encode($0) }; layer.inputTrack = nil
        #expect(layer.captureTrack == 3)
        #expect(MacCaptureDevices.resolve(MacCaptureDevices.none, type: .audio) == nil)
        restored.selectAudio(MacCaptureDevices.none)
        #expect(!defaults.bool(forKey: "macos.capture.microphoneEnabled"))
    }
}

@MainActor private final class FakeScreenSharingSession: ScreenSharingSession {
    var stream: SCStream? { nil }
    let frames: AsyncStream<ScreenSharingFrame>
    let continuation: AsyncStream<ScreenSharingFrame>.Continuation
    var didStop: ((Error) -> Void)?
    var starts = 0, stops = 0, changes = 0
    var rates: [Int] = []
    var holdStart = false
    var started: CheckedContinuation<Void, Never>?
    var fails = false
    init() { let channel = AsyncStream<ScreenSharingFrame>.makeStream(); frames = channel.stream; continuation = channel.continuation }
    func start() async throws {
        starts += 1
        if holdStart { await withCheckedContinuation { started = $0 } }
        if fails { throw CocoaError(.fileReadUnknown) }
    }
    func update(_ filter: SCContentFilter) async throws { changes += 1 }
    func setFrameRate(_ value: Int) async throws { rates.append(value) }
    func stop() async throws { stops += 1; continuation.finish() }
}

private final class CompositionColorProbe: MediaMixerOutput, @unchecked Sendable {
    let videoTrackId: UInt8? = .max
    let audioTrackId: UInt8? = nil
    private let lock = NSLock()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var latest: (blue: UInt8, green: UInt8, red: UInt8)?
    var color: (blue: UInt8, green: UInt8, red: UInt8)? { lock.lock(); defer { lock.unlock() }; return latest }
    func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        guard let image = sampleBuffer.imageBuffer else { return }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes {
            context.render(CIImage(cvPixelBuffer: image), toBitmap: $0.baseAddress!, rowBytes: 4,
                           bounds: CGRect(x: CVPixelBufferGetWidth(image) / 2, y: CVPixelBufferGetHeight(image) / 2, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        lock.lock(); latest = (pixel[2], pixel[1], pixel[0]); lock.unlock()
    }
    func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}
    func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async {}
}

@Suite(.serialized) @MainActor struct MacScreenSharingTests {
    @Test func staticSharingSurvivesLateLayerInstallationAndTrackRebinding() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: name) }
        let mixer = MediaMixer()
        let editor = SceneEditorModel(mixer: mixer, defaults: defaults, sceneDirectory: root.appendingPathComponent("Scenes"), mediaDirectory: root.appendingPathComponent("Media"))
        await editor.start()
        // SwiftPM's test runner does not bundle the sample app's Lottie asset.
        if let cat = editor.scene.layers.first(where: { $0.kind == .cat }) {
            editor.errorMessage = nil
            editor.removeLayer(cat.id); await editor.waitForOperation()
        }
        try #require(editor.errorMessage == nil)
        let screen = await mixer.screen
        let siblingID = editor.scene.layers[0].id
        let sibling = await Task { @ScreenActor in screen.findById(siblingID) }.value
        var settings = await mixer.videoMixerSettings; settings.mode = .offscreen
        await mixer.setVideoMixerSettings(settings)
        await mixer.startRunning()
        let probe = CompositionColorProbe(); await mixer.addOutput(probe)
        let session = FakeScreenSharingSession()
        let source = ScreenCaptureSource(mixer: mixer) { _, _ in session }
        await source.add(SCContentFilter())
        let frame = try #require(ScreenCaptureSource.blackFrame()), image = try #require(frame.imageBuffer)
        CVPixelBufferLockBaseAddress(image, [])
        for y in 0..<CVPixelBufferGetHeight(image) {
            let row = CVPixelBufferGetBaseAddress(image)!.advanced(by: y * CVPixelBufferGetBytesPerRow(image)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<CVPixelBufferGetWidth(image) { row[x * 4] = 255; row[x * 4 + 3] = 255 }
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        session.continuation.yield(.image(frame)) // An unchanged window produces just one complete frame.
        try await Task.sleep(for: .milliseconds(100))
        editor.addLayer(.input, inputTrack: 1); await editor.waitForOperation()
        var layer = try #require(editor.selectedLayer)
        layer.x = 0; layer.y = 0; layer.width = 1280; layer.height = 720
        editor.updateLayer(layer); await editor.waitForOperation()
        try await SampleMcpModelHooks.wait { (probe.color?.blue ?? 0) > 200 && (probe.color?.red ?? 255) < 40 }
        layer.captureTrack = 7
        editor.updateLayer(layer); await editor.waitForOperation()
        #expect(await Task { @ScreenActor in screen.findById(siblingID) === sibling }.value)
        try await SampleMcpModelHooks.wait { (probe.color?.blue ?? 255) < 40 }
        layer.captureTrack = 1
        editor.updateLayer(layer); await editor.waitForOperation()
        try await SampleMcpModelHooks.wait { (probe.color?.blue ?? 0) > 200 }
        session.continuation.yield(.blank)
        try await SampleMcpModelHooks.wait { (probe.color?.blue ?? 255) < 40 }
        // Explicit display blanking must not replay its old desktop into a new object.
        layer.captureTrack = 7; editor.updateLayer(layer); await editor.waitForOperation()
        layer.captureTrack = 1; editor.updateLayer(layer); await editor.waitForOperation()
        try await Task.sleep(for: .milliseconds(1200))
        #expect((probe.color?.blue ?? 255) < 40)
        await source.stop()
        try await SampleMcpModelHooks.wait { (probe.color?.blue ?? 255) < 40 }
        try await Task.sleep(for: .milliseconds(1200))
        #expect((probe.color?.blue ?? 255) < 40)
        await editor.stop(); await mixer.removeOutput(probe); await mixer.stopRunning()
    }
    @Test func independentTracksUpdateAndStopSeparately() async throws {
        var sessions: [FakeScreenSharingSession] = []
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in
            let session = FakeScreenSharingSession(); sessions.append(session); return session
        }
        source.reservedTracks = [0, 1, 3]
        await source.add(SCContentFilter()); await source.add(SCContentFilter())
        #expect(source.sharings.map(\.track) == [2, 4])
        let first = source.sharings[0].id, second = source.sharings[1].id
        await source.change(id: second, filter: SCContentFilter())
        #expect(sessions[0].changes == 0 && sessions[1].changes == 1)
        source.setFrameRate(60)
        try await SampleMcpModelHooks.wait { sessions.allSatisfy { $0.rates == [60] } }
        await source.stop(id: first)
        #expect(sessions[0].stops == 1 && sessions[1].stops == 0)
        #expect(source.sharings.map(\.id) == [second])
        await source.stop()
        #expect(sessions[1].stops == 1 && !source.isCapturing)
    }

    @Test func stoppingPendingStartCannotReviveItOrReuseItsTrack() async throws {
        let pending = FakeScreenSharingSession(); pending.holdStart = true
        var count = 0
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in
            count += 1; return count == 1 ? pending : FakeScreenSharingSession()
        }
        let adding = Task { await source.add(SCContentFilter()) }
        try await SampleMcpModelHooks.wait { pending.started != nil }
        let id = source.sharings[0].id
        let change = Task { await source.change(id: id, filter: SCContentFilter()) }
        await Task.yield()
        let stop = Task { await source.stop(id: id) }
        try await SampleMcpModelHooks.wait { source.sharings.isEmpty }
        await source.add(SCContentFilter())
        #expect(source.sharings.map(\.track) == [2])
        pending.started?.resume(); pending.started = nil
        await adding.value; await stop.value
        await change.value
        #expect(pending.stops == 1)
        #expect(pending.changes == 0)
        #expect(source.sharings.map(\.track) == [2])
        await source.stop()
    }

    @Test func oneFailedCaptureDoesNotStopTheOthers() async throws {
        let first = FakeScreenSharingSession(), failed = FakeScreenSharingSession()
        failed.fails = true
        var count = 0
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in count += 1; return count == 1 ? first : failed }
        await source.add(SCContentFilter()); await source.add(SCContentFilter())
        #expect(source.sharings.count == 1 && source.isCapturing)
        #expect(first.stops == 0 && failed.stops == 1 && source.errorMessage != nil)
        first.didStop?(CocoaError(.fileReadUnknown))
        try await SampleMcpModelHooks.wait { !source.isCapturing && first.stops == 1 }
        await source.stop()
    }

    @Test func shutdownAwaitsStartsAndRejectsLateSelections() async throws {
        let session = FakeScreenSharingSession(); session.holdStart = true
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in session }
        let adding = Task { await source.add(SCContentFilter()) }
        try await SampleMcpModelHooks.wait { session.started != nil }
        let stop = Task { await source.stop() }
        try await SampleMcpModelHooks.wait { source.isBusy && source.sharings.isEmpty }
        let secondStop = Task { await source.stop() }
        await source.add(SCContentFilter())
        #expect(source.sharings.isEmpty)
        session.started?.resume(); session.started = nil
        await adding.value; await stop.value; await secondStop.value
        #expect(!source.isBusy && !source.isCapturing && session.stops == 1)
        await source.add(SCContentFilter())
        #expect(source.sharings.isEmpty)
    }

    @Test func cameraAllocationAvoidsSharingTracks() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let devices = MacCaptureDevices(defaults: defaults)
        devices.addInput(.video, excluding: [1, 2, 4])
        #expect(devices.additionalVideos.map(\.id) == [3])
    }

    @Test func shutdownWaitsForAnIndividualStopAlreadyInProgress() async throws {
        let session = FakeScreenSharingSession(); session.holdStart = true
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in session }
        let adding = Task { await source.add(SCContentFilter()) }
        try await SampleMcpModelHooks.wait { session.started != nil }
        let id = source.sharings[0].id
        let individualStop = Task { await source.stop(id: id) }
        try await SampleMcpModelHooks.wait { source.sharings.isEmpty }
        let allStop = Task { await source.stop() }
        try await SampleMcpModelHooks.wait { source.isBusy }
        #expect(source.trackIDs == [1])
        session.started?.resume(); session.started = nil
        await adding.value; await individualStop.value; await allStop.value
        #expect(session.stops == 1 && source.trackIDs.isEmpty && !source.isBusy)
    }
}
