import AVFoundation
import CoreImage
import HaishinKit
import SwiftUI
#if canImport(PAGScreenObjects)
import PAGScreenObjects
import UniformTypeIdentifiers

enum SamplePAGFile {
    static var editingMessage: String {
        Locale.current.language.languageCode?.identifier == "ja"
            ? "PAGはプレビューで移動・拡縮できます。追加 → PAGからファイルを差し替えられます。"
            : "Move or resize PAG in the preview. Choose Add → PAG to replace its file."
    }
    static var persistenceMessage: String {
        Locale.current.language.languageCode?.identifier == "ja"
            ? "PAGは一時的なレイヤーです。シーン保存と音声には対応していません。"
            : "PAG is a temporary layer. Scene saving and audio are unsupported."
    }
    static func read(_ url: URL) throws -> Data {
        guard url.pathExtension.lowercased() == "pag" else { throw CocoaError(.fileReadCorruptFile) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let data = try input.read(upToCount: 16 * 1024 * 1024 + 1) ?? Data()
        guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        guard data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        return data
    }
}
#endif

private enum PreviewInput: Sendable {
    case tap(CGPoint)
    case begin(CGPoint, isPinch: Bool = false)
    case translate(CGPoint)
    case pinch(CGPoint, CGPoint, CGFloat)
    case scroll(CGPoint, CGFloat)
    case end
}

private enum OverlayKind: String, CaseIterable, Identifiable, Sendable {
    case text = "Text"
    case image = "Sample image"
    case video = "Sample video"
    #if os(iOS)
    case cat = "8-bit Cat"
    #endif

    var id: String { rawValue }
}

private struct PreviewSelection: Equatable, Sendable {
    let id: String
    let bounds: CGRect
}

private struct SelectionTask: Equatable {
    let id: String?
    let hoveredID: String?
    let size: CGSize
}

private enum PreviewAction: Sendable {
    case none
    case add(CGPoint)
    case edit(String, String)
    case swipe(CGFloat)
}

@ScreenActor
private final class PreviewSceneEditor {
    nonisolated static let idPrefix = "example-overlay-"
    private let mixer: MediaMixer
    private let editAllObjects: Bool
    private var target: ScreenObject?
    private var editingBounds: CGRect?
    private var previous: CGPoint?
    private var gestureStart: CGPoint?
    #if os(macOS)
    private struct CornerStart {
        let id: String
        let bounds: CGRect
        let size: CGSize
        let margin: NSEdgeInsets
        let horizontal: ScreenObject.HorizontalAlignment
        let vertical: ScreenObject.VerticalAlignment
        let text: [String: String]?
        var hasChanged = false
    }
    private var cornerStart: CornerStart?
    #endif
    #if canImport(PAGScreenObjects) && os(iOS)
    private var pagActive = true
    #endif
    private var resizeEdit: (id: String, rendered: CGRect, requested: CGRect)?

    nonisolated init(mixer: MediaMixer, editAllObjects: Bool = false) {
        self.mixer = mixer
        self.editAllObjects = editAllObjects
    }

