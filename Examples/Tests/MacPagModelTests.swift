import Foundation
import HaishinKit
import PAGHaishinKit
import Testing

@MainActor
enum PagSceneTestHooks {
    static var holdRelease = false
    static var releaseWaiting = false
    private static var continuation: CheckedContinuation<Void, Never>?

    static func beforeRelease() async {
        guard holdRelease else { return }
        releaseWaiting = true
        await withCheckedContinuation { continuation = $0 }
        releaseWaiting = false
    }

    static func resume() {
        holdRelease = false
        continuation?.resume()
        continuation = nil
    }
}

@Suite(.serialized)
@MainActor
struct MacPagModelTests {
    private func withModel(_ action: (SceneEditorModel, MediaMixer) async throws -> Void) async throws {
        let fixture = try #require(ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"])
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            PagSceneTestHooks.resume()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let first = StudioScene(id: "pag-scene-one", name: "One", layers: [StudioLayer(id: "pag-input", kind: .input, name: "Input")])
        let second = StudioScene(id: "pag-scene-two", name: "Two", layers: [StudioLayer(id: "pag-target", kind: .text, name: "Target")])
        defaults.set(try JSONEncoder().encode([first, second]), forKey: "macos.studio.scenes.v1")
        let mixer = MediaMixer(captureSessionMode: .manual)
        let model = SceneEditorModel(mixer: mixer, defaults: defaults, sceneDirectory: root.appendingPathComponent("scenes"), mediaDirectory: root.appendingPathComponent("media"))
        await model.start()
        model.stopPAGTestPolling()
        model.addPAG(URL(fileURLWithPath: fixture))
        do {
            try await SampleMcpModelHooks.wait { !model.busy }
            #expect(model.pagFilename != nil)
            try await action(model, mixer)
        } catch {
            PagSceneTestHooks.resume()
            await model.stop()
            throw error
        }
        await model.stop()
    }

    @Test
    func sameSceneEditsKeepPAGAboveCaptureWithoutReplacingIt() async throws {
        try await withModel { model, mixer in
            let original = await mixer.screen.findById("example-overlay-pag")
            model.addLayer(.text)
            try await SampleMcpModelHooks.wait { !model.busy }
            let result = await Task { @ScreenActor in
                let screen = mixer.screen
                return (ScreenObjectSnapshotFactory().make(screen).children.last?.type, screen.findById("example-overlay-pag") === original)
            }.value
            #expect(result.0 == "pag")
            #expect(result.1)
        }
    }

    @Test
    func newSceneIsCommittedBeforeWaitingForOldPAGRelease() async throws {
        try await withModel { model, mixer in
            PagSceneTestHooks.holdRelease = true
            model.selectScene("pag-scene-two")
            try await SampleMcpModelHooks.wait { PagSceneTestHooks.releaseWaiting }
            let ids = await Task { @ScreenActor in ScreenObjectSnapshotFactory().make(mixer.screen).children.map(\.id) }.value
            #expect(ids.contains("pag-target"))
            #expect(!ids.contains("pag-input"))
            #expect(!ids.contains("example-overlay-pag"))
            PagSceneTestHooks.resume()
            try await SampleMcpModelHooks.wait { !model.busy }
        }
    }
@Test
func previewDeletionCannotBeUndoneByAnImmediateSceneEdit() async throws {
    try await withModel { model, mixer in
        await Task { @ScreenActor in
            let screen = mixer.screen
            let overlay = screen.findById("example-overlay-pag") as? PAGHaishinKit.PAGScreenObject
            await overlay?.close()
            screen.removeChild(overlay)
        }.value
        // No polling turn may clear the renderer's pointer before this edit.
        model.addLayer(.text)
        try await SampleMcpModelHooks.wait { !model.busy }
        let types = await Task { @ScreenActor in ScreenObjectSnapshotFactory().make(mixer.screen).children.map(\.type) }.value
        #expect(!types.contains("pag"))
        let document = await model.sceneDocument()
        #expect(document != nil)
    }
}

@Test
func replacingPAGInHiddenSceneNeverExposesTheFirstFrame() async throws {
    try await withModel { model, mixer in
        model.setSceneVisible(false)
        try await SampleMcpModelHooks.wait { !model.busy }
        PagSceneTestHooks.holdRelease = true
        let fixture = try #require(ProcessInfo.processInfo.environment["PAG_TEST_FIXTURE"])
        model.addPAG(URL(fileURLWithPath: fixture))
        try await SampleMcpModelHooks.wait { PagSceneTestHooks.releaseWaiting }
        let visible = await Task { @ScreenActor in mixer.screen.findById("example-overlay-pag")?.isVisible }.value
        #expect(visible == false)
        PagSceneTestHooks.resume()
        try await SampleMcpModelHooks.wait { !model.busy }
    }
}

}
