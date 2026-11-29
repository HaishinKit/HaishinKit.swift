import Foundation
import HaishinKit

// Standalone regression harness: compile alongside macOS/SceneEditorModel.swift,
// macOS/SceneFile.swift and SampleLottie.swift, linking the Debug SDK products.
// The scene editor only needs the no-effect selection for these geometry checks.
enum VideoEffectItem {
    case none
    func makeVideoEffect() -> (any VideoEffect)? { nil }
}

@main
struct MacWebScenePreviewChecks {
    @MainActor
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "web-preview-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let layers = (0..<2).map { index in
            StudioLayer(id: "web-\(index)", kind: .webView, name: "Web \(index)", x: 0, y: 0, width: 1920, height: 1080)
        }
        let scene = StudioScene(name: "Preview regression", layers: layers, canvasWidth: 3840, canvasHeight: 2160)
        defaults.set(try JSONEncoder().encode([scene]), forKey: "macos.studio.scenes.v1")
        defaults.set(scene.id, forKey: "macos.studio.scenes.v1.selection")
        let mixer = MediaMixer()
        let editor = SceneEditorModel(mixer: mixer, defaults: defaults, sceneDirectory: directory.appendingPathComponent("scenes"), mediaDirectory: directory.appendingPathComponent("media"))
        await editor.start()
        precondition(editor.errorMessage == nil, "Scene installation failed")
        let web = await mixer.screen.findById("web-0")!
        await Task { @ScreenActor in web.size = CGSize(width: 3840, height: 2160) }.value
        await editor.synchronize()
        precondition(editor.scene.layers[0].width == 1920, "Invalid preview geometry was committed")
        let restored = await web.size
        precondition(restored == CGSize(width: 1920, height: 1080), "Invalid renderer geometry was not restored")
        precondition(editor.errorMessage != nil, "The viewport rejection was not reported")
        let document = await editor.sceneDocument()
        precondition(document != nil, "The scene cannot be saved after rejected preview resize")
        await editor.stop()
        print("PASS: oversized preview resize restores geometry and preserves scene export")
    }
}