    func handle(
        _ input: PreviewInput, size: CGSize, gravity: AVLayerVideoGravity, focus: String?
    ) async -> (String?, PreviewAction) {
        let screen = await mixer.screen
        let editor = ScreenObjectEditor(screen: screen)
        guard let coordinates = ScreenCoordinateTransform(screenSize: screen.size, previewSize: size, videoGravity: gravity) else {
            return (focus, .none)
        }
        switch input {
        case .scroll:
            break
        default:
            resizeEdit = nil
        }
        switch input {
        case .tap(let point):
            let position = coordinates.toScreen(point)
            guard CGRect(origin: .zero, size: screen.size).contains(position) else {
                return (nil, .none)
            }
            let object = hitTest(editor, position)
            if let text = object as? TextScreenObject {
                return (text.id, .edit(text.id, text.string))
            }
            return (object?.id, object == nil ? .add(position) : .none)
        case .begin(let point, let isPinch):
            let object = (isPinch ? target : nil) ?? hitTest(editor, coordinates.toScreen(point))
            editingBounds = isPinch && object === target ? editingBounds ?? object?.bounds : object?.bounds
            target = object
            previous = point
            gestureStart = isPinch ? nil : point
            return (object?.id ?? focus, .none)
        case .translate(let point):
            defer { previous = point }
            guard let target, let bounds = editingBounds, let previous else { return (focus, .none) }
            editingBounds = editor.transform(
                target, bounds: bounds, anchor: coordinates.toScreen(previous), destination: coordinates.toScreen(point)
            )
        case .pinch(let anchor, let destination, let scale):
            gestureStart = nil
            guard let target, let bounds = editingBounds else { return (focus, .none) }
            editingBounds = editor.transform(
                target, bounds: bounds, anchor: coordinates.toScreen(anchor),
                destination: coordinates.toScreen(destination), scale: scale
            )
        case .scroll(let location, let scale):
            let point = coordinates.toScreen(location)
            guard let object = hitTest(editor, point) else { return (focus, .none) }
            resize(object, with: editor, anchor: point, scale: scale)
            return (object.id, .none)
        case .end:
            defer {
                target = nil
                editingBounds = nil
                previous = nil
                gestureStart = nil
            }
            if target == nil, let start = gestureStart, let previous {
                let x = previous.x - start.x
                let y = previous.y - start.y
                if abs(x) >= 50, abs(x) > abs(y) {
                    return (focus, .swipe(x))
                }
            }
        }
        return (focus, .none)
    }

    #if os(macOS)
    func resizeCorner(id: String, translation: CGSize, previewSize: CGSize, gravity: AVLayerVideoGravity, locksImageAspectRatio: Bool) async {
        let screen = mixer.screen
        guard let object = screen.findById(id), object.isVisible, object.parent != nil, object.parent?.parent == nil,
            let coordinates = ScreenCoordinateTransform(screenSize: screen.size, previewSize: previewSize, videoGravity: gravity),
            translation.width.isFinite, translation.height.isFinite else { return }
        if cornerStart?.id != id {
            let bounds = object.bounds.isEmpty ? object.makeBounds(object.size) : object.bounds
            guard !bounds.isEmpty, !bounds.isInfinite else { return }
            cornerStart = CornerStart(id: id, bounds: bounds, size: object.size, margin: object.layoutMargin,
                horizontal: object.horizontalAlignment, vertical: object.verticalAlignment,
                text: (object as? TextScreenObject)?.elements)
        }
        guard let start = cornerStart else { return }
        let isAtStart = translation == .zero
        guard !isAtStart || start.hasChanged else { return }
        // Reapply a gesture's original geometry, so absolute drag translations never compound.
        object.size = start.size
        object.layoutMargin = start.margin
        object.horizontalAlignment = start.horizontal
        object.verticalAlignment = start.vertical
        if let text = object as? TextScreenObject, let elements = start.text { text.elements = elements }
        if isAtStart {
            editingBounds = start.bounds
            target = object
            object.invalidateLayout()
            return
        }
        cornerStart?.hasChanged = true
        let zero = coordinates.toScreen(.zero)
        let point = coordinates.toScreen(CGPoint(x: translation.width, y: translation.height))
        let width = max(1, start.bounds.width + point.x - zero.x)
        let height = max(1, start.bounds.height + point.y - zero.y)
        let editor = ScreenObjectEditor(screen: screen)
        if object is ImageScreenObject, !locksImageAspectRatio {
            object.size = CGSize(width: min(8192, width), height: min(8192, height))
        } else {
            let denominator = start.bounds.width * start.bounds.width + start.bounds.height * start.bounds.height
            var scale = (width * start.bounds.width + height * start.bounds.height) / denominator
            if editAllObjects {
                scale = min(scale, min(8192 / max(1, start.size.width), 8192 / max(1, start.size.height)))
                if let font = (start.text?["fontSize"]).flatMap(Double.init), font > 0 { scale = min(scale, 1024 / CGFloat(font)) }
            }
            _ = editor.transform(object, bounds: start.bounds, anchor: start.bounds.origin,
                destination: start.bounds.origin, scale: max(0.01, scale))
        }
        // Corner resizing keeps its opposite corner fixed, including at canvas edges.
        object.horizontalAlignment = .left
        object.verticalAlignment = .top
        object.layoutMargin = .init(top: start.bounds.minY, left: start.bounds.minX, bottom: 0, right: 0)
        editingBounds = object.makeBounds(object.size)
        object.invalidateLayout()
        target = object
    }

