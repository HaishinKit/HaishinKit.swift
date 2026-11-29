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
        let second = StudioScene(name: "Second scene", layers: [])
        defaults.set(try JSONEncoder().encode([scene, second]), forKey: "macos.studio.scenes.v1")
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
        let document = await editor.sceneDocument()
        precondition(document != nil, "The scene cannot be saved after rejected preview resize")
        // Switch before the periodic 200 ms synchronization; every reader must reject the edit.
        await Task { @ScreenActor in web.size = CGSize(width: 3840, height: 2160) }.value
        editor.selectScene(second.id)
        while editor.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(editor.selectedSceneID == second.id, "Immediate scene switch failed")
        precondition(editor.scenes.first { $0.id == scene.id }?.layers[0].width == 1920, "Scene switch retained invalid geometry")
        editor.selectScene(scene.id)
        while editor.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(editor.selectedSceneID == scene.id, "Rejected resize poisoned the saved scene")
        let current = await mixer.screen.findById("web-0") as! WebViewScreenObject
        await mixer.screen.removeChild(current)
        await editor.synchronize()
        let running = await current.isRunning
        precondition(!running, "Preview-deleted page remained active")
        precondition(!editor.scene.layers.contains { $0.id == "web-0" }, "Deleted page remained in the scene")
        editor.addLayer(.webView)
        while editor.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        let addedID = editor.selectedObjectID!
        let added = await mixer.screen.findById(addedID) as! WebViewScreenObject
        let initialHTML = await added.html
        precondition(initialHTML.contains("HaishinKit"), "The local example HTML was not installed")
        editor.updateWebPage(id: addedID, settings: StudioWebPageSettings(url: "https://example.com/overlay", frameRate: 10))
        while editor.busy { try await Task.sleep(nanoseconds: 10_000_000) }
        let updatedHTML = await added.html
        let updatedURL = await added.url
        let updatedRate = await added.frameRate
        precondition(updatedHTML.isEmpty && updatedURL?.absoluteString == "https://example.com/overlay" && updatedRate == 10, "URL editing did not replace the HTML source")
        let exported = await editor.sceneDocument()!
        let decoded = try SceneFile(data: exported.wrapper().regularFileContents!)
        let node = decoded.snapshot.children.first { $0.id == addedID }!
        precondition(node.elements["html"] == "" && node.elements["url"] == "https://example.com/overlay", "Updated page settings were not saved")
        precondition(StudioWebPageSettings(url: "file:///tmp/page").validationMessage != nil, "Invalid URL was accepted")
        precondition(StudioWebPageSettings.example.validationMessage == nil, "Example page was rejected")
        let baseline = editor.selectedLayer!
        var draft = baseline
        draft.name = "Pending name"
        draft.width = 500
        var changed = baseline
        changed.webPageSettings = .example
        let merged = changed.preservingWebLayoutDraft(draft, comparedTo: baseline)
        precondition(merged.name == "Pending name" && merged.width == 500 && merged.webPageSettings == .example, "Page updates discarded the layout draft")
        let oversized = StudioWebPageSettings(html: String(repeating: "x", count: 4 * 1024 * 1024))
        precondition(editor.updateWebPage(id: addedID, settings: oversized) != nil, "Unexportable HTML was accepted")
        precondition(!editor.busy && editor.selectedLayer?.webPageSettings != oversized, "Rejected HTML changed the scene")
        var legacyText = StudioLayer(kind: .text, name: "Legacy text", x: 0, y: 0, width: 640, height: 360)
        legacyText.text = oversized.html
        let legacyScene = StudioScene(name: "Legacy large workspace", layers: [legacyText])
        try SceneFileDocument.validate(SceneSnapshotCodec.snapshot(legacyScene), resources: [:])
        await editor.stop()
        print("PASS: preview rollback/switch/delete and WebView addition, editing, validation and scene persistence")
    }
}
