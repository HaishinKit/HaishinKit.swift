import AppKit
import Foundation
import HaishinKit
import RTCHaishinKit
import Testing

struct ModelTestLogger: Sendable { func error<T>(_ value: T) {} }
let logger = ModelTestLogger()

@MainActor enum SampleMcpModelHooks {
    static var root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static var defaults = UserDefaults(suiteName: UUID().uuidString)!
    static var cameraWaiting = false, recordWaiting = false, shutdownWaiting = false
    static var holdCamera = false, holdRecord = false, holdStop = false
    static var camera: CheckedContinuation<Void,Never>?, record: CheckedContinuation<Void,Never>?, shutdown: CheckedContinuation<Void,Never>?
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

@Suite(.serialized) @MainActor struct MacMcpModelTests {
    @Test func queryCompositionDoesNotSavePreferences() {
        for scheme in ["rtmp","rtmps"] {
            #expect(PreferenceViewModel.makeURL(uri:"\(scheme)://localhost/live?token=t",streamName:"camera?quality=hd")?.absoluteString == "\(scheme)://localhost/live/camera?token=t&quality=hd")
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
        #expect(await model.makeSession(preference,endpoint:URL(string:"http://127.0.0.1:1/unused/whip")))
        let settings = await model.testedAudioSettings
        #expect(settings?.channelMap == [0,1])
        #expect(settings?.downmix == false)
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

}