    func finishCornerResize() {
        cornerStart = nil
        target = nil
        editingBounds = nil
    }
    #endif

    private func resize(
        _ object: ScreenObject,
        with editor: ScreenObjectEditor,
        anchor: CGPoint? = nil,
        scale: CGFloat
    ) {
        let rendered = object.bounds
        let bounds = if let resizeEdit, resizeEdit.id == object.id, resizeEdit.rendered == rendered {
            resizeEdit.requested
        } else {
            rendered
        }
        let point = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        if let requested = editor.transform(object, bounds: bounds, anchor: point, destination: point, scale: scale) {
            resizeEdit = (object.id, rendered, requested)
        }
    }

    func selection(id: String, size: CGSize, gravity: AVLayerVideoGravity) async -> PreviewSelection? {
        let screen = await mixer.screen
        guard let object = screen.findById(id), object.isVisible, object.parent != nil,
              let coordinates = ScreenCoordinateTransform(screenSize: screen.size, previewSize: size, videoGravity: gravity) else {
            return nil
        }
        let rect = coordinates.toPreview(target === object ? editingBounds ?? object.bounds : object.bounds)
        let visible = rect.intersection(CGRect(origin: .zero, size: size))
        return visible.isEmpty ? nil : PreviewSelection(id: id, bounds: visible)
    }

    func add(_ kind: OverlayKind, at position: CGPoint) async throws -> String {
        let screen = await mixer.screen
        let id = Self.idPrefix + UUID().uuidString
        let object: ScreenObject
        switch kind {
        case .text:
            let text = TextScreenObject(id: id)
            text.string = String(localized: "New text")
            object = text
        case .image:
            let image = ImageScreenObject(id: id)
            guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
                  let sample = CIImage(contentsOf: url) else {
                throw CocoaError(.fileNoSuchFile)
            }
            image.ciImage = sample
            image.size = CGSize(width: 160, height: 160)
            object = image
        case .video:
            let video = AssetScreenObject(id: id)
            guard let url = Bundle.main.url(forResource: "SampleVideo_360x240_5mb", withExtension: "mp4") else {
                throw CocoaError(.fileNoSuchFile)
            }
            video.size = CGSize(width: 180, height: 120)
            video.isLooping = true
            try video.startReading(AVURLAsset(url: url))
            object = video
        #if os(iOS)
        case .cat:
            object = try await SampleLottie.makeCat(id: id)
        #endif
        }
        try screen.addChild(object)
        ScreenObjectEditor(screen: screen).move(
            object,
            to: CGPoint(x: position.x - object.size.width / 2, y: position.y - object.size.height / 2),
            size: object.size
        )
        return id
    }

