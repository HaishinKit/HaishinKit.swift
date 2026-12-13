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
            usesInspector: true, locksImageAspectRatio: editor.selectedLayer?.imageAspectRatioLocked ?? true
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


/// Scene selection stays separate from disclosure and object selection, as in Studio.
struct PublishSceneSidebar: View {
    @ObservedObject var model: SceneEditorModel
    let live: Bool
    @State private var expanded = Set<String>()
    @State private var pendingSceneID: String?
    @State private var editing = false
    @State private var editingObject = false
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(String(localized: "Scenes"), systemImage: "square.stack").font(.headline)
                Spacer()
                Button { editing = true } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Scene actions"))
                    .accessibilityLabel(String(localized: "Scene actions"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.scenes) { scene in
                        let current = scene.id == model.selectedSceneID
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Button {
                                    if expanded.contains(scene.id) { expanded.remove(scene.id) } else { expanded.insert(scene.id) }
                                } label: {
                                    Image(systemName: expanded.contains(scene.id) ? "chevron.down" : "chevron.right")
                                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 24, height: 32)
                                }.buttonStyle(.plain)
                                    .help(expanded.contains(scene.id) ? String(localized: "Collapse scene") : String(localized: "Expand scene"))
                                    .accessibilityLabel(expanded.contains(scene.id) ? String(localized: "Collapse scene") : String(localized: "Expand scene"))
                                Button {
                                    guard !current else { return }
                                    if live { pendingSceneID = scene.id } else { model.selectScene(scene.id) }
                                } label: {
                                    HStack {
                                        Text(scene.name).fontWeight(current ? .medium : .regular).lineLimit(1)
                                        Spacer(minLength: 4)
                                        Image(systemName: current ? "checkmark.circle.fill" : "circle")
                                    }.frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(scene.name + " · " + String(localized: "Switch scene"))
                            }
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .background(current ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            if expanded.contains(scene.id) {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(scene.layers.reversed()) { layer in
                                        HStack(spacing: 8) {
                                            Button { model.selectedObjectID = layer.id; editingObject = true } label: {
                                                HStack(spacing: 8) {
                                                    Image(systemName: layer.kind.symbol).foregroundStyle(.secondary).frame(width: 16)
                                                    Text(layer.name).lineLimit(1).help(layer.name)
                                                    Spacer(minLength: 0)
                                                }.contentShape(Rectangle())
                                            }.frame(maxWidth: .infinity, alignment: .leading).buttonStyle(.plain)
                                            Button {
                                                var updated = layer; updated.visible.toggle(); model.updateLayer(updated)
                                            } label: { Image(systemName: layer.visible ? "eye" : "eye.slash").frame(width: 28, height: 28) }
                                                .buttonStyle(.borderless)
                                                .help(layer.visible ? String(localized: "Hide object") : String(localized: "Show object"))
                                                .accessibilityLabel(layer.visible ? String(localized: "Hide object") : String(localized: "Show object"))
                                        }
                                        .padding(.horizontal, 6).padding(.vertical, 4)
                                        .background(current && model.selectedObjectID == layer.id ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 4))
                                        .disabled(!current || layer.kind == .unsupported)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 28)
                            }
                        }
                    }
                    addSceneButton
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.busy)
        .onAppear { expanded.insert(model.selectedSceneID) }
        .onChange(of: model.selectedSceneID) { _, id in expanded.insert(id) }
        .confirmationDialog("Switch scene now?", isPresented: Binding(get: { pendingSceneID != nil }, set: { if !$0 { pendingSceneID = nil } })) {
            Button("Switch scene", role: .destructive) { if let id = pendingSceneID { model.selectScene(id) }; pendingSceneID = nil }
        } message: { Text("This changes the mixer output immediately, including any live streams.") }
        .sheet(isPresented: $editingObject) {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Spacer(); Button("Done") { editingObject = false }.keyboardShortcut(.cancelAction) }
                ScrollView { SceneObjectInspector(model: model) }
            }.padding(20).frame(width: 520, height: 600)
        }
        .popover(isPresented: $editing) {
            SceneEditorView(model: model, confirmLiveSwitch: live).frame(width: 620, height: 430).padding(12)
        }
    }
    private var addSceneButton: some View {
        Button {
            if live { adding = true } else { model.addScene() }
        } label: {
            Label(String(localized: "New scene"), systemImage: "plus")
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderless)
        .confirmationDialog("Switch scene now?", isPresented: $adding) {
            Button(String(localized: "New scene"), role: .destructive) { model.addScene() }
        } message: { Text("This changes the mixer output immediately, including any live streams.") }
    }
}
