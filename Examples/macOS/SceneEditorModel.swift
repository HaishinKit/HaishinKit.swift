import AVFoundation
import CoreImage
import HaishinKit
import LottieScreenObjects
import SwiftUI
#if canImport(PAGScreenObjects)
import PAGScreenObjects
#endif

struct StudioLayer: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case input, text, image, video, testSignal, webView, cat, group, unsupported
        var title: String {
            switch self {
            case .input: String(localized: "Capture input")
            case .text: String(localized: "Text")
            case .image: String(localized: "Image")
            case .video: String(localized: "Video")
            case .testSignal: String(localized: "Test signal")
            case .webView: "WebView"
            case .cat: String(localized: "8-bit Cat")
            case .group: String(localized: "Group")
            case .unsupported: String(localized: "Unsupported object")
            }
        }
        var symbol: String {
            switch self {
            case .input: "video"
            case .text: "textformat"
            case .image: "photo"
            case .video: "film"
            case .testSignal: "tv"
            case .webView: "globe"
            case .cat: "play.rectangle.on.rectangle"
            case .group: "square.stack.3d.up"
            case .unsupported: "eye.slash"
            }
        }
    }
    var id = "example-overlay-" + UUID().uuidString
    var kind: Kind
    var name: String
    var x: Double = 24
    var y: Double = 24
    var width: Double = 320
    var height: Double = 180
    var visible = true
    var text = String(localized: "New text")
    var fontSize: Double = 40
    var color = "#FFFFFFFF"
    var media: String?
    var snapshotData: Data?
    var absoluteLayout: Bool?
    var imageAspectRatioLocked: Bool?
    var webURL: String?
    var webHTML: String?
    var webFrameRate: Int?
    var inputTrack: UInt8?
    var captureTrack: UInt8 {
        get { inputTrack ?? snapshotData.flatMap { try? JSONDecoder().decode(ScreenObjectSnapshot.self, from: $0).elements["track"] }.flatMap { UInt8($0) } ?? 0 }
        set { inputTrack = newValue }
    }

    var webPageSettings: StudioWebPageSettings {
        get {
            let elements = snapshotData.flatMap { try? JSONDecoder().decode(ScreenObjectSnapshot.self, from: $0).elements } ?? [:]
            return StudioWebPageSettings(url: webURL ?? elements["url"] ?? "", html: webHTML ?? elements["html"] ?? "", frameRate: webFrameRate ?? Int(elements["frameRate"] ?? "15") ?? 15)
        }
        set {
            webURL = newValue.url
            webHTML = newValue.html
            webFrameRate = newValue.frameRate
        }
    }

    var keepsImageAspectRatio: Bool { kind == .image && (imageAspectRatioLocked ?? true) }

    // Page edits must not discard a layout draft or let that draft restore old page content.
    func preservingWebLayoutDraft(_ draft: StudioLayer?, comparedTo baseline: StudioLayer?) -> StudioLayer {
        guard kind == .webView, let draft, let baseline, draft.id == id, baseline.id == id else { return self }
        var result = self
        if draft.name != baseline.name { result.name = draft.name }
        if draft.x != baseline.x { result.x = draft.x }
        if draft.y != baseline.y { result.y = draft.y }
        if draft.width != baseline.width { result.width = draft.width }
        if draft.height != baseline.height { result.height = draft.height }
        return result
    }
}

struct StudioWebPageSettings: Equatable, Sendable {
    var url: String = ""
    var html: String = ""
    var frameRate: Int = 15

    static let example = StudioWebPageSettings(html: """
        <html><meta name="viewport" content="width=device-width,initial-scale=1"><body style="margin:0;background:#182632;color:white;font-family:system-ui;display:grid;place-items:center;height:100vh"><div style="text-align:center"><h1>HaishinKit</h1><p id="clock"></p></div><script>function tick(){document.getElementById('clock').textContent=new Date().toLocaleTimeString()}tick();setInterval(tick,1000)</script></body></html>
        """
    )

    var validationMessage: String? {
        if !(1...30).contains(frameRate) { return String(localized: "Use a frame rate between 1 and 30.") }
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty {
            guard let parsed = URL(string: address), ["http", "https"].contains(parsed.scheme?.lowercased() ?? ""), parsed.host?.isEmpty == false else {
                return String(localized: "Enter a valid HTTP or HTTPS URL.")
            }
        } else if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Enter a page URL or HTML.")
        }
        return nil
    }
}

struct StudioScene: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    var layers: [StudioLayer]
    var canvasWidth: Int?
    var canvasHeight: Int?
    var snapshotData: Data?
    var rootVisible: Bool?
    static func initial() -> Self {
        Self(
            name: String(localized: "Scene 1"),
            layers: [
                StudioLayer(kind: .input, name: String(localized: "Capture input"), x: 0, y: 0, width: 1280, height: 720),
                StudioLayer(kind: .cat, name: String(localized: "8-bit Cat"), x: 1056, y: 80, width: 200, height: 200)
            ])
    }
}