    #if canImport(PAGScreenObjects) && os(iOS)
    func addPAG(_ url: URL, at position: CGPoint, replacing id: String?, onError: @escaping @Sendable (any Error) -> Void) async throws -> String {
        guard pagActive else { throw CancellationError() }
        let data = try await Task.detached { try SamplePAGFile.read(url) }.value
        let next = try await PAGScreenObject(data: data, id: id ?? Self.idPrefix + "pag-" + UUID().uuidString, onError: onError)
        do {
            try Task.checkCancellation()
            guard pagActive else { throw CancellationError() }
        } catch { await next.close(); throw error }
        let screen = mixer.screen
        let old = id.flatMap { screen.findById($0) as? PAGScreenObject }
        // A replacement is not a new insertion if its target was deleted while loading.
        if id != nil, old == nil { await next.close(); throw CancellationError() }
        if let old {
            next.size = old.size
            next.layoutMargin = old.layoutMargin
            next.horizontalAlignment = old.horizontalAlignment
            next.verticalAlignment = old.verticalAlignment
        }
        let parent = old?.parent
        let order = parent.map { ScreenObjectSnapshotFactory().make($0).children } ?? []
        let following = old.flatMap { previous in order.firstIndex { $0.id == previous.id } }.map { index in
            order.dropFirst(index + 1).compactMap { parent?.findById($0.id) }
        } ?? []
        do {
            if let parent {
                try parent.addChild(next)
                parent.removeChild(old)
                // Reappend following siblings without suspension to retain the original draw order.
                for sibling in following {
                    parent.removeChild(sibling)
                    try parent.addChild(sibling)
                }
            } else {
                try screen.addChild(next)
                ScreenObjectEditor(screen: screen).move(
                    next,
                    to: CGPoint(x: position.x - next.size.width / 2, y: position.y - next.size.height / 2),
                    size: next.size
                )
            }
        } catch { next.parent?.removeChild(next); await next.close(); throw error }
        next.play()
        await old?.close()
        guard next.parent != nil else { await next.close(); throw CancellationError() }
        return next.id
    }

    func setPAGActive(_ active: Bool) {
        pagActive = active
        let screen = mixer.screen
        for node in ScreenObjectSnapshotFactory().make(screen).children where node.type == "pag" {
            guard let object = screen.findById(node.id) as? PAGScreenObject else { continue }
            if active { object.play() } else { object.pause() }
        }
    }

    func clearPAG() async {
        let screen = mixer.screen
        for node in ScreenObjectSnapshotFactory().make(screen).children where node.type == "pag" {
            guard let object = screen.findById(node.id) as? PAGScreenObject else { continue }
            screen.removeChild(object)
            await object.close()
        }
    }
    #endif

    func updateText(id: String, value: String) async {
        let screen = await mixer.screen
        guard let text = screen.findById(id) as? TextScreenObject else { return }
        text.string = value
    }

    func remove(id: String) async {
        let screen = await mixer.screen
        guard let object = screen.findById(id) else { return }
        (object as? AssetScreenObject)?.cancelReading()
        #if canImport(PAGScreenObjects)
        if let pag = object as? PAGScreenObject {
            // Detach before suspension so an in-flight replacement cannot restore this slot.
            screen.removeChild(pag)
            await pag.close()
            return
        }
        #endif
        #if canImport(WebKit) && !os(tvOS)
        func stopWebPages(_ node: ScreenObjectSnapshot) {
            (object.findById(node.id) as? WebViewScreenObject)?.stop()
            for child in node.children { stopWebPages(child) }
        }
        stopWebPages(ScreenObjectSnapshotFactory().make(object))
        #endif
        screen.removeChild(object)
    }

    private func hitTest(_ editor: ScreenObjectEditor, _ point: CGPoint) -> ScreenObject? {
        editor.hitTest(point) { editAllObjects || $0.id.hasPrefix(Self.idPrefix) }
    }
}

struct ScreenObjectEditingPreview<Preview: View>: View {
    @State private var editor: PreviewSceneEditor
    private let gravity: AVLayerVideoGravity
    private let onSwipe: (CGFloat) -> Void
    private let preview: Preview

