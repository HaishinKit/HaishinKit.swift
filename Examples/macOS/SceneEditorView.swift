import HaishinKit
import SwiftUI
import UniformTypeIdentifiers

struct SceneCanvasCaption: View {
    @ObservedObject var editor: SceneEditorModel
    let frameRate: String

    var body: some View {
        Text("\(editor.scene.canvasWidth ?? 1280) × \(editor.scene.canvasHeight ?? 720) · \(frameRate) fps")
    }
}

struct StudioEditingPreview: View {
    @ObservedObject var source: PublishViewModel
    @ObservedObject var preview: PreviewController
    @ObservedObject var editor: SceneEditorModel

    var body: some View {
        ScreenObjectEditingPreview(
            mixer: source.mixer, gravity: .resizeAspect, selection: $editor.selectedObjectID,
            usesInspector: true, locksImageAspectRatio: editor.selectedLayer?.imageAspectRatioLocked ?? true, hoveredObjectID: editor.hoveredObjectID
        ) {
            GeometryReader { geometry in
                let ratio = CGFloat(editor.scene.canvasWidth ?? 1280) / CGFloat(editor.scene.canvasHeight ?? 720)
                let width = min(geometry.size.width, geometry.size.height * ratio)
                let height = width / ratio
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    Color.indigo.opacity(0.18)
                    StudioPreviewSurface(controller: preview, renderer: preview.renderer)
                        .id(preview.renderer)
                        .frame(width: width, height: height)
                        .overlay(Rectangle().strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1))
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .allowsHitTesting(!editor.busy)
    }
}

struct SceneEditorView: View {