@ScreenActor
private final class StudioSceneRenderer {
    nonisolated init(mixer: MediaMixer) { self.mixer = mixer }
    private let mixer: MediaMixer
    private var objects: [String: ScreenObject] = [:]
    private var effect: VideoEffectItem = .none
    private var effects: [String: VideoEffect] = [:]
    private var sceneVisible = true
    private var installedSceneID: String?
    private var installRevision = 0

    func install(_ scene: StudioScene, mediaDirectory: URL, beforeCommit: (@Sendable () throws -> Void)? = nil) async throws {
        installRevision += 1
        let revision = installRevision
        try SceneFileDocument.validate(SceneSnapshotCodec.snapshot(scene), resources: [:], allowMissingResources: true)
        let screen = mixer.screen
        let assets = SceneFileRepository.mediaURL(id: scene.id, root: mediaDirectory)
        let targetVisible = scene.rootVisible ?? true
        var replacement: [String: ScreenObject] = [:]
        var replacementEffects: [String: VideoEffect] = [:]
        do {
            for layer in scene.layers {
                let raw = try SceneSnapshotCodec.node(layer)
                let resolved = try SceneSnapshotCodec.map(raw) { node in
                    var elements = node.elements
                    if ["image", "asset"].contains(node.type), let source = elements["source"], source.hasPrefix("media/") {
                        let filename = try SceneFileDocument.mediaName(source)
                        elements["source"] = assets.appendingPathComponent(filename).absoluteString
                    }
                    return elements
                }
                if installedSceneID == scene.id, let existing = objects[layer.id],
                   !(layer.kind == .input && (existing as? VideoScreenObject)?.track != layer.captureTrack) {
                    replacement[layer.id] = existing
                    for node in Self.nodes(resolved) { replacementEffects[node.id] = effects[node.id] }
                    continue
                }
                guard let object = try await ExampleScreenObjectFactory.make(resolved) else {
                    throw SceneFileError(message: String(localized: "Unsupported screen object: \(raw.type)"))
                }
                guard installRevision == revision else {
                    Self.stopAssets(object, snapshot: resolved)
                    throw CancellationError()
                }
                func validate(_ node: ScreenObjectSnapshot) throws {
                    guard ["screen", "container", "video", "text", "image", "asset", "testSignal"].contains(node.type) else { return }
                    if node.type == "image", (object.findById(node.id) as? ImageScreenObject)?.ciImage == nil {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    if node.type == "asset", (object.findById(node.id) as? AssetScreenObject)?.isReading != true {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    for child in node.children { try validate(child) }
                }
                do { try validate(resolved) } catch {
                    Self.stopAssets(object, snapshot: resolved)
                    throw error
                }
                for node in Self.nodes(resolved) where node.type == "video" {
                    if let video = object.findById(node.id) as? VideoScreenObject, let effect = effect.makeVideoEffect() {
                        _ = video.registerVideoEffect(effect)
                        replacementEffects[node.id] = effect
                    }
                }
                replacement[layer.id] = object
                apply(layer, to: object)
                object.isVisible = targetVisible && layer.visible && layer.kind != .unsupported
            }
            try beforeCommit?()
        } catch {
            for (id, object) in replacement where objects[id] !== object {
                Self.stopAssets(object, snapshot: ScreenObjectSnapshotFactory().make(object))
            }
            throw error
        }
        // Replace the scene in one rendering-actor turn, after every source is ready.
        for (id, object) in objects {
            if replacement[id] !== object { Self.stopAssets(object, snapshot: ScreenObjectSnapshotFactory().make(object)) }
            screen.removeChild(object)
        }
        let snapshot = ScreenObjectSnapshotFactory().make(screen)
        for child in snapshot.children where !child.id.hasPrefix("example-overlay-") {
            #if canImport(PAGScreenObjects)
            if child.type == "pag" { continue }
            #endif
            screen.findById(child.id)?.isVisible = false
        }
        screen.size = CGSize(width: scene.canvasWidth ?? 1280, height: scene.canvasHeight ?? 720)
        screen.backgroundColor = NSColor.black.cgColor
        #if canImport(PAGScreenObjects)
        let obsoletePAG = installedSceneID != scene.id || pag?.parent == nil ? detachPAG() : nil
        #endif
        objects = replacement
        effects = replacementEffects
        sceneVisible = targetVisible
        #if canImport(PAGScreenObjects)
        pag?.isVisible = targetVisible
        if targetVisible { pag?.play() } else { pag?.pause() }
        #endif
        installedSceneID = scene.id
        for layer in scene.layers {
            if let object = objects[layer.id] { apply(layer, to: object) }
            try screen.addChild(objects[layer.id])
        }
        #if canImport(PAGScreenObjects)
        // Scene layers are rebuilt below the transient overlay. Do not restart its clock.
        if let pag {
            screen.removeChild(pag)
            try screen.addChild(pag)
        }
        // The complete new scene is visible before native release can suspend this actor.
        await obsoletePAG?.close()
        #endif
    }

    func imageAspectRatio(id: String) -> Double? {
        guard let image = objects[id] as? ImageScreenObject, let size = image.ciImage?.extent.size, size.width > 0, size.height > 0 else { return nil }
        return size.width / size.height
    }

    func update(_ layer: StudioLayer) async {
        guard let object = objects[layer.id] else { return }
        apply(layer, to: object)
    }

    private func apply(_ layer: StudioLayer, to object: ScreenObject) {
        if layer.kind == .input, let video = object as? VideoScreenObject { video.track = layer.captureTrack }
        object.isVisible = sceneVisible && layer.visible && layer.kind != .unsupported
        object.size = CGSize(width: layer.width, height: layer.height)
        if layer.keepsImageAspectRatio, let image = object as? ImageScreenObject, let extent = image.ciImage?.extent,
            extent.width > 0, extent.height > 0, layer.width > 0 || layer.height > 0 {
            let widthScale = layer.width > 0 ? layer.width / extent.width : .infinity
            let heightScale = layer.height > 0 ? layer.height / extent.height : .infinity
            let scale = min(widthScale, heightScale, 8192 / max(extent.width, extent.height))
            object.size = CGSize(width: extent.width * scale, height: extent.height * scale)
        }
        if let node = try? SceneSnapshotCodec.node(layer) {
            object.horizontalAlignment = .init(rawValue: node.horizontalAlignment) ?? .left
            object.verticalAlignment = .init(rawValue: node.verticalAlignment) ?? .top
            object.layoutMargin = .init(
                top: CGFloat(node.layoutMargin.top), left: CGFloat(node.layoutMargin.left), bottom: CGFloat(node.layoutMargin.bottom),
                right: CGFloat(node.layoutMargin.right))
        }
        if let text = object as? TextScreenObject {
            text.elements = [
                "value": layer.text, "fontSize": String(layer.fontSize), "color": layer.color,
            ]
        }
        if let web = object as? WebViewScreenObject {
            let settings = layer.webPageSettings
            let address = URL(string: settings.url)
            if web.url != address { web.url = address }
            if web.html != settings.html { web.html = settings.html }
            web.frameRate = settings.frameRate
        }
        object.invalidateLayout()
    }

    func read(_ scene: StudioScene) -> [StudioLayer] {
        let updated = scene.layers.compactMap { layer -> StudioLayer? in
            guard let object = objects[layer.id] else { return layer }
            guard object.parent != nil else {
                Self.stopAssets(object, snapshot: ScreenObjectSnapshotFactory().make(object))
                objects.removeValue(forKey: layer.id)
                return nil
            }
            if let previous = try? SceneSnapshotCodec.node(layer), !Self.captureIsValid(object, snapshot: previous) {
                Self.restoreGeometry(object, snapshot: previous)
                return layer
            }
            var updated = layer
            updated.visible = !sceneVisible || layer.kind == .unsupported ? layer.visible : object.isVisible
            updated.width = object.size.width
            updated.height = object.size.height
            updated.x = object.bounds.isEmpty ? object.layoutMargin.left : object.bounds.minX
            updated.y = object.bounds.isEmpty ? object.layoutMargin.top : object.bounds.minY
            let raw = ScreenObjectSnapshotFactory().make(object)
            let basis = layer.snapshotData.flatMap { try? JSONDecoder().decode(ScreenObjectSnapshot.self, from: $0) }
            let retained = Dictionary(uniqueKeysWithValues: basis.map { Self.nodes($0) }.map { $0.map { ($0.id, $0.elements) } } ?? [])
            let snapshot = SceneSnapshotCodec.map(
                raw,
                transform: { node in
                    var elements = (retained[node.id] ?? [:]).merging(node.elements) { _, updated in updated }
                    if ["image", "asset"].contains(node.type), let source = elements["source"], let url = URL(string: source), url.isFileURL
                    {
                        elements["source"] = "media/" + url.lastPathComponent
                    }
                    return elements
                })
            updated.snapshotData = try? SceneSnapshotCodec.encode(snapshot)
            updated.absoluteLayout = false
            if let text = object as? TextScreenObject {
                updated.text = text.string
                updated.fontSize = Double(text.elements["fontSize"] ?? "40") ?? 40
                updated.color = text.elements["color"] ?? "#FFFFFFFF"
            }
            if let web = object as? WebViewScreenObject {
                updated.webPageSettings = StudioWebPageSettings(url: web.url?.absoluteString ?? "", html: web.html, frameRate: web.frameRate)
            }
            return updated
        }
        guard updated != scene.layers else { return updated }
        var candidate = scene
        candidate.layers = updated
        do {
            try SceneFileDocument.validate(SceneSnapshotCodec.snapshot(candidate), resources: [:], allowMissingResources: true)
            return updated
        } catch {
            restoreGeometry(scene.layers)
            return scene.layers
        }
    }

    private static func captureIsValid(_ object: ScreenObject, snapshot: ScreenObjectSnapshot) -> Bool {
        nodes(snapshot).allSatisfy { node in
            guard let target = object.findById(node.id) else { return true }
            let sizes = [target.size.width, target.size.height]
            let margins = [target.layoutMargin.top, target.layoutMargin.left, target.layoutMargin.bottom, target.layoutMargin.right]
            guard sizes.allSatisfy({ $0.isFinite && (0...8192).contains($0) }),
                margins.allSatisfy({ $0.isFinite && (-8192...8192).contains($0) }) else { return false }
            if let text = target as? TextScreenObject {
                guard let font = Double(text.elements["fontSize"] ?? "32"), font.isFinite, (1...1024).contains(font) else { return false }
            }
            return true
        }
    }

    private static func restoreGeometry(_ object: ScreenObject, snapshot: ScreenObjectSnapshot) {
        for node in nodes(snapshot) {
            guard let target = object.findById(node.id) else { continue }
            target.size = node.size.cgSize
            target.layoutMargin = .init(top: CGFloat(node.layoutMargin.top), left: CGFloat(node.layoutMargin.left), bottom: CGFloat(node.layoutMargin.bottom), right: CGFloat(node.layoutMargin.right))
            target.horizontalAlignment = .init(rawValue: node.horizontalAlignment) ?? .left
            target.verticalAlignment = .init(rawValue: node.verticalAlignment) ?? .top
            if let text = target as? TextScreenObject { text.elements = node.elements }
            target.invalidateLayout()
        }
    }

    func restoreGeometry(_ layers: [StudioLayer]) {
        for layer in layers {
            guard let object = objects[layer.id], let snapshot = try? SceneSnapshotCodec.node(layer) else { continue }
            Self.restoreGeometry(object, snapshot: snapshot)
        }
    }

    private static func nodes(_ node: ScreenObjectSnapshot) -> [ScreenObjectSnapshot] {
        [node] + node.children.flatMap { nodes($0) }
    }

    private static func stopAssets(_ object: ScreenObject, snapshot: ScreenObjectSnapshot) {
        for node in nodes(snapshot) {
            (object.findById(node.id) as? AssetScreenObject)?.cancelReading()
            (object.findById(node.id) as? LottieScreenObject)?.pause()
            (object.findById(node.id) as? WebViewScreenObject)?.stop()
        }
    }

    #if canImport(PAGScreenObjects)
    private var pag: PAGScreenObject?
    private var pagFilename: String?
    private var pagError: String?

    func takePAGError() -> String? {
        defer { pagError = nil }
        return pagError
    }

    struct PAGStatus: Equatable, Sendable {
        let id: String
        let filename: String
    }

    func pagStatus() async -> PAGStatus? {
        if pag?.parent == nil { await removePAG() }
        guard let pag, let pagFilename else { return nil }
        return PAGStatus(id: pag.id, filename: pagFilename)
    }

    func installPAG(data: Data, filename: String) async throws -> String {
        let retainedID = pag?.parent != nil ? pag?.id : nil
        var id = retainedID ?? "example-overlay-pag-" + UUID().uuidString
        while retainedID == nil && mixer.screen.findById(id) != nil { id = "example-overlay-pag-" + UUID().uuidString }
        let next = try await PAGScreenObject(data: data, id: id) { [weak self] error in
            Task { @ScreenActor [weak self] in self?.pagError = error.localizedDescription }
        }
        if let old = pag, old.parent != nil {
            next.size = old.size
            next.layoutMargin = old.layoutMargin
            next.horizontalAlignment = old.horizontalAlignment
            next.verticalAlignment = old.verticalAlignment
        }
        next.isVisible = sceneVisible
        do { try mixer.screen.addChild(next) } catch { await next.close(); throw error }
        let old = pag
        pag = next
        pagFilename = filename
        mixer.screen.removeChild(old)
        if sceneVisible { next.play() }
        await old?.close()
        return next.id
    }

    private func detachPAG() -> PAGScreenObject? {
        let old = pag
        pag = nil
        pagFilename = nil
        mixer.screen.removeChild(old)
        return old
    }

    func removePAG() async {
        await detachPAG()?.close()
    }
    #endif

    func suspend() async {
        #if canImport(PAGScreenObjects)
        await removePAG()
        #endif
        installRevision += 1
        installedSceneID = nil
        objects.values.forEach { Self.stopAssets($0, snapshot: ScreenObjectSnapshotFactory().make($0)) }
    }

    func setEffect(_ value: VideoEffectItem) {
        effect = value
        let all = objects.values.flatMap { object in
            Self.nodes(ScreenObjectSnapshotFactory().make(object)).compactMap { object.findById($0.id) as? VideoScreenObject }
        }
        for video in all {
            let id = video.id
            if let previous = effects.removeValue(forKey: id) {
                _ = video.unregisterVideoEffect(previous)
            }
            if let next = value.makeVideoEffect() {
                _ = video.registerVideoEffect(next)
                effects[id] = next
            }
        }
    }
}

@MainActor
final class SceneEditorModel: ObservableObject {
    var isSceneEmpty: Bool {
        #if canImport(PAGScreenObjects)
        return scene.layers.isEmpty && pagFilename == nil
        #else
        return scene.layers.isEmpty
        #endif
    }

    @Published private(set) var scenes: [StudioScene]
    @Published private(set) var selectedSceneID: String
    @Published var selectedObjectID: String?
    @Published var hoveredObjectID: String?
    @Published private(set) var busy = false
    @Published var errorMessage: String?
    #if canImport(PAGScreenObjects)
    @Published private(set) var pagFilename: String?
    @Published private(set) var pagID: String?
    #endif
    private let renderer: StudioSceneRenderer
    private var refreshTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var started = false
    private var loadedFiles = false
    private let saveSession = SceneSaveSession()
    private var saveTask: Task<Void, Error>?
    let sceneDirectory: URL
    private let defaults: UserDefaults
    private static let storageKey = "macos.studio.scenes.v1"
    let mediaDirectory: URL

    var scene: StudioScene { scenes.first { $0.id == selectedSceneID } ?? scenes[0] }
    var selectedLayer: StudioLayer? { scene.layers.first { $0.id == selectedObjectID } }

    init(mixer: MediaMixer, defaults: UserDefaults = .standard, sceneDirectory: URL? = nil, mediaDirectory: URL? = nil) {
        self.defaults = defaults
        self.sceneDirectory =
            sceneDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "HaishinKit/Scenes", isDirectory: true)
        renderer = StudioSceneRenderer(mixer: mixer)
        self.mediaDirectory =
            mediaDirectory
            ?? FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HaishinKit/SceneWorkspaceMedia", isDirectory: true)
        let saved = defaults.data(forKey: Self.storageKey).flatMap {
            try? JSONDecoder().decode([StudioScene].self, from: $0)
        }
        let scenes = saved.flatMap { $0.isEmpty ? nil : $0 } ?? [.initial()]
        self.scenes = scenes
        selectedSceneID = defaults.string(forKey: Self.storageKey + ".selection") ?? scenes[0].id
    }

    func start() async {
        guard !started else { return }
        started = true
        busy = true
        if !loadedFiles {
            let legacy = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "HaishinKit/SceneMedia")
            for scene in scenes {
                let target = SceneFileRepository.mediaURL(id: scene.id, root: mediaDirectory)
                for filename in scene.layers.compactMap(\.media) where SceneFileDocument.safeFilename(filename) {
                    let file = target.appendingPathComponent(filename)
                    if !FileManager.default.fileExists(atPath: file.path),
                        FileManager.default.fileExists(atPath: legacy.appendingPathComponent(filename).path)
                    {
                        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                        try? FileManager.default.copyItem(at: legacy.appendingPathComponent(filename), to: file)
                    }
                }
            }
        }
        if !loadedFiles {
            await loadSavedFiles()
            loadedFiles = true
        }
        do { try await renderer.install(scene, mediaDirectory: mediaDirectory) } catch {
            errorMessage = String(localized: "Could not restore this scene: \(error.localizedDescription)")
        }
        await save()
        busy = false
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.busy { await self.synchronize() }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func synchronize() async {
        let id = selectedSceneID
        let current = scene.layers
        let updated = await renderer.read(scene)
        #if canImport(PAGScreenObjects)
        let pagStatus = await renderer.pagStatus()
        pagFilename = pagStatus?.filename
        pagID = pagStatus?.id
        if let failure = await renderer.takePAGError() { errorMessage = failure }
        #endif
        guard !busy, selectedSceneID == id, current == scene.layers else { return }
        if current != updated {
            scenes[sceneIndex].layers = updated
            if !updated.contains(where: { $0.id == selectedObjectID }) { selectedObjectID = nil }
            await save()
        }
    }

    func stop() async {
        guard started else { return }
        started = false
        refreshTask?.cancel()
        refreshTask = nil
        await operation?.value
        await synchronize()
        await renderer.suspend()
        #if canImport(PAGScreenObjects)
        if selectedObjectID == pagID { selectedObjectID = nil }
        pagID = nil
        pagFilename = nil
        #endif
        started = false
    }

    private var sceneIndex: Int { scenes.firstIndex { $0.id == selectedSceneID } ?? 0 }
    private func save() async {
        defaults.set(selectedSceneID, forKey: Self.storageKey + ".selection")
        let previous = saveTask
        let scenes = scenes
        let directory = sceneDirectory
        let session = saveSession
        let next = Task.detached {
            _ = try? await previous?.value
            try session.save(scenes, directory: directory)
        }
        saveTask = next
        do { try await next.value } catch { errorMessage = error.localizedDescription }
    }

    private func loadSavedFiles() async {
        let session = saveSession
        let directory = sceneDirectory
        let media = mediaDirectory
        do {
            let result = try await Task.detached { () -> ([StudioScene], [String], Bool) in
                guard FileManager.default.fileExists(atPath: directory.path) else { return ([], [], false) }
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                var restored: [StudioScene] = []
                var failures: [String] = []
                for file in files {
                    do {
                        let scene = try session.read(file, mediaDirectory: media)
                        guard !restored.contains(where: { $0.id == scene.id }) else {
                            throw SceneFileError(message: String(localized: "Duplicate scene identifier."))
                        }
                        restored.append(scene)
                    } catch { failures.append(file.lastPathComponent + ": " + error.localizedDescription) }
                }
                return (restored, failures, !files.isEmpty)
            }.value
            if result.2 {
                // Preserve unreadable packages; a fresh scene must not overwrite them.
                scenes = result.0.isEmpty ? [.initial()] : result.0
                if !scenes.contains(where: { $0.id == selectedSceneID }) { selectedSceneID = scenes[0].id }
            }
            if !scenes.contains(where: { $0.id == selectedSceneID }) { selectedSceneID = scenes[0].id }
            if !result.1.isEmpty {
                errorMessage = String(localized: "Some scene files could not be opened. They were preserved.\n") + result.1.joined(separator: "\n")
            }
        } catch {
            scenes = [.initial()]
            selectedSceneID = scenes[0].id
            errorMessage = String(localized: "Could not read saved scenes: \(error.localizedDescription)")
        }
    }

    func waitForOperation() async { await operation?.value }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        operation = Task {
            defer { busy = false }
            do {
                _ = try? await saveTask?.value
                try await action()
                await save()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func selectScene(_ id: String) {
        guard id != selectedSceneID, let target = scenes.first(where: { $0.id == id }) else { return }
        perform {
            self.scenes[self.sceneIndex].layers = await self.renderer.read(self.scene)
            try await self.renderer.install(target, mediaDirectory: self.mediaDirectory)
            self.selectedSceneID = id
            self.selectedObjectID = nil
        }
    }

    func addScene(duplicate: Bool = false) {
        perform {
            self.scenes[self.sceneIndex].layers = await self.renderer.read(self.scene)
            var scene = duplicate ? self.scene : StudioScene(name: String(localized: "New scene"), layers: [])
            scene.id = UUID().uuidString
            scene.name = duplicate ? String(localized: "\(scene.name) copy") : String(localized: "Scene \(self.scenes.count + 1)")
            var committed = false
            let createdID = scene.id
            defer { if !committed { try? FileManager.default.removeItem(at: SceneFileRepository.mediaURL(id: createdID, root: self.mediaDirectory)) } }
            if duplicate { try SceneFileRepository.copyMedia(from: self.scene.id, to: scene.id, root: self.mediaDirectory) }
            scene.layers = try scene.layers.map { try SceneSnapshotCodec.duplicate($0) }
            try await self.renderer.install(scene, mediaDirectory: self.mediaDirectory)
            self.scenes.append(scene)
            committed = true
            self.selectedSceneID = scene.id
            self.selectedObjectID = nil
        }
    }

    func renameScene(_ name: String) { renameScene(id: selectedSceneID, name: name) }

    /// Renaming metadata must not select a scene or reinstall its media.
    func renameScene(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !trimmed.isEmpty, scenes.contains(where: { $0.id == id }) else { return }
        perform {
            guard let index = self.scenes.firstIndex(where: { $0.id == id }) else { return }
            self.scenes[index].name = trimmed
        }
    }

    func setCanvasSize(width: Int, height: Int) {
        guard (1...8192).contains(width), (1...8192).contains(height) else { return }
        perform {
            var updated = self.scene
            updated.layers = await self.renderer.read(updated)
            let oldWidth = Double(updated.canvasWidth ?? 1280)
            let oldHeight = Double(updated.canvasHeight ?? 720)
            // Keep overlay coordinates; full-canvas capture follows the new canvas.
            for index in updated.layers.indices where updated.layers[index].kind == .input {
                if updated.layers[index].x == 0, updated.layers[index].y == 0,
                    updated.layers[index].width == oldWidth, updated.layers[index].height == oldHeight {
                    updated.layers[index].width = Double(width)
                    updated.layers[index].height = Double(height)
                }
            }
            updated.canvasWidth = width
            updated.canvasHeight = height
            try await self.renderer.install(updated, mediaDirectory: self.mediaDirectory)
            self.scenes[self.sceneIndex] = updated
        }
    }

    func setSceneVisible(_ visible: Bool) {
        perform {
            var updated = self.scene
            updated.layers = await self.renderer.read(updated)
            updated.rootVisible = visible
            try await self.renderer.install(updated, mediaDirectory: self.mediaDirectory)
            self.scenes[self.sceneIndex] = updated
        }
    }

    func deleteScene() {
        guard scenes.count > 1 else { return }
        perform {
            self.scenes[self.sceneIndex].layers = await self.renderer.read(self.scene)
            let oldID = self.selectedSceneID
            let next = self.scenes.first { $0.id != oldID }!
            let session = self.saveSession
            let directory = self.sceneDirectory
            let media = self.mediaDirectory
            try await self.renderer.install(next, mediaDirectory: media, beforeCommit: {
                try session.delete(id: oldID, directory: directory, mediaDirectory: media)
            })
            self.scenes.removeAll { $0.id == oldID }
            self.selectedSceneID = next.id
            self.selectedObjectID = nil
        }
    }

    #if canImport(PAGScreenObjects)
    func addPAG(_ url: URL) {
        perform {
            let data = try await Task.detached { try SamplePAGFile.read(url) }.value
            let id = try await self.renderer.installPAG(data: data, filename: url.lastPathComponent)
            self.pagID = id
            self.selectedObjectID = id
            self.pagFilename = url.lastPathComponent
        }
    }

    func removePAG() {
        perform {
            let id = self.pagID
            await self.renderer.removePAG()
            self.pagFilename = nil
            self.pagID = nil
            if self.selectedObjectID == id { self.selectedObjectID = nil }
        }
    }
    #endif

    func addLayer(_ kind: StudioLayer.Kind, file: URL? = nil, inputTrack: UInt8? = nil) {
        perform {
            var layer = StudioLayer(kind: kind, name: kind.title)
            if kind == .input { layer.inputTrack = inputTrack }
            var importedFile: URL?
            var committed = false
            defer { if !committed, let importedFile { try? FileManager.default.removeItem(at: importedFile) } }
            switch kind {
            case .input, .testSignal:
                layer.width = 640
                layer.height = 360
            case .webView:
                layer.width = 640
                layer.height = 360
                layer.webPageSettings = .example
            case .text:
                layer.width = 520
                layer.height = 100
            case .cat:
                layer.width = 200
                layer.height = 200
            case .group, .unsupported: return
            case .image, .video:
                guard let file else { return }
                let sceneMedia = SceneFileRepository.mediaURL(id: self.scene.id, root: self.mediaDirectory)
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                try FileManager.default.createDirectory(
                    at: sceneMedia, withIntermediateDirectories: true)
                let filename = UUID().uuidString + "." + file.pathExtension
                let destination = sceneMedia.appendingPathComponent(filename)
                let existingResources = try SceneFileRepository.document(self.scene, mediaDirectory: self.mediaDirectory).resources
                guard existingResources.count < 256 else { throw SceneFileError(message: String(localized: "A scene supports at most 256 media files.")) }
                let existingBytes = existingResources.values.reduce(0) { $0 + $1.count }
                try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)
                    guard data.count <= SceneFile.maximumResourceBytes - existingBytes else {
                        throw SceneFileError(message: String(localized: "Scene media exceeds 128 MB."))
                    }
                    try data.write(to: destination, options: .atomic)
                }.value
                importedFile = destination
                layer.media = filename
                layer.name = file.deletingPathExtension().lastPathComponent
                let sourceSize: CGSize
                if kind == .image {
                    guard
                        let image = CIImage(contentsOf: sceneMedia.appendingPathComponent(filename))
                    else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    sourceSize = image.extent.size
                } else {
                    let asset = AVURLAsset(url: sceneMedia.appendingPathComponent(filename))
                    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let size = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    sourceSize = CGRect(origin: .zero, size: size).applying(transform).size
                }
                guard sourceSize.width.isFinite, sourceSize.height.isFinite, sourceSize.width > 0,
                    sourceSize.height > 0
                else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let scale = min(480 / sourceSize.width, 270 / sourceSize.height)
                layer.width = sourceSize.width * scale
                layer.height = sourceSize.height * scale
            }
            var updated = self.scene
            updated.layers = await self.renderer.read(updated)
            updated.layers.append(layer)
            try await self.renderer.install(updated, mediaDirectory: self.mediaDirectory)
            self.scenes[self.sceneIndex] = updated
            self.selectedObjectID = layer.id
            committed = true
        }
    }

    func updateLayer(_ layer: StudioLayer) {
        var layer = layer
        if let previous = scene.layers.first(where: { $0.id == layer.id }),
            previous.x != layer.x || previous.y != layer.y || previous.width != layer.width || previous.height != layer.height {
            layer.absoluteLayout = true
        }
        guard !busy, let index = scene.layers.firstIndex(where: { $0.id == layer.id }) else { return }
        perform {
            let previous = self.scene.layers[index]
            if layer.keepsImageAspectRatio, let ratio = await self.renderer.imageAspectRatio(id: layer.id) {
                if layer.width > 0, layer.width != previous.width, layer.height == previous.height { layer.height = layer.width / ratio }
                else if layer.height > 0, layer.height != previous.height, layer.width == previous.width { layer.width = layer.height * ratio }
            }
            var candidate = self.scene
            candidate.layers[index] = layer
            try SceneFileDocument.validate(SceneSnapshotCodec.snapshot(candidate), resources: [:], allowMissingResources: true)
            if layer.kind == .input, previous.captureTrack != layer.captureTrack {
                // Replace only the rebound input; the installer retains other objects,
                // including playing assets, and preserves their composition order.
                try await self.renderer.install(candidate, mediaDirectory: self.mediaDirectory)
            } else {
                await self.renderer.update(layer)
            }
            self.scenes[self.sceneIndex].layers[index] = layer
        }
    }

    @discardableResult
    func updateWebPage(id: String, settings: StudioWebPageSettings) -> String? {
        guard !busy, let index = scene.layers.firstIndex(where: { $0.id == id && $0.kind == .webView }) else {
            return String(localized: "The scene changed. Reopen the page editor.")
        }
        let layer = scene.layers[index]
        if let message = settings.validationMessage { return message }
        var updated = layer
        updated.webPageSettings = settings
        var candidate = scene
        candidate.layers[index] = updated
        do {
            let snapshot = try SceneSnapshotCodec.snapshot(candidate)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard try encoder.encode(snapshot).count <= 4 * 1024 * 1024 else {
                return String(localized: "Scene JSON must be 4 MiB or smaller. Reduce the inline HTML.")
            }
            try SceneFileDocument.validate(snapshot, resources: [:], allowMissingResources: true)
        } catch { return error.localizedDescription }
        updateLayer(updated)
        return nil
    }

    func removeLayer(_ id: String) {
        changeLayers { $0.removeAll { $0.id == id } }
    }

    func duplicateLayer(_ id: String) {
        changeLayers { layers in
            guard let original = layers.first(where: { $0.id == id }) else { return }
            guard var copy = try? SceneSnapshotCodec.duplicate(original) else { return }
            copy.absoluteLayout = true
            copy.name = String(localized: "\(copy.name) copy")
            copy.x = min(max(0, Double(self.scene.canvasWidth ?? 1280) - copy.width), copy.x + 24)
            copy.y = min(max(0, Double(self.scene.canvasHeight ?? 720) - copy.height), copy.y + 24)
            layers.append(copy)
        }
    }

    func moveLayer(_ id: String, forward: Bool) {
        changeLayers { layers in
            guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
            let next = index + (forward ? 1 : -1)
            guard layers.indices.contains(next) else { return }
            layers.swapAt(index, next)
        }
    }

    func reorderLayer(_ id: String, sceneID: String, relativeTo target: String?, above: Bool) {
        guard !busy, selectedSceneID == sceneID,
              SceneLayerReordering.moving(id, relativeTo: target, above: above, in: scene.layers.map(\.id)) != nil else { return }
        perform {
            guard self.selectedSceneID == sceneID else { return }
            var updated = self.scene
            updated.layers = await self.renderer.read(updated)
            guard self.selectedSceneID == sceneID,
                  let order = SceneLayerReordering.moving(id, relativeTo: target, above: above, in: updated.layers.map(\.id)) else { return }
            let byID = Dictionary(uniqueKeysWithValues: updated.layers.map { ($0.id, $0) })
            updated.layers = order.compactMap { byID[$0] }
            // Same installer as the existing forward/backward controls; it retains
            // active objects and commits composition order in one renderer turn.
            try await self.renderer.install(updated, mediaDirectory: self.mediaDirectory)
            self.scenes[self.sceneIndex] = updated
            #if canImport(PAGScreenObjects)
            if let pagID = self.pagID, self.selectedObjectID == pagID { return }
            #endif
            if !updated.layers.contains(where: { $0.id == self.selectedObjectID }) { self.selectedObjectID = nil }
        }
    }

    private func changeLayers(_ action: @escaping (inout [StudioLayer]) -> Void) {
        perform {
            var updated = self.scene
            updated.layers = await self.renderer.read(updated)
            action(&updated.layers)
            try await self.renderer.install(updated, mediaDirectory: self.mediaDirectory)
            self.scenes[self.sceneIndex] = updated
            if !updated.layers.contains(where: { $0.id == self.selectedObjectID }) {
                self.selectedObjectID = nil
            }
        }
    }

    func sceneDocument() async -> SceneFileDocument? {
        #if canImport(PAGScreenObjects)
        guard await renderer.pagStatus() == nil else {
            errorMessage = SamplePAGFile.persistenceMessage
            return nil
        }
        #endif
        guard !busy else { return nil }
        await synchronize()
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        let selected = scene
        let media = mediaDirectory
        do { return try await Task.detached { try SceneFileRepository.document(selected, mediaDirectory: media) }.value } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func openSceneFile(_ url: URL) {
        perform {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let media = self.mediaDirectory
            let directory = self.sceneDirectory
            let document = try await Task.detached { try SceneFileDocument.read(url) }.value
            let candidate = document.snapshot.id
            let id =
                self.scenes.contains(where: { $0.id == candidate })
                    || FileManager.default.fileExists(atPath: SceneFileRepository.mediaURL(id: candidate, root: media).path)
                ? UUID().uuidString : candidate
            var committed = false
            var reservedID: String?
            defer { if !committed, let reservedID { try? FileManager.default.removeItem(at: SceneFileRepository.mediaURL(id: reservedID, root: media)) } }
            let imported = try await Task.detached {
                try SceneFileRepository.materialize(document, mediaDirectory: media, id: id, sceneDirectory: directory)
            }.value
            reservedID = imported.id
            self.scenes[self.sceneIndex].layers = await self.renderer.read(self.scene)
            try await self.renderer.install(imported, mediaDirectory: media)
            self.scenes.append(imported)
            committed = true
            self.selectedSceneID = imported.id
            self.selectedObjectID = nil
        }
    }

    func setEffect(_ value: VideoEffectItem) {
        Task { await renderer.setEffect(value) }
    }
}

/// Scene storage is back-to-front; the sidebar presents the reverse order.
enum SceneLayerReordering {
    static func moving(_ id: String, relativeTo target: String?, above: Bool, in backToFront: [String]) -> [String]? {
        guard Set(backToFront).count == backToFront.count, backToFront.contains(id), id != target else { return nil }
        var displayed = Array(backToFront.reversed()).filter { $0 != id }
        if let target {
            guard let index = displayed.firstIndex(of: target) else { return nil }
            displayed.insert(id, at: index + (above ? 0 : 1))
        } else {
            displayed.append(id)
        }
        let updated = Array(displayed.reversed())
        return updated == backToFront ? nil : updated
    }
}