    private let externalSelection: Binding<String?>?
    private let usesInspector: Bool
    private let locksImageAspectRatio: Bool
    private let hoveredObjectID: String?
    @State private var localFocus: String?
    private var focus: String? {
        get { if let externalSelection { return externalSelection.wrappedValue }; return localFocus }
        nonmutating set { if let externalSelection { externalSelection.wrappedValue = newValue } else { localFocus = newValue } }
    }
    @State private var selection: PreviewSelection?
    @State private var hoveredSelection: PreviewSelection?
    @State private var inputTask: Task<Void, Never>?
    @State private var insertionPoint: CGPoint?
    @State private var showAddMenu = false
    #if canImport(PAGScreenObjects) && os(iOS)
    @Environment(\.scenePhase) private var pagScenePhase
    @State private var showPAGPicker = false
    @State private var pagReplacementID: String?
    @State private var pagImportTask: Task<Void, Never>?
    @State private var pagViewActive = false
    #endif
    @State private var editingID: String?
    @State private var showEditor = false
    @State private var text = ""
    @State private var errorMessage = ""
    @State private var showError = false

    init(
        mixer: MediaMixer,
        gravity: AVLayerVideoGravity,
        onSwipe: @escaping (CGFloat) -> Void = { _ in },
        selection: Binding<String?>? = nil,
        usesInspector: Bool = false,
        locksImageAspectRatio: Bool = true,
        hoveredObjectID: String? = nil,
        @ViewBuilder preview: () -> Preview
    ) {
        _editor = State(initialValue: PreviewSceneEditor(mixer: mixer, editAllObjects: usesInspector))
        self.gravity = gravity
        self.onSwipe = onSwipe
        self.externalSelection = selection
        self.usesInspector = usesInspector
        self.locksImageAspectRatio = locksImageAspectRatio
        self.hoveredObjectID = hoveredObjectID
        self.preview = preview()
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                preview.frame(width: geometry.size.width, height: geometry.size.height)
                PreviewInputView { input in
                    enqueue {
                        let result = await editor.handle(input, size: geometry.size, gravity: gravity, focus: focus)
                        focus = result.0
                        switch result.1 {
                        case .none:
                            break
                        case .add(let position):
                            insertionPoint = position
                            showAddMenu = !usesInspector
                        case .edit(let id, let value):
                            editingID = id
                            text = value
                            showEditor = !usesInspector
                        case .swipe(let distance):
                            onSwipe(distance)
                        }
                    }
                }
                if let hoveredSelection, hoveredSelection.id == hoveredObjectID, hoveredSelection.id != focus {
                    Rectangle()
                        .strokeBorder(.white, lineWidth: 2)
                        .frame(width: hoveredSelection.bounds.width, height: hoveredSelection.bounds.height)
                        .offset(x: hoveredSelection.bounds.minX, y: hoveredSelection.bounds.minY)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if let selection, selection.id == focus {
                    Rectangle()
                        .strokeBorder(.white, lineWidth: 2)
                        .frame(width: selection.bounds.width, height: selection.bounds.height)
                        .offset(x: selection.bounds.minX, y: selection.bounds.minY)
                        .allowsHitTesting(false)
                    Button {
                        let id = selection.id
                        enqueue {
                            await editor.remove(id: id)
                            if focus == id { focus = nil }
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, .white)
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete object")
                    .position(
                        x: min(max(22, selection.bounds.maxX), max(22, geometry.size.width - 22)),
                        y: min(max(22, selection.bounds.minY), max(22, geometry.size.height - 22))
                    )
                    #if os(macOS)
                    cornerResizeHandle(id: selection.id, size: geometry.size)
                        .position(
                            x: min(max(12, selection.bounds.maxX), max(12, geometry.size.width - 12)),
                            y: min(max(12, selection.bounds.maxY), max(12, geometry.size.height - 12))
                        )
                    #endif
                }
            }
            .coordinateSpace(name: "scenePreview")
            .clipped()
            .task(id: SelectionTask(id: focus, hoveredID: hoveredObjectID, size: geometry.size)) {
                let selectedID = focus
                let hoverID = hoveredObjectID == selectedID ? nil : hoveredObjectID
                guard selectedID != nil || hoverID != nil else {
                    selection = nil; hoveredSelection = nil; return
                }
                while !Task.isCancelled {
                    let nextSelection: PreviewSelection?
                    let nextHover: PreviewSelection?
                    if let selectedID { nextSelection = await editor.selection(id: selectedID, size: geometry.size, gravity: gravity) }
                    else { nextSelection = nil }
                    if let hoverID { nextHover = await editor.selection(id: hoverID, size: geometry.size, gravity: gravity) }
                    else { nextHover = nil }
                    guard !Task.isCancelled else { return }
                    if selection != nextSelection { selection = nextSelection }
                    if hoveredSelection != nextHover { hoveredSelection = nextHover }
                    do { try await Task.sleep(nanoseconds: 33_000_000) } catch { return }
                }
            }
        }
        .confirmationDialog("Add object", isPresented: $showAddMenu, titleVisibility: .visible) {
            #if canImport(PAGScreenObjects) && os(iOS)
            Button("PAG…") { pagReplacementID = nil; showPAGPicker = true }
            #endif
            ForEach(OverlayKind.allCases) { kind in
                Button(LocalizedStringKey(kind.rawValue)) {
                    guard let position = insertionPoint else { return }
                    enqueue {
                        do {
                            focus = try await editor.add(kind, at: position)
                        } catch {
                            errorMessage = error.localizedDescription
                            showError = true
                        }
                    }
                }
            }
        }
        #if canImport(PAGScreenObjects) && os(iOS)
        .contextMenu {
            if focus?.contains("pag-") == true { Button("Replace PAG…") { pagReplacementID = focus; showPAGPicker = true } }
        }
        .onAppear {
            pagViewActive = true
            Task { await editor.setPAGActive(pagScenePhase == .active) }
        }
        .onChange(of: pagScenePhase) { phase in
            if phase != .active { pagImportTask?.cancel(); pagImportTask = nil }
            Task { await editor.setPAGActive(phase == .active) }
        }
        .fileImporter(isPresented: $showPAGPicker, allowedContentTypes: [.data]) { result in
            guard pagViewActive, pagScenePhase == .active else { return }
            switch result {
            case .success(let url):
                let replacementID = pagReplacementID
                let position = insertionPoint ?? .zero
                pagImportTask?.cancel()
                // Keep document loading separate from the gesture queue, so leaving always cancels it.
                pagImportTask = Task {
                    do {
                        let id = try await editor.addPAG(url, at: position, replacing: replacementID) { error in
                            Task { @MainActor in errorMessage = error.localizedDescription; showError = true }
                        }
                        guard !Task.isCancelled else { return }
                        focus = id
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled else { return }
                        errorMessage = error.localizedDescription
                        showError = true
                    }
                }
            case .failure(let error): errorMessage = error.localizedDescription; showError = true
            }
        }
        #endif
        .sheet(isPresented: $showEditor) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Edit text").font(.headline)
                TextEditor(text: $text)
                    .accessibilityLabel("Overlay text")
                    .frame(minWidth: 260, minHeight: 100)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { showEditor = false }
                    Button("Save") {
                        if let id = editingID {
                            let value = text
                            enqueue { await editor.updateText(id: id, value: value) }
                        }
                        showEditor = false
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
        }
        .alert("Could not add object", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .onDisappear {
            inputTask?.cancel()
            #if canImport(PAGScreenObjects) && os(iOS)
            pagViewActive = false
            pagImportTask?.cancel()
            pagImportTask = nil
            Task { await editor.clearPAG() }
            #endif
            #if os(macOS)
            Task { await editor.finishCornerResize() }
            #endif
        }
    }

    #if os(macOS)
    private func cornerResizeHandle(id: String, size: CGSize) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2)
                .fill(.white)
                .frame(width: 11, height: 11)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.accentColor, lineWidth: 2))
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        }
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
        .help(String(localized: "Drag the bottom-right handle to resize."))
        .accessibilityLabel(String(localized: "Resize object"))
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("scenePreview"))
            .onChanged { value in
                let translation = value.translation
                enqueue {
                    await editor.resizeCorner(id: id, translation: translation, previewSize: size,
                        gravity: gravity, locksImageAspectRatio: locksImageAspectRatio)
                }
            }
            .onEnded { _ in enqueue { await editor.finishCornerResize() } })
    }
    #endif

    private func enqueue(_ action: @escaping @MainActor () async -> Void) {
        let previous = inputTask
        inputTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await action()
        }
    }
}