    @ObservedObject var model: SceneEditorModel
    var confirmLiveSwitch = false
    @State private var pendingSceneID: String?
    @State private var importKind: StudioLayer.Kind = .image
    @State private var importing = false
    #if canImport(PAGHaishinKit)
    @State private var importingPAG = false
    #endif
    @State private var deletingScene = false
    @State private var importingScene = false
    @State private var exportingScene = false
    @State private var sceneDocument: SceneFileDocument?
    @State private var sceneName = ""

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(String(localized: "Scenes"), systemImage: "square.stack").font(.headline)
                    Spacer()
                    Menu {
                        Button(String(localized: "Open scene file…"), systemImage: "folder") { importingScene = true }
                        Button(String(localized: "Export scene file…"), systemImage: "square.and.arrow.up") {
                            Task {
                                if let document = await model.sceneDocument() {
                                    sceneDocument = document
                                    exportingScene = true
                                }
                            }
                        }
                        Divider()
                        Toggle(String(localized: "Scene visible"), isOn: Binding(get: { model.scene.rootVisible ?? true }, set: { model.setSceneVisible($0) }))
                        Button(String(localized: "New scene"), systemImage: "plus") { model.addScene() }
                        Button(String(localized: "Duplicate scene"), systemImage: "plus.square.on.square") {
                            model.addScene(duplicate: true)
                        }
                        Button(String(localized: "Delete scene"), systemImage: "trash", role: .destructive) {
                            deletingScene = true
                        }
                        .disabled(model.scenes.count == 1)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }.menuStyle(.borderlessButton).frame(width: 24).help(String(localized: "Scene actions"))
                }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.scenes) { scene in
                            Button {
                                if confirmLiveSwitch && scene.id != model.selectedSceneID { pendingSceneID = scene.id } else { model.selectScene(scene.id) }
                            } label: {
                                HStack {
                                    Image(
                                        systemName: scene.id == model.selectedSceneID
                                            ? "checkmark.circle.fill" : "circle")
                                    Text(scene.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        scene.id == model.selectedSceneID ? Color.accentColor.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(minHeight: 80, idealHeight: 80, maxHeight: .infinity)
                Text(String(localized: "Scene name · Return to rename")).font(.caption).foregroundStyle(.secondary)
                TextField(String(localized: "Scene name"), text: $sceneName).textFieldStyle(.roundedBorder)
                    .onSubmit { model.renameScene(sceneName) }
                Text(String(localized: "Saved automatically on this Mac")).font(.caption).foregroundStyle(.secondary)
            }.frame(minWidth: 130, idealWidth: 160, maxWidth: 210)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(String(localized: "Objects"), systemImage: "square.3.layers.3d").font(.headline)
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Menu {
                        Button(String(localized: "Capture input"), systemImage: "video") { model.addLayer(.input) }
                        Button(String(localized: "Test signal"), systemImage: "tv") { model.addLayer(.testSignal) }
                        Button("WebView", systemImage: "globe") { model.addLayer(.webView) }
                        Button(String(localized: "8-bit Cat"), systemImage: "play.rectangle.on.rectangle") { model.addLayer(.cat) }
                        Button(String(localized: "Text"), systemImage: "textformat") { model.addLayer(.text) }
                        Button(String(localized: "Image file…"), systemImage: "photo") {
                            importKind = .image
                            importing = true
                        }
                        #if canImport(PAGHaishinKit)
                        Button("PAG…", systemImage: "film.stack") { importingPAG = true }
                        #endif
                        Button(String(localized: "Video file…"), systemImage: "film") {
                            importKind = .video
                            importing = true
                        }
                    } label: {
                        Label(String(localized: "Add"), systemImage: "plus")
                    }.fixedSize()
                }
                ScrollView {
                    VStack(spacing: 4) {
                        if model.isSceneEmpty {
                            Text(String(localized: "Add an object to compose this scene.")).font(.callout).foregroundStyle(
                                .secondary
                            ).padding(12)
                        }
                        #if canImport(PAGHaishinKit)
                        if let filename = model.pagFilename {
                            HStack {
                                Button(filename) { model.selectedObjectID = model.pagID }
                                Spacer()
                                Button(role: .destructive) { model.removePAG() } label: { Image(systemName: "trash") }
                                    .accessibilityLabel("Delete object")
                            }
                            Text(SamplePAGFile.persistenceMessage).font(.caption).foregroundStyle(.secondary)
                        }
                        #endif
                        ForEach(model.scene.layers.reversed()) { layer in
                            HStack(spacing: 8) {
                                Button {
                                    model.selectedObjectID = layer.id
                                } label: {
                                    HStack {
                                        Image(systemName: layer.kind.symbol).frame(width: 16)
                                        Text(layer.name).lineLimit(1)
                                        if layer.kind == .unsupported { Text(String(localized: "Unsupported")).font(.caption).foregroundStyle(.secondary) }
                                        Spacer(minLength: 0)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button {
                                    var value = layer
                                    value.visible.toggle()
                                    model.updateLayer(value)
                                } label: {
                                    Image(systemName: layer.visible && layer.kind != .unsupported ? "eye" : "eye.slash")
                                }
                                .buttonStyle(.plain).help(layer.visible ? String(localized: "Hide object") : String(localized: "Show object"))
                                .accessibilityLabel(layer.visible ? String(localized: "Hide object") : String(localized: "Show object"))
                                .disabled(layer.kind == .unsupported)
                            }.padding(8)
                                .background(
                                    layer.id == model.selectedObjectID ? Color.accentColor.opacity(0.15) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }.frame(minHeight: 80, idealHeight: 80, maxHeight: .infinity)
                HStack {
                    Button {
                        if let id = model.selectedObjectID { model.moveLayer(id, forward: true) }
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .help(String(localized: "Move forward")).accessibilityLabel(String(localized: "Move forward"))
                    Button {
                        if let id = model.selectedObjectID { model.moveLayer(id, forward: false) }
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .help(String(localized: "Move backward")).accessibilityLabel(String(localized: "Move backward"))
                    Button {
                        if let id = model.selectedObjectID { model.duplicateLayer(id) }
                    } label: {
                        Image(systemName: "plus.square.on.square")
                    }
                    .help(String(localized: "Duplicate object")).accessibilityLabel(String(localized: "Duplicate object"))
                    Spacer()
                    Button(role: .destructive) {
                        if let id = model.selectedObjectID { model.removeLayer(id) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help(String(localized: "Delete object")).accessibilityLabel(String(localized: "Delete object"))
                }.disabled(model.selectedLayer == nil)
            }.frame(minWidth: 170, maxWidth: .infinity)
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .disabled(model.busy)
        .confirmationDialog("Switch scene now?", isPresented: Binding(get: { pendingSceneID != nil }, set: { if !$0 { pendingSceneID = nil } })) {
            Button("Switch scene", role: .destructive) { if let id = pendingSceneID { model.selectScene(id) }; pendingSceneID = nil }
        } message: { Text("This changes the mixer output immediately, including any live streams.") }
        .onAppear { sceneName = model.scene.name }
        .onChange(of: model.selectedSceneID) { _, _ in sceneName = model.scene.name }
        #if canImport(PAGHaishinKit)
        .fileImporter(isPresented: $importingPAG, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): model.addPAG(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        #endif
        .fileImporter(
            isPresented: $importing, allowedContentTypes: importKind == .image ? [.image] : [.movie]
        ) { result in
            switch result {
            case .success(let url): model.addLayer(importKind, file: url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $importingScene, allowedContentTypes: [.haishinKitScene, .json]) { result in
            switch result {
            case .success(let url): model.openSceneFile(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $exportingScene, document: sceneDocument, contentType: .haishinKitScene, defaultFilename: model.scene.name
        ) { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
        .confirmationDialog(
            String(localized: "Delete \(model.scene.name)?"), isPresented: $deletingScene, titleVisibility: .visible
        ) {
            Button(String(localized: "Delete scene"), role: .destructive) { model.deleteScene() }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "This scene and its object layout will be removed."))
        }
        .alert(
            String(localized: "Scene editor"),
            isPresented: Binding(
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(String(localized: "OK"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

struct SceneObjectInspector: View {
    @ObservedObject var model: SceneEditorModel
    @State private var draft: StudioLayer?
    @State private var webPage: StudioLayer?
    @State private var baseline: StudioLayer?
    @FocusState private var editing: Bool
    private var canvasWidth: Double { Double(model.scene.canvasWidth ?? 1280) }
    private var canvasHeight: Double { Double(model.scene.canvasHeight ?? 720) }

    var body: some View {
        StudioSection(title: String(localized: "Object inspector"), subtitle: String(localized: "Position and size in the \(Int(canvasWidth)) × \(Int(canvasHeight)) canvas")) {
            if model.selectedLayer?.kind == .unsupported {
                Text(String(localized: "This object is not supported on this platform. Its data is preserved in the scene file, and it is not rendered."))
                    .font(.callout).foregroundStyle(.secondary)
            } else if let layer = draft, model.selectedLayer != nil {
                TextField(String(localized: "Name"), text: field(\.name, fallback: layer.name)).focused($editing).onSubmit(
                    apply)
                if layer.kind == .input {
                    Stepper(String(localized: "Video input track: \(Int(layer.captureTrack))"), value: Binding(
                        get: { Int(draft?.captureTrack ?? 0) },
                        set: { draft?.captureTrack = UInt8($0); apply() }), in: 0...254)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        number("X", \.x, range: 0...canvasWidth)
                        number("Y", \.y, range: 0...canvasHeight)
                    }
                    GridRow {
                        number(String(localized: "Width"), \.width, range: min(24, canvasWidth)...canvasWidth)
                        number(String(localized: "Height"), \.height, range: min(24, canvasHeight)...canvasHeight)
                    }
                }
                if layer.kind == .image {
                    Toggle(String(localized: "Keep image aspect ratio"), isOn: Binding(
                        get: { draft?.imageAspectRatioLocked ?? true },
                        set: { draft?.imageAspectRatioLocked = $0 }))
                }
                Button(String(localized: "Apply layout")) { apply() }.disabled(model.busy)
                if layer.kind == .webView {
                    Button(String(localized: "Edit web page…"), systemImage: "globe") { webPage = model.selectedLayer }
                        .disabled(model.busy)
                    Text(String(localized: "Web page audio is not included.")).font(.caption).foregroundStyle(.secondary)
                }
                if layer.kind == .text {
                    Text(String(localized: "Text")).font(.callout.weight(.medium))
                    TextEditor(text: field(\.text, fallback: layer.text))
                        .frame(height: 80).border(.separator).focused($editing)
                    HStack {
                        number(String(localized: "Font size"), \.fontSize, range: 8...300)
                        ColorPicker(
                            String(localized: "Color"),
                            selection: Binding(
                                get: { Color(nsColor: color(draft?.color ?? "#FFFFFFFF")) },
                                set: { value in
                                    guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
                                    draft?.color = String(
                                        format: "#%02X%02X%02X%02X", Int((rgb.alphaComponent * 255).rounded()),
                                        Int((rgb.redComponent * 255).rounded()),
                                        Int((rgb.greenComponent * 255).rounded()),
                                        Int((rgb.blueComponent * 255).rounded()))
                                }))
                    }
                    Button(String(localized: "Apply text")) { apply() }.disabled(model.busy)
                }
                Text(String(localized: "Use Return or Apply to save changes. Drag objects to move; drag the bottom-right handle to resize."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                #if canImport(PAGHaishinKit)
                if let id = model.pagID, model.selectedObjectID == id {
                    Text(SamplePAGFile.editingMessage).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "Select an object in the list or preview.")).font(.callout).foregroundStyle(.secondary)
                }
                #else
                Text(String(localized: "Select an object in the list or preview.")).font(.callout).foregroundStyle(.secondary)
                #endif
            }
        }
        .onAppear { draft = model.selectedLayer; baseline = model.selectedLayer }
        .onChange(of: model.selectedObjectID) { _, _ in
            editing = false
            draft = model.selectedLayer
            baseline = model.selectedLayer
        }
        .onChange(of: model.selectedLayer) { _, value in
            if value?.kind == .webView {
                draft = value?.preservingWebLayoutDraft(draft, comparedTo: baseline)
            } else if !editing { draft = value }
            baseline = value
        }
        .sheet(item: $webPage) { layer in
            SceneWebPageEditor(initial: layer.webPageSettings) { settings in
                model.updateWebPage(id: layer.id, settings: settings)
            }
        }
    }

    private func field<T>(_ key: WritableKeyPath<StudioLayer, T>, fallback: T) -> Binding<T> {
        Binding(get: { draft?[keyPath: key] ?? fallback }, set: { draft?[keyPath: key] = $0 })
    }

    private func number(
        _ title: String, _ key: WritableKeyPath<StudioLayer, Double>, range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(
                title, value: field(key, fallback: range.lowerBound),
                format: .number.precision(.fractionLength(0...1))
            )
            .textFieldStyle(.roundedBorder).focused($editing).onSubmit(apply)
        }.frame(maxWidth: .infinity)
    }

    private func apply() {
        guard var value = draft else { return }
        guard [value.width, value.height, value.x, value.y, value.fontSize].allSatisfy(\.isFinite) else { return }
        if value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            value.name = value.kind.title
        }
        draft = value
        model.updateLayer(value)
        editing = false
    }

    private func color(_ hex: String) -> NSColor {
        let number = UInt32(hex.dropFirst(), radix: 16) ?? 0xFFFF_FFFF
        return NSColor(
            srgbRed: Double((number >> 16) & 255) / 255, green: Double((number >> 8) & 255) / 255,
            blue: Double(number & 255) / 255, alpha: Double((number >> 24) & 255) / 255)
    }
}

private struct SceneWebPageEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var url: String
    @State private var html: String
    @State private var frameRate: Int
    @State private var usesHTML: Bool
    @State private var saveError: String?
    let onApply: (StudioWebPageSettings) -> String?

    init(initial: StudioWebPageSettings, onApply: @escaping (StudioWebPageSettings) -> String?) {
        _url = State(initialValue: initial.url)
        _html = State(initialValue: initial.html)
        _frameRate = State(initialValue: min(30, max(1, initial.frameRate)))
        _usesHTML = State(initialValue: !initial.html.isEmpty)
        self.onApply = onApply
    }

    private var settings: StudioWebPageSettings {
        StudioWebPageSettings(url: url.trimmingCharacters(in: .whitespacesAndNewlines), html: usesHTML ? html : "", frameRate: frameRate)
    }

    private var validationMessage: String? {
        if usesHTML && html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Enter HTML to display.") }
        return settings.validationMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "Edit web page")).font(.title2.bold())
            Form {
                Picker(String(localized: "Source"), selection: $usesHTML) {
                    Text("URL").tag(false)
                    Text("HTML").tag(true)
                }.pickerStyle(.segmented)
                TextField(usesHTML ? String(localized: "Base URL (optional)") : String(localized: "Page URL"), text: $url)
                    .textFieldStyle(.roundedBorder)
                if usesHTML {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("HTML")
                        TextEditor(text: $html).font(.system(.body, design: .monospaced))
                            .frame(minHeight: 180).border(.separator)
                            .accessibilityLabel("HTML")
                    }
                }
                Stepper(value: $frameRate, in: 1...30) { Text(String(localized: "Snapshot rate: \(frameRate) fps")) }
            }
            if let validationMessage { Text(validationMessage).font(.callout).foregroundStyle(.red) }
            if let saveError { Text(saveError).font(.callout).foregroundStyle(.red) }
            Text(String(localized: "Web page audio is not included. Transparent page backgrounds are opaque on macOS."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(String(localized: "Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "Apply web page")) {
                    saveError = onApply(settings)
                    if saveError == nil { dismiss() }
                }
                    .keyboardShortcut(.defaultAction).disabled(validationMessage != nil)
            }
        }.padding(24).frame(minWidth: 520, idealWidth: 620, minHeight: 340)
    }
}


/// UI-only outline of existing scenes and their flat layer arrays. Expanding never switches output.
struct PublishSceneSidebar: View {
    @ObservedObject var model: SceneEditorModel
    let live: Bool
    var canEdit: @MainActor () -> Bool = { true }
    @Environment(\.isEnabled) private var isEnabled
    @State private var expanded = Set<String>()
    @State private var switchTarget: String?
    @State private var confirmingSwitch = false
    @State private var confirmingNewScene = false
    @State private var actions = false
    @State private var editingObject = false
    @State private var importKind: StudioLayer.Kind = .image
    @State private var importing = false
    #if canImport(PAGHaishinKit)
    @State private var importingPAG = false
    #endif
    @State private var addingSceneID: String?
    @State private var editingSceneID: String?
    @State private var pendingSceneRenameID: String?
    @State private var renameTransition: Task<Void, Never>?
    @State private var sceneNameDraft = ""
    @FocusState private var focusedSceneName: String?
    @State private var layerDragSession = SceneLayerDragSession()
    private var layerDrag: SceneLayerDrag? {
        get { layerDragSession.drag }
        nonmutating set { layerDragSession.drag = newValue }
    }
    @State private var layerInsertion: SceneLayerInsertion?
    @State private var layerRowHeights: [String: CGFloat] = [:]
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing: 8) {
                Label("Scenes and sources", systemImage: "sidebar.left").font(.headline)
                Spacer(minLength: 0)
                SampleSceneFileButtons(model: model, live: live, canEdit: canEdit)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(model.scenes) { scene in
                        let isCurrent = scene.id == model.selectedSceneID
                        let layers = isCurrent ? model.scene.layers : scene.layers
                        DisclosureGroup(isExpanded: Binding(
                            get: { expanded.contains(scene.id) },
                            set: { if $0 { expanded.insert(scene.id) } else { expanded.remove(scene.id) } }
                        )) {
                            VStack(alignment: .leading, spacing: 8) {
                                if layers.isEmpty {
                                    Text(isCurrent ? String(localized: "Right-click here to add a source.") : String(localized: "Switch to this scene to edit its objects."))
                                        .font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                #if canImport(PAGHaishinKit)
                                if isCurrent, let filename = model.pagFilename {
                                    HStack {
                                        Button(filename) { model.selectedObjectID = model.pagID; editingObject = true }.lineLimit(1)
                                        Spacer(minLength: 0)
                                        Button(role: .destructive) { model.removePAG() } label: { Image(systemName: "trash") }.accessibilityLabel(String(localized: "Delete object"))
                                    }
                                    Text(SamplePAGFile.persistenceMessage).font(.caption).foregroundStyle(.secondary)
                                }
                                #endif
                                ForEach(layers.reversed()) { layer in
                                    sourceRow(layer, sceneID: scene.id, isCurrent: isCurrent)
                                }
                                if isCurrent && !layers.isEmpty {
                                    Color.clear.frame(height: 14).contentShape(Rectangle())
                                        .overlay(alignment: .top) { insertionLine(sceneID: scene.id, targetID: nil, above: false) }
                                        .onDrop(of: [UTType.studioLayerOrder], delegate: layerDrop(sceneID: scene.id, targetID: nil, height: 14))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                            .padding(8)
                            .contentShape(Rectangle())
                            .contextMenu {
                                if !isCurrent {
                                    Button(String(localized: "Switch to this scene"), systemImage: "play.circle") {
                                        switchTarget = scene.id
                                        if live { confirmingSwitch = true } else { model.selectScene(scene.id) }
                                    }
                                    Divider()
                                }
                                sourceActions(sceneID: scene.id).disabled(!isCurrent)
                            }
                        } label: {
                            sceneTitle(scene, isCurrent: isCurrent)
                        }
                        .disclosureGroupStyle(SceneExplorerStyle(isCurrent: isCurrent))
                    }
                    Button {
                        if live { confirmingNewScene = true } else { model.addScene() }
                    } label: {
                        Image(systemName: "plus").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "New scene"))
                    .accessibilityLabel(String(localized: "New scene"))
                    .confirmationDialog("Add and switch to a new scene?", isPresented: $confirmingNewScene) {
                        Button("Add scene and switch", role: .destructive) { model.addScene() }
                        Button(String(localized: "Cancel"), role: .cancel) {}
                    } message: { Text("The new scene will replace the current mixer output in live streams.") }
                }.padding(2)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16).background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.busy)
        .popover(isPresented: $actions) {
            SceneEditorView(model: model, confirmLiveSwitch: live).frame(width: 620, height: 430).padding(12)
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: importKind == .image ? [.image] : [.movie]) { result in
            guard addingSceneID == model.selectedSceneID, isEnabled, canEdit() else { return }
            switch result {
            case .success(let url): model.addLayer(importKind, file: url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        #if canImport(PAGHaishinKit)
        .fileImporter(isPresented: $importingPAG, allowedContentTypes: [UTType(filenameExtension: "pag") ?? .data]) { result in
            guard addingSceneID == model.selectedSceneID, isEnabled, canEdit() else { return }
            switch result {
            case .success(let url): model.addPAG(url)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        #endif
        .alert(String(localized: "Scene editor"), isPresented: Binding(
            get: { !actions && model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button(String(localized: "OK"), role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $editingObject) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button("Done") { editingObject = false }.keyboardShortcut(.cancelAction)
                }
                ScrollView { SceneObjectInspector(model: model) }
            }.padding(20).frame(width: 520, height: 600)
        }
        .onAppear {expanded.insert(model.selectedSceneID)}
        .onChange(of:model.selectedSceneID) {_,id in
            expanded.insert(id); layerDrag = nil; layerInsertion = nil
            layerRowHeights = [:]; model.hoveredObjectID = nil
        }
        .onDisappear {
            layerDrag = nil; layerInsertion = nil; model.hoveredObjectID = nil
            cancelSceneRename()
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { layerDrag = nil; layerInsertion = nil; model.hoveredObjectID = nil }
        }
        .onChange(of:model.selectedObjectID) {_,_ in actions = false}
        .onChange(of: focusedSceneName) { old, new in
            guard let old, old == editingSceneID, new != old else { return }
            Task { @MainActor in
                await model.waitForOperation()
                guard editingSceneID == old, focusedSceneName != old, pendingSceneRenameID == nil else { return }
                commitSceneRename()
            }
        }
        .onChange(of: model.busy) { _, busy in
            if busy { layerDrag = nil; layerInsertion = nil; model.hoveredObjectID = nil }
        }
        .confirmationDialog("Switch scene now?",isPresented:$confirmingSwitch) {
            Button("Switch scene",role:.destructive) {if let switchTarget {model.selectScene(switchTarget)}}
        } message: {Text("This changes the mixer output immediately, including any live streams.")}
    }

    @ViewBuilder private func sourceActions(sceneID: String) -> some View {
        Button(String(localized: "Capture input"), systemImage: "video") { addSource(.input, sceneID: sceneID) }
        Button(String(localized: "Test signal"), systemImage: "tv") { addSource(.testSignal, sceneID: sceneID) }
        Button("WebView", systemImage: "globe") { addSource(.webView, sceneID: sceneID) }
        Button(String(localized: "8-bit Cat"), systemImage: "play.rectangle.on.rectangle") { addSource(.cat, sceneID: sceneID) }
        Button(String(localized: "Text"), systemImage: "textformat") { addSource(.text, sceneID: sceneID) }
        Button(String(localized: "Image file…"), systemImage: "photo") { addingSceneID = sceneID; importKind = .image; importing = true }
        Button(String(localized: "Video file…"), systemImage: "film") { addingSceneID = sceneID; importKind = .video; importing = true }
        #if canImport(PAGHaishinKit)
        Button("PAG…", systemImage: "film.stack") { addingSceneID = sceneID; importingPAG = true }
        #endif
    }
    private func addSource(_ kind: StudioLayer.Kind, sceneID: String) {
        guard isEnabled, canEdit(), !model.busy, model.selectedSceneID == sceneID else { return }
        model.addLayer(kind)
    }

    private func sceneTitle(_ scene: StudioScene, isCurrent: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder").frame(width: 16).foregroundStyle(.secondary).accessibilityHidden(true)
            if editingSceneID == scene.id {
                TextField(String(localized: "Scene name"), text: $sceneNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedSceneName, equals: scene.id)
                    .onSubmit { commitSceneRename() }
                    .onExitCommand { cancelSceneRename() }
                    .task { focusedSceneName = scene.id }
            } else {
                Button { beginSceneRename(scene) } label: {
                    Text(scene.name).font(.callout.weight(.medium)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Rename scene") + ": " + scene.name)
                .accessibilityLabel(String(localized: "Rename scene") + ": " + scene.name)
                .contextMenu {
                    Button(String(localized: "Rename scene")) { beginSceneRename(scene) }
                    Button(String(localized: "Scene actions and files…"), systemImage: "folder") { actions = true }
                        .disabled(!isCurrent)
                }
            }
            Group {
                if isCurrent {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        .help(String(localized: "In mixer"))
                        .accessibilityLabel(String(localized: "In mixer"))
                } else {
                    Button {
                        switchTarget = scene.id
                        if live { confirmingSwitch = true } else { model.selectScene(scene.id) }
                    } label: {
                        Image(systemName: "play.circle").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Switch to this scene") + ": " + scene.name)
                    .accessibilityLabel(String(localized: "Switch to this scene") + ": " + scene.name)
                }
            }.font(.system(size: 16)).frame(width: 32, height: 32)
        }.frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
    }

    private func beginSceneRename(_ scene: StudioScene) {
        guard isEnabled, canEdit() else { return }
        pendingSceneRenameID = scene.id
        renameTransition?.cancel()
        renameTransition = Task { @MainActor in
            // Saving metadata may finish between two SwiftUI evaluations. Wait
            // for the operation itself rather than observing a busy true/false edge.
            await model.waitForOperation()
            guard !Task.isCancelled, pendingSceneRenameID == scene.id else { return }
            if let current = editingSceneID, current != scene.id {
                commitSceneRename()
                await model.waitForOperation()
            }
            guard !Task.isCancelled, pendingSceneRenameID == scene.id else { return }
            pendingSceneRenameID = nil
            guard !model.busy, isEnabled, canEdit(),
                  let current = model.scenes.first(where: { $0.id == scene.id }) else { return }
            sceneNameDraft = current.name
            editingSceneID = current.id
            focusedSceneName = current.id
        }
    }
    private func commitSceneRename() {
        guard let id = editingSceneID, !model.busy else { return }
        let value = sceneNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        editingSceneID = nil
        focusedSceneName = nil
        guard !value.isEmpty, model.scenes.first(where: { $0.id == id })?.name != value else { return }
        model.renameScene(id: id, name: value)
    }
    private func cancelSceneRename() {
        renameTransition?.cancel()
        renameTransition = nil
        pendingSceneRenameID = nil
        editingSceneID = nil
        focusedSceneName = nil
    }

    private func sourceRow(_ layer: StudioLayer, sceneID: String, isCurrent: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if isCurrent {
                    layerName(layer).overlay {
                        SceneLayerDragSource(name: layer.name, symbol: layer.kind.symbol,
                            begin: { startLayerDrag(layer, sceneID: sceneID) },
                            select: { if isEnabled && canEdit() && !model.busy { model.selectedObjectID = layer.id } },
                            invalidate: { layerDrag = nil },
                            ended: { moved in
                                layerInsertion = nil
                                if !moved { layerDrag = nil }
                            }).accessibilityHidden(true)
                    }
                } else {
                    layerName(layer).disabled(true)
                }
            }.layoutPriority(1)
            if isCurrent {
                HStack(spacing: 4) {
                    Button {
                        model.selectedObjectID = layer.id
                        editingObject = true
                    } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Edit object…") + ": " + layer.name)
                    .accessibilityLabel(String(localized: "Edit object…") + ": " + layer.name)
                    Button {
                        var changed = layer; changed.visible.toggle(); model.updateLayer(changed)
                    } label: {
                        Image(systemName: layer.visible && layer.kind != .unsupported ? "eye" : "eye.slash")
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.borderless)
                    .help((layer.visible ? String(localized: "Hide object") : String(localized: "Show object")) + ": " + layer.name)
                    .accessibilityLabel((layer.visible ? String(localized: "Hide object") : String(localized: "Show object")) + ": " + layer.name)
                    .disabled(layer.kind == .unsupported)
                }.fixedSize()
            }
        }
        .font(.callout).frame(minHeight: 32)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(isCurrent && layer.id == model.selectedObjectID ? Color.accentColor.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside, isCurrent { model.hoveredObjectID = layer.id }
            else if model.hoveredObjectID == layer.id { model.hoveredObjectID = nil }
        }
        .onDisappear { if model.hoveredObjectID == layer.id { model.hoveredObjectID = nil } }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if isCurrent { layerRowHeights[layer.id] = $0 } }
        .overlay(alignment: .top) { insertionLine(sceneID: sceneID, targetID: layer.id, above: true) }
        .overlay(alignment: .bottom) { insertionLine(sceneID: sceneID, targetID: layer.id, above: false) }
        .onDrop(of: [UTType.studioLayerOrder], delegate: layerDrop(sceneID: sceneID, targetID: layer.id, height: layerRowHeights[layer.id] ?? 40))


    }

    private func layerName(_ layer: StudioLayer) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: layer.kind.symbol).frame(width: 16).accessibilityHidden(true)
            Text(layer.name).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedObjectID = layer.id }
        .focusable()
        .onKeyPress(.return) { model.selectedObjectID = layer.id; return .handled }
        .onKeyPress(.space) { model.selectedObjectID = layer.id; return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(layer.name)
        .accessibilityAddTraits(.isButton)
        .help(layer.name)
    }
    private func startLayerDrag(_ layer: StudioLayer, sceneID: String) -> Data? {
        guard isEnabled, canEdit(), !model.busy, model.selectedSceneID == sceneID else { return nil }
        let drag = SceneLayerDrag(token: UUID(), sceneID: sceneID, layerID: layer.id)
        layerDrag = drag; layerInsertion = nil
        return drag.payload
    }
    @ViewBuilder private func insertionLine(sceneID: String, targetID: String?, above: Bool) -> some View {
        if layerInsertion == SceneLayerInsertion(sceneID: sceneID, targetID: targetID, above: above) {
            Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    private func layerDrop(sceneID: String, targetID: String?, height: CGFloat) -> SceneLayerDropDelegate {
        SceneLayerDropDelegate(sceneID: sceneID, targetID: targetID, height: height,
            enabled: isEnabled && canEdit() && !model.busy && model.selectedSceneID == sceneID,
            session: layerDragSession, insertion: $layerInsertion) { provider, expected, placement in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.studioLayerOrder.identifier) { data, _ in
                    Task { @MainActor in
                        defer {
                            if layerDrag == expected { layerDrag = nil; layerInsertion = nil }
                        }
                        guard let data, data.count <= 4096, canEdit(), !model.busy,
                              expected.accepts(data, current: layerDrag, sceneID: sceneID, activeSceneID: model.selectedSceneID) else { return }
                        model.reorderLayer(expected.layerID, sceneID: sceneID, relativeTo: placement.targetID, above: placement.above)
                    }
                }
            }
    }
}

private extension UTType {
    static let studioLayerOrder = UTType(exportedAs: "com.haishinkit.example.layer-order", conformingTo: .data)
}

/// Keep AppKit's drag session independent of SwiftUI row updates.
private struct SceneLayerDragSource: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let name: String
    let symbol: String
    let begin: () -> Data?
    let select: () -> Void
    let invalidate: () -> Void
    let ended: (Bool) -> Void
    func makeNSView(context: Context) -> SourceView { SourceView() }
    func updateNSView(_ view: SourceView, context: Context) {
        view.interactionEnabled = isEnabled
        if !isEnabled { invalidate() }
        view.name = name; view.symbol = symbol
        view.begin = begin; view.select = select; view.ended = ended
    }
    final class SourceView: NSView, NSDraggingSource {
        var interactionEnabled = true {
            didSet { if !interactionEnabled { origin = nil } }
        }
        var name = ""
        var symbol = ""
        var begin: (() -> Data?)?
        var select: (() -> Void)?
        var ended: ((Bool) -> Void)?
        private var origin: NSPoint?
        private var dragging = false
        override func mouseDown(with event: NSEvent) {
            guard interactionEnabled else { return }
            origin = event.locationInWindow; dragging = false
        }
        override func mouseUp(with event: NSEvent) {
            if interactionEnabled, !dragging, origin != nil { select?() }
            origin = nil
        }
        override func mouseDragged(with event: NSEvent) {
            guard interactionEnabled, !dragging, let origin,
                  hypot(event.locationInWindow.x - origin.x, event.locationInWindow.y - origin.y) >= 4,
                  let data = begin?() else { return }
            dragging = true
            let item = NSPasteboardItem()
            item.setData(data, forType: NSPasteboard.PasteboardType(UTType.studioLayerOrder.identifier))
            let drag = NSDraggingItem(pasteboardWriter: item)
            let image = NSImage(size: NSSize(width: max(120, bounds.width), height: 28), flipped: false) { rect in
                NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
                NSImage(systemSymbolName: self.symbol, accessibilityDescription: nil)?.draw(in: NSRect(x: 6, y: 6, width: 16, height: 16))
                (self.name as NSString).draw(in: NSRect(x: 30, y: 5, width: rect.width - 36, height: 20),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
                return true
            }
            let point = convert(event.locationInWindow, from: nil)
            drag.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 14, width: image.size.width, height: image.size.height), contents: image)
            beginDraggingSession(with: [drag], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            interactionEnabled && context == .withinApplication ? .move : []
        }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false; origin = nil; ended?(operation == .move)
        }
    }
}

private final class SceneLayerDragSession {
    var drag: SceneLayerDrag?
}

private struct SceneLayerDropDelegate: DropDelegate {
    let sceneID: String
    let targetID: String?
    let height: CGFloat
    let enabled: Bool
    let session: SceneLayerDragSession
    private var drag: SceneLayerDrag? { session.drag }
    @Binding var insertion: SceneLayerInsertion?
    let accept: (NSItemProvider, SceneLayerDrag, SceneLayerInsertion) -> Void
    func validateDrop(info: DropInfo) -> Bool {
        guard enabled, let drag, drag.sceneID == sceneID, drag.layerID != targetID else { return false }
        // onDrop filters the private type; authenticate its bounded payload at
        // commit time, rather than optional pasteboard suggested-name metadata.
        return true
    }
    private func placement(_ info: DropInfo) -> SceneLayerInsertion {
        SceneLayerInsertion(sceneID: sceneID, targetID: targetID, above: targetID != nil && info.location.y < max(1, height) / 2)
    }
    func dropEntered(info: DropInfo) { if validateDrop(info: info) { insertion = placement(info) } }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        insertion = placement(info)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) {
        if insertion?.sceneID == sceneID && insertion?.targetID == targetID { insertion = nil }
    }
    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info), let drag, let provider = info.itemProviders(for: [UTType.studioLayerOrder]).first else { return false }
        accept(provider, drag, placement(info)); insertion = nil
        return true
    }
}

/// Explorer-like disclosure: only the leading chevron expands the tree.
private struct SceneExplorerStyle: DisclosureGroupStyle {
    let isCurrent: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        configuration.isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).frame(width: 24, height: 32)
                }
                .buttonStyle(.borderless)
                .help(configuration.isExpanded ? String(localized: "Collapse scene sources") : String(localized: "Expand scene sources"))
                .accessibilityLabel(configuration.isExpanded ? String(localized: "Collapse scene sources") : String(localized: "Expand scene sources"))
                .accessibilityValue(configuration.isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
                configuration.label
            }
            .padding(.horizontal, 4)
            .background(isCurrent ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 4))
            if configuration.isExpanded {
                configuration.content.padding(.leading, 24).padding(.bottom, 4)
            }
        }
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

struct SceneLayerDrag: Codable, Equatable {
    let token: UUID
    let sceneID: String
    let layerID: String
    // IDs remain in the local session: imported scenes may use arbitrarily long IDs.
    var payload: Data { Data(token.uuidString.utf8) }
    func accepts(_ data: Data, current: Self?, sceneID: String, activeSceneID: String) -> Bool {
        data == payload && matches(current, sceneID: sceneID, activeSceneID: activeSceneID)
    }
    func matches(_ current: Self?, sceneID: String, activeSceneID: String) -> Bool {
        self == current && self.sceneID == sceneID && sceneID == activeSceneID
    }
}

struct SceneLayerInsertion: Equatable {
    let sceneID: String
    let targetID: String?
    let above: Bool
}

/// Use the sample's existing single-scene reader/writer, without a new document model.
private struct SampleSceneFileButtons: View {
    @ObservedObject var model: SceneEditorModel
    let live: Bool
    let canEdit: @MainActor () -> Bool
    @State private var importing = false
    @State private var exporting = false
    @State private var preparing = false
    @State private var document: SceneFileDocument?
    @State private var pendingImport: URL?
    @State private var confirmingImport = false
    var body: some View {
        HStack(spacing: 4) {
            Button { importing = true } label: { Image(systemName: "folder").frame(width: 28, height: 28) }
                .help(String(localized: "Open scene file…")).accessibilityLabel(String(localized: "Open scene file…"))
            Button {
                guard canEdit(), !model.busy, !preparing else { return }
                preparing = true
                Task { @MainActor in
                    defer { preparing = false }
                    if let value = await model.sceneDocument(), canEdit() { document = value; exporting = true }
                }
            } label: { Image(systemName: "square.and.arrow.up").frame(width: 28, height: 28) }
                .help(String(localized: "Save scene file…")).accessibilityLabel(String(localized: "Save scene file…"))
        }.buttonStyle(.borderless).disabled(model.busy || !canEdit() || preparing)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.haishinKitScene, .json]) { result in
            guard canEdit(), !model.busy else { return }
            switch result {
            case .success(let url):
                if live { pendingImport = url; confirmingImport = true } else { model.openSceneFile(url) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .confirmationDialog("Switch scene now?", isPresented: $confirmingImport) {
            Button("Switch scene", role: .destructive) {
                if let url = pendingImport, canEdit(), !model.busy { model.openSceneFile(url) }; pendingImport = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) { pendingImport = nil }
        } message: { Text("This changes the mixer output immediately, including any live streams.") }
        .fileExporter(isPresented: $exporting, document: document, contentType: .haishinKitScene, defaultFilename: model.scene.name) { result in
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
    }
}