#if os(iOS)
private struct PreviewInputView: UIViewRepresentable {
    let onInput: (PreviewInput) -> Void

    func makeUIView(context: Context) -> InputSurface {
        InputSurface()
    }

    func updateUIView(_ view: InputSurface, context: Context) {
        view.onInput = onInput
    }

    final class InputSurface: UIView, UIGestureRecognizerDelegate {
        var onInput: ((PreviewInput) -> Void)?
        private var pinchCenter: CGPoint?
        private var pinchTouchCount = 0

        init() {
            super.init(frame: .zero)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
            pinch.delegate = self
            tap.require(toFail: pan)
            tap.require(toFail: pinch)
            addGestureRecognizer(tap)
            addGestureRecognizer(pan)
            addGestureRecognizer(pinch)
        }

        required init?(coder: NSCoder) { nil }

        // A pinch can take over an in-progress one-finger pan.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer
        }

        @objc private func tap(_ recognizer: UITapGestureRecognizer) {
            onInput?(.tap(recognizer.location(in: self)))
        }

        @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
            guard pinchCenter == nil else { return }
            let point = recognizer.location(in: self)
            switch recognizer.state {
            case .began:
                let delta = recognizer.translation(in: self)
                onInput?(.begin(CGPoint(x: point.x - delta.x, y: point.y - delta.y)))
                onInput?(.translate(point))
            case .changed:
                onInput?(.translate(point))
            case .ended:
                onInput?(.translate(point))
                onInput?(.end)
            case .cancelled, .failed:
                onInput?(.end)
            default:
                break
            }
        }

        @objc private func pinch(_ recognizer: UIPinchGestureRecognizer) {
            let center = recognizer.location(in: self)
            switch recognizer.state {
            case .began:
                pinchCenter = center
                pinchTouchCount = recognizer.numberOfTouches
                recognizer.scale = 1
                onInput?(.begin(center, isPinch: true))
            case .changed:
                if let previous = pinchCenter, pinchTouchCount == recognizer.numberOfTouches, pinchTouchCount >= 2 {
                    onInput?(.pinch(previous, center, recognizer.scale))
                }
                pinchCenter = center
                pinchTouchCount = recognizer.numberOfTouches
                recognizer.scale = 1
            case .ended, .cancelled, .failed:
                pinchCenter = nil
                onInput?(.end)
            default:
                break
            }
        }
    }
}
#elseif os(macOS)
private struct PreviewInputView: NSViewRepresentable {
    let onInput: (PreviewInput) -> Void

    func makeNSView(context: Context) -> InputSurface {
        InputSurface()
    }

    func updateNSView(_ view: InputSurface, context: Context) {
        view.onInput = onInput
    }

    final class InputSurface: NSView {
        var onInput: ((PreviewInput) -> Void)?
        override var isFlipped: Bool { true }
        private var down: CGPoint?
        private var dragging = false

        override func mouseDown(with event: NSEvent) {
            down = point(event)
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down else { return }
            let location = point(event)
            if !dragging {
                guard hypot(location.x - down.x, location.y - down.y) >= 3 else { return }
                dragging = true
                onInput?(.begin(down))
            }
            onInput?(.translate(location))
        }

        override func mouseUp(with event: NSEvent) {
            defer { down = nil }
            if dragging {
                onInput?(.translate(point(event)))
                onInput?(.end)
            } else if let down, bounds.contains(point(event)) {
                onInput?(.tap(down))
            }
        }

        override func scrollWheel(with event: NSEvent) {
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return }
            let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.01 : 0.12
            onInput?(.scroll(point(event), exp(min(2, max(-2, delta * sensitivity)))))
        }

        override func magnify(with event: NSEvent) {
            onInput?(.scroll(point(event), 1 + event.magnification))
        }

        private func point(_ event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }
    }
}
#endif
